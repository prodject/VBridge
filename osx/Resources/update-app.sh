#!/bin/sh
# Runs as the current user, after an explicit Download & Install confirmation.
# No sudo, VPN helper RPC or network changes are used to replace the application.
set -eu
pid=$1
staged=$2
target=$3
work=$4
version=$5
parent=$(/usr/bin/dirname "$target")
backup="$parent/.VBridge.previous.app"
replacement=""
complete=no
identity() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null; }
finish() {
    if [ "$complete" != yes ]; then
        if [ -d "$backup" ] && [ "$moved_old" = yes ]; then
            if [ -e "$target" ]; then /bin/mv "$target" "$work/failed-update.app" || true; fi
            /bin/mv "$backup" "$target" || true
        fi
        /usr/bin/open -n "$target" >/dev/null 2>&1 || true
        /usr/bin/osascript -e 'display alert "VBridge update failed" message "The previous application was kept or restored. You can try again from Settings."' >/dev/null 2>&1 || true
    fi
    if [ -n "$replacement" ] && [ -d "$replacement" ]; then /bin/rm -rf "$replacement"; fi
}
moved_old=no
trap finish EXIT
# Wait for the old process to release its app before swapping bundles.
attempt=0
while /bin/kill -0 "$pid" 2>/dev/null; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 240 ] || exit 1
    /bin/sleep 0.25
done
[ "$(identity "$target")" = com.prodject.vbridge.mac ]
[ "$(identity "$staged")" = com.prodject.vbridge.mac ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$staged/Contents/Info.plist")" = "$version" ]
[ -w "$parent" ]
replacement=$(/usr/bin/mktemp -d "$parent/.vbridge-install.XXXXXX")
/usr/bin/ditto "$staged" "$replacement/VBridge.app"
/usr/bin/codesign --verify --deep --strict "$replacement/VBridge.app"
# Retain exactly one rollback copy; refuse to overwrite unrelated files.
if [ -e "$backup" ]; then
    [ "$(identity "$backup")" = com.prodject.vbridge.mac ]
    /bin/rm -rf "$backup"
fi
/bin/mv "$target" "$backup"
moved_old=yes
/bin/mv "$replacement/VBridge.app" "$target"
/usr/bin/open -n "$target" --args --vbridge-updated
complete=yes
# Download/staging artifacts contain no user settings and are no longer needed.
/bin/rm -rf "$staged" "$work/VBridge.dmg"
/bin/rmdir "$work/volume" 2>/dev/null || true
