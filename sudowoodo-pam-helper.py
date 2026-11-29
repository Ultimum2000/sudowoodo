#!/usr/bin/env python3
"""
Arch-family PAM helper for SudoWoodo.

Arch has no PAM profile manager, so enabling fingerprint sign-in means
editing the service files directly. This helper is intentionally narrow:

- It only ever adds or removes ONE exact auth line, always preceded by
  its own marker comment line, in a fixed set of service files:
  /etc/pam.d/sudo, /etc/pam.d/system-local-login, /etc/pam.d/polkit-1
  (files that don't exist are skipped).
- It never touches any other line, and it is idempotent.
- Removal only removes the managed line together with its marker.

Run as root (the app invokes it through pkexec):
    pam-arch-helper.py enable | disable | state
"state" prints enabled | disabled | partial | none and needs no root.
"""

import os
import sys

MARKER = "# sudowoodo: managed fingerprint line below"
LINE = "auth\t\tsufficient\tpam_fprintd.so"
TARGETS = [
    "/etc/pam.d/sudo",
    "/etc/pam.d/system-local-login",
    "/etc/pam.d/polkit-1",
]


def read_lines(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read().splitlines()


def write_lines(path, lines):
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")


def has_managed(lines):
    return LINE in lines


def enable_file(path):
    lines = read_lines(path)
    if has_managed(lines):
        return False
    # Insert before the first auth line so the finger is offered first,
    # with the password stack behind it as the fall-through.
    out = []
    inserted = False
    for line in lines:
        if not inserted and line.startswith("auth"):
            out.append(MARKER)
            out.append(LINE)
            inserted = True
        out.append(line)
    if not inserted:
        out.append(MARKER)
        out.append(LINE)
    write_lines(path, out)
    return True


def disable_file(path):
    lines = read_lines(path)
    if not has_managed(lines):
        return False
    out = []
    skip_marker = False
    for i, line in enumerate(lines):
        if line == MARKER and i + 1 < len(lines) and lines[i + 1] == LINE:
            skip_marker = True
            continue
        if line == LINE and i > 0 and lines[i - 1] == MARKER:
            continue
        out.append(line)
    write_lines(path, out)
    return True


def existing_targets():
    return [p for p in TARGETS if os.path.exists(p)]


def state():
    targets = existing_targets()
    if not targets:
        return "none"
    states = [has_managed(read_lines(p)) for p in targets]
    if all(states):
        return "enabled"
    if not any(states):
        return "disabled"
    return "partial"


def main(argv):
    if len(argv) != 2 or argv[1] not in ("enable", "disable", "state"):
        print(__doc__)
        return 2
    action = argv[1]
    if action == "state":
        print(state())
        return 0
    if os.geteuid() != 0:
        print("must run as root", file=sys.stderr)
        return 1
    fn = enable_file if action == "enable" else disable_file
    for path in existing_targets():
        fn(path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
