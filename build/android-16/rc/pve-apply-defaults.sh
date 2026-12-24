#!/system/bin/sh
# Applies configured default HOME launcher and BROWSER roles once per /data
# (or whenever the configured defaults change), without overriding later user
# changes in Android Settings.

DEFAULT_LAUNCHER_PKG="@DEFAULT_LAUNCHER_PKG@"
DEFAULT_LAUNCHER_COMPONENT="@DEFAULT_LAUNCHER_COMPONENT@"
DEFAULT_BROWSER_PKG="@DEFAULT_BROWSER_PKG@"

case "$DEFAULT_LAUNCHER_PKG" in @*) DEFAULT_LAUNCHER_PKG="" ;; esac
case "$DEFAULT_LAUNCHER_COMPONENT" in @*) DEFAULT_LAUNCHER_COMPONENT="" ;; esac
case "$DEFAULT_BROWSER_PKG" in @*) DEFAULT_BROWSER_PKG="" ;; esac

[ -n "$DEFAULT_LAUNCHER_PKG" ] || [ -n "$DEFAULT_BROWSER_PKG" ] || exit 0

MARKER="${PVE_DEFAULTS_MARKER:-/data/misc/redroid-pve/defaults.applied}"
MAX_WAIT="${PVE_DEFAULTS_MAX_WAIT:-60}"
SLEEP_SEC="${PVE_DEFAULTS_SLEEP:-1}"
DESIRED="launcher=${DEFAULT_LAUNCHER_PKG};browser=${DEFAULT_BROWSER_PKG}"

log_msg() {
    if command -v log >/dev/null 2>&1; then
        log -t redroid-pve-defaults -- "$1" 2>/dev/null || true
    fi
}

if [ -f "$MARKER" ] && [ "$(cat "$MARKER" 2>/dev/null)" = "$DESIRED" ]; then
    exit 0
fi

launcher_done=0
browser_done=0
[ -n "$DEFAULT_LAUNCHER_PKG" ] || launcher_done=1
[ -n "$DEFAULT_BROWSER_PKG" ] || browser_done=1

attempt=0
while [ "$attempt" -lt "$MAX_WAIT" ]; do
    if [ "$launcher_done" = 0 ] && pm path --user 0 "$DEFAULT_LAUNCHER_PKG" >/dev/null 2>&1; then
        if cmd role add-role-holder --user 0 android.app.role.HOME "$DEFAULT_LAUNCHER_PKG" >/dev/null 2>&1; then
            if [ -n "$DEFAULT_LAUNCHER_COMPONENT" ]; then
                cmd package set-home-activity --user 0 "$DEFAULT_LAUNCHER_COMPONENT" >/dev/null 2>&1 || true
            fi
            am start --user 0 -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 || true
            launcher_done=1
            log_msg "Applied default HOME launcher: $DEFAULT_LAUNCHER_PKG"
        fi
    fi

    if [ "$browser_done" = 0 ] && pm path --user 0 "$DEFAULT_BROWSER_PKG" >/dev/null 2>&1; then
        if cmd role add-role-holder --user 0 android.app.role.BROWSER "$DEFAULT_BROWSER_PKG" >/dev/null 2>&1; then
            browser_done=1
            log_msg "Applied default BROWSER: $DEFAULT_BROWSER_PKG"
        fi
    fi

    if [ "$launcher_done" = 1 ] && [ "$browser_done" = 1 ]; then
        mkdir -p "$(dirname "$MARKER")" 2>/dev/null || true
        printf '%s\n' "$DESIRED" > "$MARKER" 2>/dev/null || true
        exit 0
    fi

    attempt=$((attempt + 1))
    [ "$attempt" -lt "$MAX_WAIT" ] && sleep "$SLEEP_SEC"
done

log_msg "Timed out applying defaults (launcher_done=$launcher_done browser_done=$browser_done)"
exit 0
