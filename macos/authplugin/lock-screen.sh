#!/bin/bash
# lock-screen.sh test|on|off - fingerprint unlock at the lock screen. Run with sudo.
#   test : adds the test right org.sudowoodo.test-lock (same shape as the lock rule). Try: ~/sudowoodo-build/authtest org.sudowoodo.test-lock
#   on   : switches system.login.screensaver from Apple's modern lock screen (use-login-window-ui) to the classic
#          dialog with SudoWoodo first. Apple's original is saved and "off" puts it back.
#   off  : restores Apple's lock screen rule.
# EXPERIMENTAL. The classic lock screen has a plain black background (Apple's legacy path) and may also need
#   sudo defaults write /Library/Preferences/com.apple.loginwindow screenUnlockMode -int 2   (then log out/in)
# Undo that with: sudo defaults delete /Library/Preferences/com.apple.loginwindow screenUnlockMode
# SAFETY NET: your password always works at the lock screen. Keep an SSH session or a second admin
# account handy before trying this, then run: sudo bash lock-screen.sh off
set -e
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"; O=/usr/local/etc/sudowoodo/rights-orig; R=system.login.screensaver
TS=$(date +%Y%m%d-%H%M); BK=${SUDOWOODO_BACKUP_DIR:-/usr/local/etc/sudowoodo/backups}/lock-$TS; mkdir -p "$BK"; chmod 700 "$BK"
security authorizationdb read $R > "$BK/$R.before.plist" 2>/dev/null
[ -d /Library/Security/SecurityAgentPlugins/SudoWoodoAuth.bundle ] || { echo "plugin not installed: sudo bash install-auth.sh test"; exit 1; }
case "${1:-test}" in
  test) security authorizationdb write org.sudowoodo.test-lock < "$HERE/rules/org.sudowoodo.test-lock.plist" 2>/dev/null
        echo "test right added. Now run (not as root): ~/sudowoodo-build/authtest org.sudowoodo.test-lock";;
  on)   install -d -o root -g wheel -m 755 "$O"
        if grep -q org.sudowoodo "$BK/$R.before.plist"; then echo "already on"; else
          cp "$BK/$R.before.plist" "$O/$R.plist"
          security authorizationdb write $R < "$HERE/rules/$R.sudowoodo.plist" 2>/dev/null
        fi
        echo "lock screen rule now:"; security authorizationdb read $R 2>/dev/null | grep -A3 '<key>rule'
        echo "Test: lock with Ctrl+Cmd+Q, press a key, touch the sensor. Undo: sudo bash lock-screen.sh off";;
  off)  if [ -f "$O/$R.plist" ]; then security authorizationdb write $R < "$O/$R.plist" 2>/dev/null && rm -f "$O/$R.plist"
        else security authorizationdb write $R use-login-window-ui 2>/dev/null; fi
        echo "lock screen rule now:"; security authorizationdb read $R 2>/dev/null | grep -A3 '<key>rule';;
  *) echo "usage: sudo bash lock-screen.sh test|on|off"; exit 1;;
esac
echo "backup in $BK"
