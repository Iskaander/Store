#!/bin/sh
# Swap the Cardputer Zero app store for the patched build from this fork.
#
#   store-patch install   download the build for the installed applaunch and use it
#   store-patch remove    go back to the stock store and remove everything this added
#   store-patch status    show what is installed
#
# The stock binary is moved aside with dpkg-divert, so applaunch updates keep
# landing next to ours instead of overwriting it. After every dpkg run a hook
# checks whether applaunch changed version; if it did, the stock store is put
# back until a patched build for the new version is installed.

set -eu

REPO="Iskaander/Store"
BIN="/usr/share/APPLaunch/bin/M5CardputerZero-AppStore"
STOCK="$BIN.stock"
STATE_DIR="/var/lib/store-patch"
SELF="/usr/local/sbin/store-patch"
HOOK="/etc/dpkg/dpkg.cfg.d/store-patch"
DESKTOP="/usr/share/APPLaunch/applications/store-patch.desktop"
SUDOERS="/etc/sudoers.d/store-patch"

log() { echo "store-patch: $*"; }

launcher_version() {
    dpkg-query -W -f='${Version}' applaunch 2>/dev/null | sed 's/-.*//'
}

is_diverted() {
    [ -n "$(dpkg-divert --listpackage "$BIN" 2>/dev/null)" ]
}

need_root() {
    if [ "$(id -u)" -ne 0 ]; then
        exec sudo "$0" "$@"
    fi
}

put_stock_back() {
    # Called from the dpkg hook: no dpkg-divert here (dpkg may still hold its lock),
    # just copy the stock binary over ours. The diversion stays in place.
    [ -f "$STOCK" ] || return 0
    cp "$STOCK" "$BIN.new" && chmod 0755 "$BIN.new" && mv -f "$BIN.new" "$BIN"
    echo stock > "$STATE_DIR/active"
}

cmd_install() {
    version=$(launcher_version)
    [ -n "$version" ] || { log "applaunch is not installed"; return 1; }
    url="https://github.com/$REPO/releases/download/store-for-launcher-v$version"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT

    log "applaunch $version, downloading the patched store"
    if ! curl -fsSL -o "$tmp/M5CardputerZero-AppStore" "$url/M5CardputerZero-AppStore" ||
       ! curl -fsSL -o "$tmp/M5CardputerZero-AppStore.sha256" "$url/M5CardputerZero-AppStore.sha256"; then
        log "no build for applaunch $version yet, keeping the current store"
        return 1
    fi
    (cd "$tmp" && sha256sum -c --quiet M5CardputerZero-AppStore.sha256) ||
        { log "checksum mismatch, not installing"; return 1; }
    [ "$(head -c 4 "$tmp/M5CardputerZero-AppStore" | od -An -c | tr -d ' ')" = '177ELF' ] ||
        { log "download is not a binary, not installing"; return 1; }

    mkdir -p "$STATE_DIR"
    if ! is_diverted; then
        dpkg-divert --local --rename --divert "$STOCK" --add "$BIN" || return 1
    fi
    install -m 0755 "$tmp/M5CardputerZero-AppStore" "$BIN.new" || return 1
    mv -f "$BIN.new" "$BIN" || return 1
    echo "$version" > "$STATE_DIR/launcher"
    echo patched > "$STATE_DIR/active"

    # Keep a copy of this script, the dpkg hook and a launcher entry to re-run it.
    if [ "$(readlink -f "$0")" != "$SELF" ]; then
        install -D -m 0755 "$0" "$SELF"
    fi
    mkdir -p "$(dirname "$HOOK")"
    echo "post-invoke=\"if [ -x $SELF ]; then $SELF check || true; fi\"" > "$HOOK"
    cat > "$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=Store Patch
Comment=Reinstall the patched app store after an update
Exec=/usr/bin/sudo $SELF install --pause
Icon=share/images/appstore.png
Terminal=true
StartupNotify=false
EOF
    # Let the user run just this script as root without a password, so updating the
    # patch does not need it. Nothing else changes in sudo.
    user="${SUDO_USER:-pi}"
    if [ "$user" != root ]; then
        echo "$user ALL=(root) NOPASSWD: $SELF" > "$tmp/sudoers"
        if visudo -cf "$tmp/sudoers" >/dev/null; then
            install -m 0440 "$tmp/sudoers" "$SUDOERS"
        fi
    fi
    log "done, reopen the store to use it"
}

cmd_check() {
    [ -f "$STATE_DIR/launcher" ] || return 0
    [ "$(cat "$STATE_DIR/active" 2>/dev/null)" = patched ] || return 0
    version=$(launcher_version)
    if [ "$version" != "$(cat "$STATE_DIR/launcher")" ]; then
        put_stock_back
        logger -t store-patch "applaunch is now $version, stock store restored" 2>/dev/null || true
        log "applaunch changed to $version, stock store restored (run Store Patch to update)"
    fi
}

cmd_remove() {
    if is_diverted; then
        rm -f "$BIN"
        dpkg-divert --local --rename --divert "$STOCK" --remove "$BIN"
    fi
    rm -f "$HOOK" "$DESKTOP" "$SUDOERS" "$SELF"
    rm -rf "$STATE_DIR"
    log "stock store restored"
}

cmd_status() {
    echo "applaunch:      $(launcher_version)"
    echo "built for:      $(cat "$STATE_DIR/launcher" 2>/dev/null || echo -)"
    echo "active store:   $(cat "$STATE_DIR/active" 2>/dev/null || echo stock)"
    echo "diversion:      $(is_diverted && echo yes || echo no)"
}

action="${1:-install}"
pause="no"
[ "${2:-}" = "--pause" ] && pause="yes"
case "$action" in
    install) need_root "$@"; status=0; cmd_install || status=$? ;;
    remove)  need_root "$@"; status=0; cmd_remove || status=$? ;;
    check)   cmd_check; exit 0 ;;
    status)  cmd_status; exit 0 ;;
    *) echo "usage: $0 install|remove|status"; exit 2 ;;
esac
if [ "$pause" = yes ]; then
    printf 'Press Enter to close'
    read -r _ || true
fi
exit "$status"
