#!/bin/bash
# sudowoodo-diag.sh - collects everything needed to debug SudoWoodo on macOS into one archive on the
# Desktop, ready to attach to a GitHub issue. Read-only: changes nothing. No sudo needed (with sudo it
# can also read the backups folder).
#   bash sudowoodo-diag.sh              logs from the last 24 h
#   HOURS=2 bash sudowoodo-diag.sh      a shorter window
#   bash sudowoodo-diag.sh --identify   also runs one live identify (touch the sensor when asked)
# For the most detail, rebuild the debug variant first (DEBUG=1 bash build.sh, and the same for
# build-auth.sh / app/build-app.sh), reproduce the problem, then run this.
# PRIVACY: the archive contains your macOS user name and your print ids (FP1-...-<user>). It holds no
# fingerprint images or templates (those never leave the sensor) and no passwords.
H=${HOURS:-24}; TS=$(date +%Y%m%d-%H%M%S); U=$(id -un)
HOME_U=$(dscl . -read "/Users/${SUDO_USER:-$U}" NFSHomeDirectory 2>/dev/null | awk '{print $2}'); HOME_U=${HOME_U:-$HOME}
OUT=$(mktemp -d)/sudowoodo-diag-$TS; mkdir -p "$OUT"
B=$HOME_U/sudowoodo-build; S=/usr/local/etc/sudowoodo
run() { local f=$1; shift; { echo "\$ $*"; "$@" 2>&1; echo "(exit $?)"; } > "$OUT/$f"; }
echo "collecting into $OUT ..."

{ date; sw_vers; uname -a; sysctl -n machdep.cpu.brand_string hw.model 2>/dev/null; csrutil status 2>&1; } > "$OUT/system.txt"

# Sensor (USB 06cb:00e9 = vendor 1739, product 233)
ioreg -l -w0 -r -c IOUSBHostDevice 2>/dev/null | awk '
  /^\+-o/ { if (b ~ /"idVendor" = 1739/ && b ~ /"idProduct" = 233/) printf "%s", b; b = "" }
  { b = b $0 "\n" } END { if (b ~ /"idVendor" = 1739/ && b ~ /"idProduct" = 233/) printf "%s", b }' > "$OUT/sensor-ioreg.txt"
[ -s "$OUT/sensor-ioreg.txt" ] || echo "SENSOR NOT FOUND in IORegistry (06cb:00e9)" > "$OUT/sensor-ioreg.txt"
ioreg -l -w0 -r -c IOUSBHostInterface 2>/dev/null | grep -E '^\+-o|idVendor|idProduct|UsbExclusiveOwner|IOUserClientCreator' \
  | grep -B1 -A3 '"idVendor" = 1739' > "$OUT/sensor-interfaces.txt"

# Builds and installed parts
{ echo "== build folder $B"; ls -la "$B" "$B/SudoWoodoAuth.bundle/Contents/MacOS" 2>&1
  echo "== variants"; for v in VARIANT AUTH-VARIANT; do echo "$v: $(cat "$B/$v" 2>/dev/null || echo unknown)"; done
  echo "== installed"; ls -la /usr/local/lib/pam/pam_sudowoodo.so /Library/Security/SecurityAgentPlugins/SudoWoodoAuth.bundle/Contents/MacOS \
     "$HOME_U/Applications/SudoWoodo.app/Contents/MacOS" 2>&1
  echo "== code signatures"
  for f in /usr/local/lib/pam/pam_sudowoodo.so /Library/Security/SecurityAgentPlugins/SudoWoodoAuth.bundle \
           "$HOME_U/Applications/SudoWoodo.app" "$B/sudowoodo-fp"; do
    [ -e "$f" ] && { echo "-- $f"; codesign -dv "$f" 2>&1 | grep -E 'Identifier|Signature|CDHash'; shasum -a 256 "$f" 2>/dev/null; }
  done; } > "$OUT/install.txt"

# Configuration
{ echo "== $S"; ls -la "$S" "$S/rights-orig" 2>&1
  echo "== $S/allowed"; cat "$S/allowed" 2>&1
  echo "== app registry"; cat "$HOME_U/Library/Application Support/SudoWoodo/prints.txt" 2>&1
  echo "== /etc/pam.d/sudo"; cat /etc/pam.d/sudo; echo "== /etc/pam.d/sudo_local"; cat /etc/pam.d/sudo_local 2>&1
  echo "== /etc/pam.d/sudowoodo-test"; cat /etc/pam.d/sudowoodo-test 2>&1
  echo "== loginwindow"; defaults read /Library/Preferences/com.apple.loginwindow screenUnlockMode 2>&1
  fdesetup status 2>&1; } > "$OUT/config.txt"

# Authorization rights: ours, the ones we wrapped, and the lock screen
mkdir -p "$OUT/rights"
R="org.sudowoodo.finger org.sudowoodo.fingerbg org.sudowoodo.finger-user org.sudowoodo.test org.sudowoodo.test-bg
   org.sudowoodo.test-user org.sudowoodo.test-lock system.login.screensaver authenticate-admin-nonshared"
for f in "$S"/rights-orig/*.plist; do [ -f "$f" ] && R="$R $(basename "$f" .plist) org.sudowoodo.orig.$(basename "$f" .plist)"; done
for r in $R; do security authorizationdb read "$r" > "$OUT/rights/$r.plist" 2>&1; done

# Logs: our subsystems, the PAM module, and the SecurityAgent around them
log show --last "${H}h" --info --debug --style syslog \
  --predicate 'subsystem BEGINSWITH "org.sudowoodo" OR eventMessage CONTAINS "pam_sudowoodo" OR eventMessage CONTAINS "SudoWoodo"' \
  > "$OUT/log-sudowoodo.txt" 2>&1
log show --last "${H}h" --style syslog \
  --predicate '(process == "authd" OR process BEGINSWITH "SecurityAgent") AND (eventMessage CONTAINS[c] "sudowoodo" OR eventMessage CONTAINS[c] "mechanism" OR eventMessage CONTAINS[c] "Failed to authorize")' \
  > "$OUT/log-authd.txt" 2>&1

if [ "$1" = --identify ] && [ -x "$B/sudowoodo-fp" ]; then
  echo "Touch the sensor now (15 s)..."; "$B/sudowoodo-fp" -v identify > "$OUT/identify.txt" 2>&1
fi

A="$HOME_U/Desktop/sudowoodo-diag-$TS.tar.gz"
tar -C "$(dirname "$OUT")" -czf "$A" "$(basename "$OUT")" && rm -rf "$(dirname "$OUT")"
[ -n "$SUDO_USER" ] && chown "$SUDO_USER" "$A"
echo "wrote $A"; echo "Check it for anything you don't want to share, then attach it to your issue."
