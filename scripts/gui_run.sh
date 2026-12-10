#!/bin/bash
# Run a command inside the logged-in GUI session on this Mac, from ssh, and wait for it.
#
#   gui_run.sh [-t SECONDS] COMMAND [ARGS...]
#
# Why: code signing needs the login keychain's Developer ID key, and the keychain only unlocks in the GUI security
# session, never in an ssh one (errSecInternalComponent). A launchd job bootstrapped into the gui/<uid> domain runs in
# that session, so it can sign with no prompt and no secret ever leaving the keychain. This script writes a one-shot
# job, bootstraps it, polls for a done-file that carries the exit status, prints the job's output, and boots it out.
#
# Exit status: the command's own; 75 when there is no GUI session (user is logged out) or launchd refuses the job;
# 124 when the job does not finish in time (a keychain dialog waiting on the Mac is the usual reason).
# Environment: every SWEEPWARD_* variable and PATH is passed to the job. SWEEPWARD_GUI_TIMEOUT sets the default timeout [1800].
set -euo pipefail
TIMEOUT="${SWEEPWARD_GUI_TIMEOUT:-1800}"
if [[ "${1:-}" == "-t" ]]; then TIMEOUT="${2:?-t needs seconds}"; shift 2; fi
[[ $# -ge 1 ]] || { echo "usage: gui_run.sh [-t SECONDS] COMMAND [ARGS...]" >&2; exit 2; }
[[ "$(uname -s)" == Darwin ]] || { echo "gui_run: this needs macOS" >&2; exit 2; }

DOMAIN="gui/$(id -u)"
if ! launchctl print "$DOMAIN" >/dev/null 2>&1; then
    echo "gui_run: there is no GUI session for $(id -un) ($DOMAIN). Signing needs the login keychain, which exists only" >&2
    echo "gui_run: while a user is logged in at this Mac. Log in (the screen may be locked), then try again." >&2
    exit 75
fi

umask 077
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sweepward-gui.XXXXXX")"
LABEL="org.sweepward.gui.$$.$RANDOM"
BOOTED=0
cleanup() {
    if [[ "$BOOTED" == 1 ]]; then launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1 || true; fi
    rm -rf -- "$WORK"
}
trap cleanup EXIT

{
    echo '#!/bin/bash'
    printf 'cd %q\n' "$PWD"
    printf 'export PATH=%q\n' "$PATH"
    for name in $(compgen -v SWEEPWARD_ || true); do printf 'export %s=%q\n' "$name" "${!name}"; done
    printf '( %s ) > %q 2>&1\n' "$(printf '%q ' "$@")" "$WORK/log"
    echo 'rc=$?'
    printf 'echo $rc > %q && mv %q %q\n' "$WORK/done.tmp" "$WORK/done.tmp" "$WORK/done"
} > "$WORK/job.sh"
cat > "$WORK/job.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$WORK/job.sh</string></array>
<key>RunAtLoad</key><true/>
<key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
PLIST

if ! launchctl bootstrap "$DOMAIN" "$WORK/job.plist" 2>"$WORK/bootstrap.err"; then
    echo "gui_run: launchd would not start the job in $DOMAIN: $(tr '\n' ' ' < "$WORK/bootstrap.err")" >&2
    echo "gui_run: a user must be logged in at this Mac for signing to work." >&2
    exit 75
fi
BOOTED=1

waited=0
while [[ ! -f "$WORK/done" ]]; do
    if (( waited >= TIMEOUT )); then
        [[ ! -f "$WORK/log" ]] || cat "$WORK/log"
        echo "gui_run: the job did not finish in ${TIMEOUT}s. A keychain or system dialog may be waiting on the Mac's screen." >&2
        exit 124
    fi
    sleep 1
    waited=$((waited + 1))
done
[[ ! -f "$WORK/log" ]] || cat "$WORK/log"
exit "$(cat "$WORK/done")"
