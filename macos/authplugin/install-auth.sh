#!/bin/bash
# install-auth.sh [test|admin|everyday] - SudoWoodo authorization plugin. Run with sudo. Backups first.
#   test  : plugin + four NEW test-only rights (org.sudowoodo.*). Nothing existing changes.
#   admin : also wraps each admin-prompt RIGHT whose rule is exactly "authenticate-admin-nonshared" as
#           "fingerprint OR authenticate-admin-nonshared" (k-of-n 1). macOS forbids editing the shared
#           rule itself, so the rights are wrapped one by one. Originals are saved in
#           /usr/local/etc/sudowoodo/rights-orig/ and restored by uninstall-auth.sh. Login window untouched.
# Undo: sudo bash uninstall-auth.sh   (sudo by fingerprint keeps working, so you can always run it)
set -e
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
MODE=${1:-test}
RULES="org.sudowoodo.finger org.sudowoodo.fingerbg org.sudowoodo.finger-user org.sudowoodo.test org.sudowoodo.test-bg org.sudowoodo.test-user"
U=${SUDO_USER:?run with sudo from your own account}; B=/Users/$U/sudowoodo-build; HERE="$(cd "$(dirname "$0")" && pwd)"
TS=$(date +%Y%m%d-%H%M); BK=${SUDOWOODO_BACKUP_DIR:-/usr/local/etc/sudowoodo/backups}/auth-$TS; mkdir -p "$BK"; chmod 700 "$BK"
[ -d "$B/SudoWoodoAuth.bundle" ] || { echo "build first: bash build-auth.sh"; exit 1; }
[ -f /usr/local/etc/sudowoodo/allowed ] || { echo "no /usr/local/etc/sudowoodo/allowed (install the sudo part first)"; exit 1; }
for r in $RULES; do
  security authorizationdb read $r > "$BK/$r.before.plist" 2>/dev/null || echo "$r did not exist" >> "$BK/README.txt"
done
cp /var/db/auth.db "$BK/auth.db.before" 2>/dev/null || true
D=/Library/Security/SecurityAgentPlugins/SudoWoodoAuth.bundle
rm -rf "$D"; cp -R "$B/SudoWoodoAuth.bundle" "$D"; chown -R root:wheel "$D"; chmod -R go-w "$D"
for r in $RULES; do
  security authorizationdb write $r < "$HERE/rules/$r.plist" 2>/dev/null
done
# leftover from the first admin attempt (harmless, never used)
security authorizationdb remove org.sudowoodo.admin-password >/dev/null 2>&1 || true
rm -f /usr/local/etc/sudowoodo/authenticate-admin-nonshared.original.plist

if [ "$MODE" = admin ]; then
  O=/usr/local/etc/sudowoodo/rights-orig; install -d -o root -g wheel -m 755 "$O"
  T=$(mktemp -d); wrapped=0; skipped=0
  names=$(sqlite3 /var/db/auth.db "select distinct r.name from rules r join delegates_map m on m.r_id=r.id join rules d on d.id=m.d_id where d.name='authenticate-admin-nonshared' order by r.name;")
  for r in $names; do
    case "$r" in org.sudowoodo.*) continue;; esac
    f="$T/$r.plist"
    security authorizationdb read "$r" > "$f" 2>/dev/null || { skipped=$((skipped+1)); continue; }
    cls=$(plutil -extract class raw -o - "$f" 2>/dev/null || true)
    rl=$(plutil -extract rule json -o - "$f" 2>/dev/null | tr -d ' \n' || true)
    if [ "$cls" != rule ] || [ "$rl" != '["authenticate-admin-nonshared"]' ] || plutil -extract k-of-n raw -o - "$f" >/dev/null 2>&1; then
      echo "  skip $r (class=$cls rule=$rl)"; skipped=$((skipped+1)); continue
    fi
    [ -f "$O/$r.plist" ] || cp "$f" "$O/$r.plist"
    cp "$f" "$BK/$r.before.plist"
    plutil -replace rule -json '["org.sudowoodo.finger","authenticate-admin-nonshared"]' "$f"
    plutil -replace k-of-n -integer 1 "$f"
    if security authorizationdb write "$r" < "$f" 2>/dev/null; then echo "  wrapped $r"; wrapped=$((wrapped+1));
    else echo "  FAILED to wrap $r (left as is)"; rm -f "$O/$r.plist"; skipped=$((skipped+1)); fi
  done
  rm -rf "$T"
  echo "wrapped $wrapped rights, skipped $skipped. Originals: $O"
fi
if [ "$MODE" = everyday ]; then
  # Everyday admin prompts are class "user" rights that go straight to Apple's password step. Each listed
  # right is copied to org.sudowoodo.orig.<right> and replaced by "fingerprint OR that copy".
  LIST="system.preferences system.preferences.accounts system.preferences.datetime system.preferences.energysaver
        system.preferences.network system.preferences.printing system.preferences.security system.preferences.sharing
        system.preferences.softwareupdate system.preferences.startupdisk system.preferences.timemachine
        system.preferences.accessibility system.privilege.admin system.install.software com.apple.auth.admin
        com.apple.desktopservices com.apple.ServiceManagement.blesshelper com.apple.XType.fontmover.install
        com.apple.XType.fontmover.remove"
  O=/usr/local/etc/sudowoodo/rights-orig; install -d -o root -g wheel -m 755 "$O"
  T=$(mktemp -d); wrapped=0; skipped=0
  for r in $LIST; do
    f="$T/$r.plist"
    security authorizationdb read "$r" > "$f" 2>/dev/null || { echo "  skip $r (not found)"; skipped=$((skipped+1)); continue; }
    cls=$(plutil -extract class raw -o - "$f" 2>/dev/null || true)
    grp=$(plutil -extract group raw -o - "$f" 2>/dev/null || true)
    mech=$(plutil -extract mechanisms json -o - "$f" 2>/dev/null | tr -d ' \n' || true)
    if [ "$cls" != user ] || [ "$grp" != admin ] || { [ -n "$mech" ] && [ "$mech" != "[]" ]; }; then
      echo "  skip $r (class=$cls group=$grp mechanisms=$mech)"; skipped=$((skipped+1)); continue
    fi
    [ -f "$O/$r.plist" ] || cp "$f" "$O/$r.plist"
    cp "$f" "$BK/$r.before.plist"
    security authorizationdb write "org.sudowoodo.orig.$r" < "$O/$r.plist" 2>/dev/null || { echo "  FAILED copy $r"; rm -f "$O/$r.plist"; skipped=$((skipped+1)); continue; }
    cat > "$T/w.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>class</key><string>rule</string>
  <key>comment</key><string>SudoWoodo: fingerprint, or Apple's original rule (org.sudowoodo.orig.$r). Undo: sudo bash uninstall-auth.sh</string>
  <key>k-of-n</key><integer>1</integer>
  <key>rule</key><array><string>org.sudowoodo.finger-user</string><string>org.sudowoodo.orig.$r</string></array>
</dict></plist>
P
    if security authorizationdb write "$r" < "$T/w.plist" 2>/dev/null; then echo "  wrapped $r"; wrapped=$((wrapped+1));
    else echo "  FAILED to wrap $r (left as is)"; rm -f "$O/$r.plist"; skipped=$((skipped+1)); fi
  done
  rm -rf "$T"
  echo "wrapped $wrapped rights, skipped $skipped. Originals: $O"
fi
echo "backups in $BK"; echo "installed $D ($MODE)"
