# Report prepared for the libfprint project (gitlab.freedesktop.org)

Title: **06cb:00e9 (Synaptics FS7606) confirmed working in plaintext
BMKT mode — Windows TLS channel is a host-stack policy (data point)**

---

## Summary

Reporting a confirmed data point for the Synaptics FS7606
(USB `06cb:00e9`), a match-on-chip sensor with a mixed/unsupported
reputation in community documentation: on the unit tested, the sensor
accepts libfprint's plaintext BMKT protocol, and enroll + verify with
on-chip matching work out of the box with the existing `synaptics`
driver. No code change is requested; this is filed so the data point
is on record wherever the project's support status for this PID is
tracked, and because the reason for the device's reputation — an
encrypted channel under Windows — turns out to be a property of the
Windows host stack, not of the sensor.

## Test setup

- Machine: HP EliteBook x360 1040 G8 (BIOS T93 01.25.00)
- Sensor: Synaptics FS7606, USB 06cb:00e9, match-on-chip
- OS: Ubuntu 26.04 (kernel 7.0.0-44-generic)
- libfprint 1.95.1 (Ubuntu build `1:1.95.1+tod1-0ubuntu2`),
  fprintd 1.94.5, libpam-fprintd 1.94.5 — all stock distro packages,
  no patches

## What was tested (Linux)

- `fprintd-enroll`: completed, with live sensor-driven stage reports
  (stage-passed ×5, a run of retry-scan results while the chip judged
  scan quality, further stages, enroll-completed). Template created
  on the chip.
- `fprintd-list`: the print persisted and listed.
- `fprintd-verify`: **verify-match** (capture, extraction, and
  matching all on-chip).

Enroll stages and the match verdict are generated from sensor
responses and cannot be produced from host-side state.

One caveat for anyone reproducing this: `fprintd-list` alone is not
evidence for this driver — the synaptics driver implements no
enrolled-fingers query, so fprintd answers from its own host-side
print store. Enroll + verify is the decisive test. (A wrong-finger
verify as a negative control is recommended; it is the one check not
yet run on this unit.)

## Why the device has its reputation (Windows capture analysis)

USBPcap captures of the Windows driver (template removal, a full
enrollment, a successful verify, a rejected verify; plus a
biometric-service restart) show that the Windows stack's bulk traffic
is **100% TLS-shaped records** (`0x17 0x03 0x03` + big-endian length,
~21 bytes of per-record overhead, consistent with an AEAD channel),
with **no handshake records in any captured window** — the secure
session survives a service restart and is established outside them.
The interrupt endpoint (0x83) remains plaintext 7-byte event frames.

So under Windows the sensor is only ever spoken to over a paired,
encrypted channel, which is what "not supportable" conclusions have
been drawn from. The Linux test above shows the sensor itself does
not require that channel: pairing/encryption on this firmware is a
Windows host-stack policy. Windows' enrollment is likewise invisible
to the plaintext session (separate security context).

Full analysis, including the BMKT framing comparison against the
driver source:
https://github.com/Ultimum2000/sudowoodo/blob/main/docs/fs7606-findings.md
(repo name may change; the document is `docs/fs7606-findings.md` in
the SudoWoodo project).

## Requested action

None in code. If the project tracks this PID as problematic or
unsupported anywhere, this unit/firmware is a working counterexample
worth recording. Happy to provide the capture methodology, traffic
statistics, or further tests on this hardware on request.
