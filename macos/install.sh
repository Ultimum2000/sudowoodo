#!/bin/bash
# install.sh - installs pam_sudowoodo in two safe steps. Run with sudo. Backups first; uninstall.sh reverts.
#   sudo bash install.sh test [print-id ...]  -> module + allowed file + a SEPARATE test service (sudo untouched)
#   sudo bash install.sh sudo [print-id ...]  -> also enable it for sudo via /etc/pam.d/sudo_local
# Print ids: the ones you pass, else every id for your account that `sudowoodo-fp identify`, `enroll`
# or the app has recorded (~/Library/Application Support/SudoWoodo/prints.txt). Run that first.
# Backups go to /usr/local/etc/sudowoodo/backups/<time> (override with SUDOWOODO_BACKUP_DIR).
set -e
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
[ -n "$SUDO_USER" ] && [ "$SUDO_USER" != root ] || { echo "run with sudo from your own account"; exit 1; }
MODE=${1:-test}; shift || true; U=$SUDO_USER; IDS="$*"
REG="/Users/$U/Library/Application Support/SudoWoodo/prints.txt"
if [ -z "$IDS" ] && [ -f "$REG" ]; then IDS=$(grep -E "^FP1-[0-9]{8}-[0-9]+-[0-9A-Fa-f]+-$U\$" "$REG" || true); fi
B=/Users/$U/sudowoodo-build; TS=$(date +%Y%m%d-%H%M); BK=${SUDOWOODO_BACKUP_DIR:-/usr/local/etc/sudowoodo/backups}/$TS
[ -f "$B/pam_sudowoodo.so" ] || { echo "build first: bash build.sh"; exit 1; }
mkdir -p "$BK"; chmod 700 "$BK"; cat /etc/pam.d/sudo > "$BK/sudo"; if [ -f /etc/pam.d/sudo_local ]; then cat /etc/pam.d/sudo_local > "$BK/sudo_local"; fi
echo "backups in $BK"
install -d -o root -g wheel -m 755 /usr/local/lib/pam /usr/local/etc/sudowoodo
install -o root -g wheel -m 444 "$B/pam_sudowoodo.so" /usr/local/lib/pam/pam_sudowoodo.so
A=/usr/local/etc/sudowoodo/allowed
[ -f $A ] || printf '# <macos-user> <on-chip print id>\n' > $A
for ID in $IDS; do grep -q " $ID\$" $A || { printf '%s %s\n' "$U" "$ID" >> $A; echo "allowed: $U $ID"; }; done
grep -q "^$U " $A || echo "NOTE: no print is allowed for $U yet. Run ~/sudowoodo-build/sudowoodo-fp identify (or enroll), then re-run this."
chown root:wheel /usr/local/etc/sudowoodo/allowed; chmod 644 /usr/local/etc/sudowoodo/allowed
printf 'auth sufficient /usr/local/lib/pam/pam_sudowoodo.so\nauth required pam_deny.so\n' > /etc/pam.d/sudowoodo-test
chmod 444 /etc/pam.d/sudowoodo-test
echo "installed module + test service. Test: $B/pamtest"
if [ "$MODE" = sudo ]; then
  if [ -f /etc/pam.d/sudo_local ] && grep -q pam_sudowoodo /etc/pam.d/sudo_local; then echo "sudo_local already has it"; else
    printf '# sudo_local: local config file which survives system update and is included for sudo\nauth       sufficient     /usr/local/lib/pam/pam_sudowoodo.so\n' > /etc/pam.d/sudo_local.new
    [ -f /etc/pam.d/sudo_local ] && grep -v '^#' /etc/pam.d/sudo_local | grep -v pam_sudowoodo >> /etc/pam.d/sudo_local.new || true
    chmod 444 /etc/pam.d/sudo_local.new; mv /etc/pam.d/sudo_local.new /etc/pam.d/sudo_local
  fi
  echo "sudo_local now:"; cat /etc/pam.d/sudo_local
fi
