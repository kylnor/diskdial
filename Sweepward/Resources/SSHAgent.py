"""Sweepward's ephemeral SSH worker. Standard-library Python 3; no installation.

One JSON request on stdin. NDJSON output. Scans never write to the source.
Cleanup is a separate invocation with an explicit, complete scan snapshot.
"""
import json
import os
import stat
import sys
import time

VERSION = 1
FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
PROTECTED = {"/", "/bin", "/boot", "/dev", "/etc", "/home", "/lib", "/lib64",
             "/proc", "/root", "/run", "/sbin", "/srv", "/sys", "/usr", "/var",
             "/System", "/Library", "/Applications", "/Users", "/Volumes", "/private",
             "/tmp", "/opt", "/mnt", "/media", "/var/tmp"}
SYSTEM_TREES = ("/bin", "/boot", "/dev", "/etc", "/lib", "/lib64", "/proc", "/run",
                "/sbin", "/sys", "/usr", "/System", "/private/etc", "/private/var/db")


def emit(value):
    print(json.dumps(value, ensure_ascii=True, separators=(",", ":")), flush=True)


def token(s):
    return ":".join(str(v) for v in (s.st_dev, s.st_ino, s.st_mode, s.st_size,
                                      s.st_mtime_ns, s.st_ctime_ns))


def parts(path):
    if not isinstance(path, str) or "\x00" in path or path.startswith("/"):
        raise ValueError("Expected a relative path")
    result = path.split("/") if path else []
    if any(p in ("", ".", "..") for p in result):
        raise ValueError("Unsafe relative path")
    return result


def open_chain(fd, components, device=None):
    current = os.dup(fd)
    try:
        for component in components:
            next_fd = os.open(component, FLAGS, dir_fd=current)
            os.close(current)
            current = next_fd
            if device is not None and os.fstat(current).st_dev != device:
                raise ValueError("Refusing to cross a filesystem boundary")
        return current
    except BaseException:
        os.close(current)
        raise


def open_root(path):
    if not isinstance(path, str) or not path or "\x00" in path:
        raise ValueError("Choose an absolute directory path")
    path = os.path.expanduser(path)
    if not path.startswith("/") or ".." in path.split("/"):
        raise ValueError("Choose an absolute directory path without '..'")
    path = os.path.normpath(path)
    base = os.open("/", FLAGS)
    try:
        fd = open_chain(base, parts(path.lstrip("/")))
    finally:
        os.close(base)
    return path, fd


def scan(request):
    root, rootfd = open_root(request["root"])
    started = time.monotonic()
    try:
        rootstat = os.fstat(rootfd)
        vfs = os.fstatvfs(rootfd)
        emit({"type": "hello", "version": VERSION, "root": root,
              "rootToken": token(rootstat), "device": str(rootstat.st_dev),
              "capacity": vfs.f_blocks * vfs.f_frsize,
              "available": vfs.f_bavail * vfs.f_frsize,
              "platform": sys.platform, "home": os.path.expanduser("~"),
              "mtime_ns": rootstat.st_mtime_ns if -(2**63) < rootstat.st_mtime_ns < 2**63 else None})
        queue = [("", token(rootstat))]
        seen_links = set()
        batch = []
        count = total = errors = excluded = 0
        # A single scandir worker: batching amortizes transport without flooding a NAS.
        while queue:
            relative, expected = queue.pop()
            fd = None
            try:
                fd = open_chain(rootfd, parts(relative), rootstat.st_dev)
                if token(os.fstat(fd)) != expected:
                    raise ValueError("Directory changed during scan; rescan for complete coverage")
                with os.scandir(fd) as listing:
                    for entry in listing:
                        path = (relative + "/" if relative else "") + entry.name
                        try:
                            # JSON supports Unicode, but undecodable POSIX filenames are an explicit gap.
                            entry.name.encode("utf-8", "strict")
                            s = entry.stat(follow_symlinks=False)
                            kind = "directory" if stat.S_ISDIR(s.st_mode) else "file" if stat.S_ISREG(s.st_mode) else "symlink" if stat.S_ISLNK(s.st_mode) else "special"
                            cross = s.st_dev != rootstat.st_dev
                            allocated = 0
                            if kind == "file" and not cross:
                                key = (s.st_dev, s.st_ino)
                                if s.st_nlink <= 1 or key not in seen_links:
                                    allocated = s.st_blocks * 512
                                if s.st_nlink > 1:
                                    seen_links.add(key)
                            if kind == "directory" and not cross:
                                queue.append((path, token(s)))
                            if cross or kind in ("symlink", "special"):
                                excluded += 1
                            batch.append({"path": path, "kind": kind, "size": allocated,
                                          "logicalSize": s.st_size, "token": token(s),
                                          "mtime_ns": s.st_mtime_ns if -(2**63) < s.st_mtime_ns < 2**63 else None,
                                          "excluded": cross or kind in ("symlink", "special")})
                            count += 1
                            total += allocated
                            if len(batch) >= 256:
                                emit({"type": "entries", "entries": batch, "count": count, "bytes": total})
                                batch = []
                        except (OSError, ValueError, UnicodeError) as error:
                            errors += 1
                            emit({"type": "warning", "path": path, "message": str(error)})
                if token(os.fstat(fd)) != expected:
                    raise ValueError("Directory changed during scan; rescan for complete coverage")
            except (OSError, ValueError) as error:
                errors += 1
                emit({"type": "warning", "path": relative, "message": str(error)})
            finally:
                if fd is not None:
                    os.close(fd)
        if batch:
            emit({"type": "entries", "entries": batch, "count": count, "bytes": total})
        if token(os.fstat(rootfd)) != token(rootstat):
            errors += 1
            emit({"type": "warning", "path": "", "message": "Root changed during scan"})
        emit({"type": "done", "count": count, "bytes": total, "errors": errors,
              "excluded": excluded, "elapsed": time.monotonic() - started})
    finally:
        os.close(rootfd)


def protected(path):
    path = os.path.normpath(path)
    home = os.path.normpath(os.path.expanduser("~"))
    return (path in PROTECTED or path in (home, home + "/Library", home + "/.config", home + "/.local") or
            path == home + "/.ssh" or path.startswith(home + "/.ssh/") or
            any(path == p or path.startswith(p + "/") for p in SYSTEM_TREES) or
            (os.path.dirname(path) == "/home") or (os.path.dirname(path) == "/Users"))


def inspect_tree(parentfd, name, relative, device, expected):
    """Validate the entire selection before performing any deletion."""
    s = os.stat(name, dir_fd=parentfd, follow_symlinks=False)
    if s.st_dev != device or expected.get(relative) != token(s):
        raise ValueError("Selection changed since scanning: " + relative)
    found = {relative}
    if stat.S_ISDIR(s.st_mode):
        fd = os.open(name, FLAGS, dir_fd=parentfd)
        try:
            if token(os.fstat(fd)) != token(s):
                raise ValueError("Directory changed while opening: " + relative)
            for child in os.listdir(fd):
                found.update(inspect_tree(fd, child, relative + "/" + child, device, expected))
        finally:
            os.close(fd)
    elif not (stat.S_ISREG(s.st_mode) or stat.S_ISLNK(s.st_mode)):
        raise ValueError("Special files cannot be removed: " + relative)
    return found


def remove_tree(parentfd, name, relative, device, expected):
    s = os.stat(name, dir_fd=parentfd, follow_symlinks=False)
    if s.st_dev != device or expected.get(relative) != token(s):
        raise ValueError("Selection changed during cleanup: " + relative)
    if stat.S_ISDIR(s.st_mode):
        fd = os.open(name, FLAGS, dir_fd=parentfd)
        try:
            if token(os.fstat(fd)) != token(s):
                raise ValueError("Directory changed while opening: " + relative)
            for child in os.listdir(fd):
                remove_tree(fd, child, relative + "/" + child, device, expected)
            # Our child removals alter mtime, but the inode must still be the one opened.
            current = os.stat(name, dir_fd=parentfd, follow_symlinks=False)
            if (current.st_dev, current.st_ino) != (s.st_dev, s.st_ino):
                raise ValueError("Directory replaced during cleanup: " + relative)
            os.rmdir(name, dir_fd=parentfd)
        finally:
            os.close(fd)
    else:
        # unlinkat semantics never follow a symlink or enter another directory.
        os.unlink(name, dir_fd=parentfd)


def cleanup(request):
    if request.get("confirm") != "permanently-delete-selected":
        raise ValueError("Permanent cleanup requires explicit confirmation")
    root, rootfd = open_root(request["root"])
    try:
        rootstat = os.fstat(rootfd)
        if str(rootstat.st_dev) != request.get("device") or token(rootstat) != request.get("rootToken"):
            raise ValueError("Scan root changed; scan again before cleanup")
        selections = request.get("selections", [])
        if not isinstance(selections, list) or not selections:
            raise ValueError("Nothing selected")
        opened = []
        try:
            all_paths = [item["path"] for item in selections]
            if len(set(all_paths)) != len(all_paths) or any(a != b and b.startswith(a + "/") for a in all_paths for b in all_paths):
                raise ValueError("Overlapping selections")
            for item in selections:
                relative = item["path"]
                components = parts(relative)
                if not components or protected(os.path.join(root, relative)):
                    raise ValueError("Protected location: " + relative)
                expected = item["snapshot"]
                if not isinstance(expected, dict) or relative not in expected:
                    raise ValueError("Missing selection snapshot")
                parentfd = open_chain(rootfd, components[:-1], rootstat.st_dev)
                opened.append((parentfd, components[-1], relative, expected))
                if inspect_tree(parentfd, components[-1], relative, rootstat.st_dev, expected) != set(expected):
                    raise ValueError("Selection contents changed: " + relative)
            for parentfd, name, relative, expected in opened:
                remove_tree(parentfd, name, relative, rootstat.st_dev, expected)
                emit({"type": "removed", "path": relative})
        finally:
            for fd, _, _, _ in opened:
                os.close(fd)
        emit({"type": "cleanupDone", "removed": len(opened)})
    finally:
        os.close(rootfd)


def main():
    try:
        request = json.load(sys.stdin)
        if request.get("version") != VERSION:
            raise ValueError("Unsupported protocol version")
        if request.get("action") == "scan":
            scan(request)
        elif request.get("action") == "cleanup":
            cleanup(request)
        else:
            raise ValueError("Unknown action")
    except (OSError, ValueError, KeyError, TypeError) as error:
        emit({"type": "fatal", "message": str(error)})
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
