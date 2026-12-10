#!/bin/bash
# Restores every right that install-auth.sh admin wrapped, then removes the SudoWoodoAuth plugin and
# the org.sudowoodo.* rights. Run with sudo.
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
O=/usr/local/etc/sudowoodo/rights-orig; bad=0
if [ -d "$O" ]; then
  for f in "$O"/*.plist; do
    [ -f "$f" ] || continue; r=$(basename "$f" .plist)
    if security authorizationdb write "$r" < "$f" 2>/dev/null; then echo "restored $r"; rm -f "$f"; else echo "FAILED to restore $r"; bad=1; fi
  done
fi
[ $bad = 0 ] || { echo "STOP: some rights were not restored; the plugin stays so they keep working"; exit 1; }
for r in org.sudowoodo.test org.sudowoodo.test-bg org.sudowoodo.test-user org.sudowoodo.test-lock org.sudowoodo.admin-password org.sudowoodo.finger org.sudowoodo.fingerbg org.sudowoodo.finger-user; do
  security authorizationdb remove $r >/dev/null 2>&1 && echo "removed right $r"
done
for r in $(sqlite3 /var/db/auth.db "select name from rules where name like 'org.sudowoodo.orig.%';"); do
  security authorizationdb remove "$r" >/dev/null 2>&1 && echo "removed copy $r"
done
rm -rf /Library/Security/SecurityAgentPlugins/SudoWoodoAuth.bundle && echo "removed plugin"
