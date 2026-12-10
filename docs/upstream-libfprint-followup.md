# Follow-up for libfprint #943 (06cb:00e9 / Synaptics FS7606)

Two pieces of text for the libfprint project, ready to paste:

1. a comment on [libfprint #943](https://gitlab.freedesktop.org/libfprint/libfprint/-/issues/943), which reported that this sensor works in plaintext BMKT mode with stock libfprint, and
2. a request to correct the wiki entry that lists `06CB:00E9` as "Not supportable".

---

## 1. Comment on #943

> **Follow-up: second, independent confirmation from macOS, plus the negative control**
>
> Since filing this I have written a small userspace driver for the same sensor on macOS (IOKit, no kext), reimplementing the plaintext BMKT protocol from the `synaptics` driver source. Results on the same unit (HP EliteBook x360 1040 G8, FS7606, `06cb:00e9`):
>
> - **Prints enrolled by stock libfprint/fprintd on Ubuntu are matched on-chip when the sensor is driven from macOS.** `ID_USER` (`0x61`) returns `0x64` ID_OK with libfprint's own user id (`FP1-20261129-7-…`), so the template lives on the sensor and is reachable over plain BMKT with no TLS pairing, from a second host stack.
> - **Negative control done:** a finger that was never enrolled gets `0x63` ID_FAIL with code 404 (no match). Wrong-finger rejection is the one check my original report listed as not yet run.
> - **Enroll from the other side works too:** `0x51` with libfprint's user id format enrolls a new on-chip template from macOS, which then matches.
> - **Init:** `0x11` FPS_INIT answers `0x13` (OK), or `0x12` with code 103 when the sensor is already initialised, which is harmless.
>
> Firmware detail that may matter if storage listing is ever added for this PID: this firmware rejects these commands with `0xc1` GENERAL_ERROR, code 105 (unknown command):
>
> | Command | Meaning |
> |---|---|
> | `0x71` | BMKT_CMD_GET_TEMPLATE_RECORDS (list stored prints) |
> | `0x74` | storage capacity |
> | `0xB1` | version query |
>
> The current driver doesn't implement `list`, so nothing in libfprint breaks today. A host can't discover which prints are on the chip, though: anything that needs that (cleanup, or importing prints enrolled by another OS) has to keep its own record of the ids, as fprintd already does.
>
> Code and write-up (MIT): https://github.com/Ultimum2000/sudowoodo (macOS half in `macos/`, analysis in `docs/fs7606-findings.md`).
>
> Given two host stacks now enroll and match on this unit without TLS, could the wiki's "Not supportable" entry for `06CB:00E9` be revisited (see the note below)? Happy to run any test that would help, including on other firmware if someone can say how to read the version on this one.

---

## 2. Wiki correction request

The libfprint wiki lists `06CB:00E9` under devices that are "Not supportable", on the assumption that this Synaptics family only works over a TLS-paired channel. Suggested wording:

> **06CB:00E9** (Synaptics FS7606, e.g. HP EliteBook x360 1040 G8): **works with the `synaptics` driver in plaintext BMKT mode on at least one unit/firmware** (enroll, on-chip verify/identify, delete; see #943). Windows uses a TLS-paired channel, but the sensor does not require it. Prints enrolled under Windows are separate and not usable. The firmware does not support template listing (`0x71`).

The wiki can only be edited by project members, so this goes in the #943 comment (as its last paragraph) rather than as a separate issue.

---

## Notes for whoever posts this

- gitlab.freedesktop.org needs a logged-in account; post from the account that filed #943.
- If the maintainers want logs, the debug builds and `macos/sudowoodo-diag.sh` / `tools/sudowoodo-diag-linux.sh` produce them.
