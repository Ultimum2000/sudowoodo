#!/bin/bash
# uninstall.sh - removes pam_sudowoodo everywhere. Run with sudo. Keeps the allowed file unless --all.
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
if [ -f /etc/pam.d/sudo_local ]; then
  grep -v pam_sudowoodo /etc/pam.d/sudo_local > /tmp/sudo_local.$$
  if grep -q '^[^#]' /tmp/sudo_local.$$; then cat /tmp/sudo_local.$$ > /etc/pam.d/sudo_local; else rm -f /etc/pam.d/sudo_local; fi
  rm -f /tmp/sudo_local.$$
fi
rm -f /etc/pam.d/sudowoodo-test /usr/local/lib/pam/pam_sudowoodo.so
[ "$1" = --all ] && rm -rf /usr/local/etc/sudowoodo
echo "removed. sudo is back to password only."
