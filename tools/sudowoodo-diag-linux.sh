#!/bin/bash
# sudowoodo-diag-linux.sh - collects what's needed to debug fingerprint sign-in on Linux (fprintd +
# libfprint + SudoWoodo's PAM switch) into one archive in your home folder, ready to attach to an issue.
# Read-only, except that --debug restarts fprintd once with full debug logging (then puts it back).
#   bash tools/sudowoodo-diag-linux.sh            config, versions and the last 24 h of fprintd logs
#   bash tools/sudowoodo-diag-linux.sh --debug    also captures a debug-level fprintd log while you run
#                                                 one `fprintd-verify` (touch the sensor when asked); needs sudo
# PRIVACY: contains your user name and print ids. No fingerprint images, no passwords.
TS=$(date +%Y%m%d-%H%M%S); OUT=$(mktemp -d)/sudowoodo-diag-linux-$TS; mkdir -p "$OUT"
H=${HOURS:-24}; HERE="$(cd "$(dirname "$0")/.." && pwd)"
echo "collecting into $OUT ..."
{ date; cat /etc/os-release; uname -a; } > "$OUT/system.txt" 2>&1
{ lsusb 2>&1; echo; lsusb -v -d 06cb:00e9 2>&1 | head -80; } > "$OUT/usb.txt"
{ for p in fprintd libfprint-2-2 libpam-fprintd libfprint fprintd-pam; do
    dpkg-query -W "$p" 2>/dev/null || rpm -q "$p" 2>/dev/null || pacman -Q "$p" 2>/dev/null; done
  fprintd-list "$USER" 2>&1
  echo "== /var/lib/fprint"; sudo -n ls -lR /var/lib/fprint 2>&1 || echo "(run with sudo access to list stored records)"; } > "$OUT/fprintd.txt"
{ for f in /etc/pam.d/common-auth /etc/pam.d/sudo /etc/pam.d/system-local-login /etc/pam.d/polkit-1 \
           /etc/pam.d/gdm-fingerprint /etc/pam.d/system-auth; do [ -f "$f" ] && { echo "== $f"; cat "$f"; }; done
  [ -x "$HERE/sudowoodo.py" ] && { echo "== sudowoodo --pam-info"; python3 "$HERE/sudowoodo.py" --pam-info; }
  command -v sudowoodo >/dev/null && { echo "== sudowoodo --pam-info (installed)"; sudowoodo --pam-info; }
} > "$OUT/pam.txt" 2>&1
journalctl -u fprintd --since "-${H}h" --no-pager > "$OUT/fprintd-journal.txt" 2>&1
journalctl --since "-${H}h" --no-pager -t sudo -t polkitd -t gdm-fingerprint 2>/dev/null | grep -i -E 'fprint|finger' > "$OUT/auth-journal.txt"
if [ "$1" = --debug ]; then
  echo "Restarting fprintd with debug logging; touch the sensor when fprintd-verify asks."
  FP=$(ls /usr/libexec/fprintd /usr/lib/fprintd/fprintd 2>/dev/null | head -1)
  if [ -z "$FP" ]; then echo "fprintd binary not found" > "$OUT/fprintd-debug.txt"; else
    sudo systemctl stop fprintd
    sudo env G_MESSAGES_DEBUG=all "$FP" -t > "$OUT/fprintd-debug.txt" 2>&1 &
    sleep 2; timeout 30 fprintd-verify > "$OUT/verify.txt" 2>&1
    sudo pkill -f "$FP -t"; sudo systemctl start fprintd 2>/dev/null || true
  fi
fi
A=~/sudowoodo-diag-linux-$TS.tar.gz
tar -C "$(dirname "$OUT")" -czf "$A" "$(basename "$OUT")" && rm -rf "$(dirname "$OUT")"
echo "wrote $A"; echo "Check it for anything you don't want to share, then attach it to your issue."
