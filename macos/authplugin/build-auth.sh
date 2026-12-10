#!/bin/bash
# Builds the authorization plugin bundle + authtest into ~/sudowoodo-build (no sudo, installs nothing).
cd "$(dirname "$0")" || exit 1
# DEBUG=1 bash build-auth.sh builds the debug variant (USB frames to the unified log).
B=~/sudowoodo-build; BUN="$B/SudoWoodoAuth.bundle"; mkdir -p "$BUN/Contents/MacOS"
if [ "${DEBUG:-0}" = 1 ]; then OPT="-O0 -g -DSUDOWOODO_DEBUG"; V=debug; else OPT="-O2"; V=release; fi
clang $OPT -Wall -fobjc-arc -bundle -o "$BUN/Contents/MacOS/SudoWoodoAuth" SudoWoodoAuth.m ../fp_bmkt.c \
  -framework Foundation -framework AppKit -framework Security -framework IOKit -framework CoreFoundation \
  || { echo "BUILD FAILED (plugin)"; exit 1; }
cp Info.plist "$BUN/Contents/Info.plist"
clang -O2 -Wall authtest.c -framework Security -o "$B/authtest" || { echo "BUILD FAILED (authtest)"; exit 1; }
codesign -f -s - "$BUN" "$B/authtest" 2>&1 | grep -v 'replacing existing'
codesign -dv "$BUN" 2>&1 | grep -E 'Identifier|Signature'
echo "$V" > "$B/AUTH-VARIANT"
echo "BUILD OK ($V)"
