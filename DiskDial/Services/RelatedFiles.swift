import AppKit
import Darwin
import Foundation
import Security

enum RelatedFiles {
    enum Kind: String, Codable, Sendable {
        case applicationSupport, caches, preferences, container, groupContainer
        case savedState, logs, webData, cookies, scripts, launchAgent, temporary

        var label: String {
            switch self {
            case .applicationSupport: String(localized: "Application Support")
            case .caches: String(localized: "Caches")
            case .preferences: String(localized: "Preferences")
            case .container: String(localized: "Container")
            case .groupContainer: String(localized: "Shared Container")
            case .savedState: String(localized: "Saved State")
            case .logs: String(localized: "Logs")
            case .webData: String(localized: "Web Data")
            case .cookies: String(localized: "Cookies")
            case .scripts: String(localized: "Scripts")
            case .launchAgent: String(localized: "Launch Agent")
            case .temporary: String(localized: "Temporary Files")
            }
        }

        var mayHoldUserData: Bool {
            switch self {
            // Some apps keep projects in their web data, and people put their own scripts next to an app's.
            case .applicationSupport, .container, .groupContainer, .webData, .scripts: true
            default: false
            }
        }
    }

    struct Candidate: Sendable {
        let path: String
        let isDirectory: Bool
        let kind: Kind
    }

    struct Discovery: Sendable {
        var candidates: [Candidate] = []
        /// Items that stay because removing them needs an administrator password.
        var restricted: [String] = []
        /// Another installed copy that still uses these files. Nothing else is listed then.
        var otherCopy: String?
    }

    /// Where an app's files can be, and what macOS knows about the app. Tests point this at a temporary folder.
    struct Places: Sendable {
        var userLibrary: String
        var systemLibrary: String
        var caches: String?
        var temporary: String?
        var host: String?
        var otherCopy: @Sendable (_ bundleID: String, _ appPath: String) -> String?
        var signing: @Sendable (_ appPath: String) -> Signing

        static let live = Places(
            userLibrary: UserHome.path + "/Library",
            systemLibrary: "/Library",
            caches: userCacheDirectory,
            temporary: userTemporaryDirectory,
            host: hostUUID,
            otherCopy: { installedCopy(bundleID: $0, besides: $1) },
            signing: { RelatedFiles.signing(ofAppAt: $0) }
        )
    }

    struct Signing: Sendable {
        var groups: [String] = []
        var team: String?
    }

    static func isAppBundle(_ path: String, isDirectory: Bool) -> Bool {
        isDirectory && path.hasSuffix(".app") && !path.hasPrefix("/System/")
    }

    static func bundleIdentifier(ofAppAt path: String) -> String? {
        infoPlist(ofBundleAt: path)?["CFBundleIdentifier"] as? String
    }

    static func discover(appAt appPath: String, in places: Places = .live) -> Discovery {
        guard let info = infoPlist(ofBundleAt: appPath),
              let bundleID = info["CFBundleIdentifier"] as? String, isPlainName(bundleID)
        else { return Discovery() }
        if let copy = places.otherCopy(bundleID, appPath) { return Discovery(otherCopy: copy) }

        let fileName = ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let ids = ownedIdentifiers(mainID: bundleID, appPath: appPath)
        let names = Set([fileName, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String]
            .compactMap { $0 }
            .filter { $0.count >= 3 && isPlainName($0) })

        let library = places.userLibrary
        let systemLibrary = places.systemLibrary
        var found: [String: Candidate] = [:]
        var restricted: [String] = []
        var seen = Set<FileID>()
        func consider(_ path: String, _ kind: Kind) {
            // "Zoom" and "zoom" are one folder on a disk that ignores case.
            guard let id = FileID(path), seen.insert(id).inserted else { return }
            switch item(at: path) {
            case .deletable(let isDirectory): found[path] = Candidate(path: path, isDirectory: isDirectory, kind: kind)
            case .restricted: restricted.append(path)
            case .missing: break
            }
        }
        func considerLibrary(_ library: String, for id: String) {
            consider("\(library)/Application Support/\(id)", .applicationSupport)
            consider("\(library)/Caches/\(id)", .caches)
            consider("\(library)/Logs/\(id)", .logs)
            consider("\(library)/Preferences/\(id).plist", .preferences)
        }

        for id in ids {
            considerLibrary(library, for: id)
            consider("\(library)/Containers/\(id)", .container)
            consider("\(library)/Application Scripts/\(id)", .scripts)
            consider("\(library)/Saved Application State/\(id).savedState", .savedState)
            consider("\(library)/HTTPStorages/\(id)", .webData)
            consider("\(library)/HTTPStorages/\(id).binarycookies", .cookies)
            consider("\(library)/WebKit/\(id)", .webData)
            consider("\(library)/Cookies/\(id).binarycookies", .cookies)
            if let host = places.host {
                consider("\(library)/Preferences/ByHost/\(id).\(host).plist", .preferences)
            }
            consider("\(systemLibrary)/Application Support/\(id)", .applicationSupport)
            consider("\(systemLibrary)/Preferences/\(id).plist", .preferences)
        }

        for name in names {
            consider("\(library)/Application Support/\(name)", .applicationSupport)
            consider("\(library)/Caches/\(name)", .caches)
            consider("\(library)/Logs/\(name)", .logs)
            consider("\(systemLibrary)/Application Support/\(name)", .applicationSupport)
        }

        if let cache = places.caches {
            for id in ids { consider("\(cache)/\(id)", .caches) }
            for child in children(of: cache) where ids.contains(where: { child.hasSuffix("+" + $0) }) {
                consider("\(cache)/\(child)", .caches)
            }
        }
        if let temporary = places.temporary {
            for id in ids { consider("\(temporary)/\(id)", .temporary) }
        }

        for (group, owned) in appGroups(of: places.signing(appPath), ownedIDs: ids) {
            let container = "\(library)/Group Containers/\(group)"
            if owned {
                consider(container, .groupContainer)
                continue
            }
            for id in ids {
                consider("\(container)/\(id)", .groupContainer)
                considerLibrary("\(container)/Library", for: id)
            }
        }

        for directory in ["\(library)/LaunchAgents", "\(systemLibrary)/LaunchAgents", "\(systemLibrary)/LaunchDaemons"] {
            for agent in launchAgents(in: directory, ownedIDs: ids, appPath: appPath) {
                consider(agent, .launchAgent)
            }
        }

        return Discovery(
            candidates: found.values
                .filter { !ProtectedPaths.isProtected($0.path) }
                .sorted { $0.path < $1.path },
            restricted: restricted.sorted()
        )
    }

    static func location(of path: String) -> String {
        let library = UserHome.path + "/Library/"
        if path.hasPrefix(library) { return String(path.dropFirst(library.count)) }
        for directory in [userCacheDirectory, userTemporaryDirectory].compactMap({ $0 }) {
            let parent = (directory as NSString).deletingLastPathComponent + "/"
            if path.hasPrefix(parent) { return "var/folders/…/" + path.dropFirst(parent.count) }
        }
        let home = UserHome.path + "/"
        if path.hasPrefix(home) { return "~/" + path.dropFirst(home.count) }
        return path
    }

    static func measure(_ paths: [String]) async -> [String: Int64] {
        await withTaskGroup(of: (String, Int64).self) { group in
            var sizes: [String: Int64] = [:]
            sizes.reserveCapacity(paths.count)
            for path in paths {
                group.addTask { (path, await allocatedSize(of: path)) }
            }
            for await (path, size) in group { sizes[path] = size }
            return sizes
        }
    }

    static func sizedFiles(
        for candidates: [Candidate], appPath: String, knownSize: (@MainActor (String) -> Int64?)?
    ) async -> [CollectedFile] {
        guard !candidates.isEmpty else { return [] }
        var sizes: [String: Int64] = [:]
        if let knownSize {
            for candidate in candidates { sizes[candidate.path] = await knownSize(candidate.path) }
        }
        let missing = candidates.map(\.path).filter { sizes[$0] == nil }
        if !missing.isEmpty { sizes.merge(await measure(missing)) { $1 } }
        return candidates.map { candidate in
            CollectedFile(
                path: candidate.path,
                name: (candidate.path as NSString).lastPathComponent,
                size: sizes[candidate.path] ?? 0,
                isDirectory: candidate.isDirectory,
                relatedKind: candidate.kind,
                relatedApp: appPath
            )
        }
    }

    /// macOS calls a folder you do not own deletable, then refuses to move it to the Trash.
    static func needsAdministrator(_ path: String) -> Bool {
        if case .restricted = item(at: path) { return true }
        return false
    }

    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// Two spellings can lead to one item: through a link, through /private, or in another letter case.
    static func isSameItem(_ first: String, _ second: String) -> Bool {
        var one = stat(), two = stat()
        guard stat(first, &one) == 0, stat(second, &two) == 0 else { return first == second }
        return one.st_dev == two.st_dev && one.st_ino == two.st_ino
    }

    /// Names come out of the app's own files. One like "../Documents" must not lead out of the Library.
    private static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\0") && !name.hasPrefix(".")
    }

    private enum Item {
        case deletable(isDirectory: Bool)
        case restricted
        case missing
    }

    private static func infoPlist(ofBundleAt path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist") else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func item(at path: String) -> Item {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        guard FileManager.default.isDeletableFile(atPath: path) else { return .restricted }
        let isDirectory = info.st_mode & S_IFMT == S_IFDIR
        if isDirectory, access(path, W_OK) != 0 { return .restricted }
        return .deletable(isDirectory: isDirectory)
    }

    private static func children(of directory: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    }

    private static func installedCopy(bundleID: String, besides appPath: String) -> String? {
        let own = URL(fileURLWithPath: appPath).resolvingSymlinksInPath().path
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
            .map(\.standardizedFileURL.path)
            .first { path in
                !isSameItem(path, appPath)
                    && !URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(own + "/")
                    && !path.contains("/.Trash/")
                    && !path.contains("/.Trashes/")
                    && FileManager.default.fileExists(atPath: path)
            }
    }

    private static func ownedIdentifiers(mainID: String, appPath: String) -> [String] {
        var ids = [mainID]
        let contents = appPath + "/Contents"
        let nested = ["PlugIns", "XPCServices", "Frameworks", "Library/LoginItems", "Library/LaunchServices"]
        for folder in nested {
            let directory = "\(contents)/\(folder)"
            for child in children(of: directory) where child.hasSuffix(".app") || child.hasSuffix(".appex") || child.hasSuffix(".xpc") {
                if let id = infoPlist(ofBundleAt: "\(directory)/\(child)")?["CFBundleIdentifier"] as? String,
                   id.hasPrefix(mainID + "."), isPlainName(id), !ids.contains(id) {
                    ids.append(id)
                }
            }
        }
        return ids
    }

    private static func signing(ofAppAt appPath: String) -> Signing {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: appPath) as CFURL, [], &code) == errSecSuccess,
              let code else { return Signing() }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let signing = info as? [String: Any]
        else { return Signing() }
        let entitlements = signing[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return Signing(
            groups: entitlements?["com.apple.security.application-groups"] as? [String] ?? [],
            team: signing[kSecCodeInfoTeamIdentifier as String] as? String
        )
    }

    private static func appGroups(of signing: Signing, ownedIDs: [String]) -> [(group: String, owned: Bool)] {
        let owned = Set(ownedIDs)
        let team = signing.team
        return signing.groups.filter(isPlainName).map { group in
            if group.hasPrefix("group."), owned.contains(String(group.dropFirst(6))) { return (group, true) }
            if let team, group.hasPrefix(team + "."), owned.contains(String(group.dropFirst(team.count + 1))) { return (group, true) }
            return (group, false)
        }
    }

    private static func launchAgents(in directory: String, ownedIDs: [String], appPath: String) -> [String] {
        let owned = Set(ownedIDs)
        let bundlePrefix = (appPath as NSString).standardizingPath + "/"
        return children(of: directory).compactMap { child -> String? in
            guard child.hasSuffix(".plist") else { return nil }
            let path = "\(directory)/\(child)"
            let hasOwnName = owned.contains(String(child.dropLast(6)))
            guard let data = FileManager.default.contents(atPath: path),
                  let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            else { return hasOwnName ? path : nil }
            let associated: [String] = (plist["AssociatedBundleIdentifiers"] as? [String])
                ?? (plist["AssociatedBundleIdentifiers"] as? String).map { [$0] } ?? []
            let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
            if let program, program.hasPrefix(bundlePrefix) { return path }
            // One updater can serve several apps. It stays while it names any other app.
            guard associated.allSatisfy(owned.contains) else { return nil }
            return hasOwnName || !associated.isEmpty ? path : nil
        }
    }

    private static let hostUUID: String? = {
        var uuid = [UInt8](repeating: 0, count: 16)
        var timeout = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&uuid, &timeout) == 0 else { return nil }
        return NSUUID(uuidBytes: uuid).uuidString
    }()

    private static let userCacheDirectory = userDirectory(_CS_DARWIN_USER_CACHE_DIR)
    private static let userTemporaryDirectory = userDirectory(_CS_DARWIN_USER_TEMP_DIR)

    private static func userDirectory(_ name: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(name, &buffer, buffer.count) > 0,
              let resolved = realpath(String(cString: buffer), nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func allocatedSize(of path: String) async -> Int64 {
        var info = stat()
        guard lstat(path, &info) == 0 else { return 0 }
        guard info.st_mode & S_IFMT == S_IFDIR else { return Int64(info.st_blocks) * 512 }

        let devices: Set<dev_t> = [info.st_dev]
        guard case .contents(let contents, _) = BulkDirectoryReader().read(directoryAt: path, allowedDevices: devices)
        else { return 0 }
        let files = contents.files.reduce(Int64(0)) { $0 + $1.size }
        return await withTaskGroup(of: Int64.self) { group in
            for name in contents.subdirectoryNames {
                let subdirectory = path + "/" + name
                group.addTask { walk(subdirectory, devices: devices) }
            }
            return await group.reduce(files, +)
        }
    }

    private static func walk(_ root: String, devices: Set<dev_t>) -> Int64 {
        let reader = BulkDirectoryReader()
        var total: Int64 = 0
        var pending = [root]
        while let directory = pending.popLast() {
            guard case .contents(let contents, _) = reader.read(directoryAt: directory, allowedDevices: devices) else { continue }
            for file in contents.files { total += file.size }
            for name in contents.subdirectoryNames { pending.append(directory + "/" + name) }
        }
        return total
    }
}
