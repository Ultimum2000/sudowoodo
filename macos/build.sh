#!/bin/bash
# Builds the CLI and the PAM module into ~/sudowoodo-build (no sudo, installs nothing).
#   bash build.sh            release build
#   DEBUG=1 bash build.sh    debug build: every USB frame/event goes to the unified log (see sudowoodo-diag.sh)
cd "$(dirname "$0")" || exit 1
B=~/sudowoodo-build; mkdir -p "$B"
if [ "${DEBUG:-0}" = 1 ]; then OPT="-O0 -g -DSUDOWOODO_DEBUG"; V=debug; else OPT="-O2"; V=release; fi
F="$OPT -Wall -framework IOKit -framework CoreFoundation"
clang $F fp_bmkt.c sudowoodo-fp.c -o "$B/sudowoodo-fp" || { echo "BUILD FAILED (cli)"; exit 1; }
clang $F -dynamiclib -lpam fp_bmkt.c pam_sudowoodo.c -o "$B/pam_sudowoodo.so" || { echo "BUILD FAILED (pam)"; exit 1; }
clang $OPT -Wall -lpam pamtest.c -o "$B/pamtest" || { echo "BUILD FAILED (pamtest)"; exit 1; }
codesign -f -s - "$B/pam_sudowoodo.so" "$B/sudowoodo-fp" "$B/pamtest" 2>&1 | grep -v 'replacing existing' 
echo "$V" > "$B/VARIANT"
ls -la "$B"; echo "BUILD OK ($V)"
