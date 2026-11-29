# SudoWoodo

A native fingerprint manager for Linux, built on [fprintd](https://fprint.freedesktop.org/):
enroll, verify, and delete fingerprints in a proper window — plus the thing
no built-in panel offers, a switch that shows and controls whether
fingerprint sign-in is actually enabled system-wide (login, unlock, sudo,
PolicyKit prompts).

*Named for what it grants — sudo — and for a certain tree that turned out
not to be a tree at all. Fitting, for a project that began with a
"locked, encrypted-only" fingerprint sensor that turned out to speak
plaintext all along.*

SudoWoodo is the Linux half of a two-platform project. The macOS half — a
userspace driver for the Synaptics FS7606 speaking plaintext BMKT over
IOKit, a native SwiftUI app mirroring this one, and PAM integration — is
in development. The sensor research behind it is in
[docs/fs7606-findings.md](docs/fs7606-findings.md).

> GNOME Settings already has a fingerprint panel (Settings → Users →
> Fingerprint Login), and this app doesn't pretend otherwise. It exists
> because it is standalone rather than buried in user settings, treats
> verification as a first-class test flow, manages the PAM sign-in state,
> and serves as the reference implementation for the cross-platform
> project's shared operation contract (list / enroll / verify / delete).

## Features

- Lists enrolled fingerprints (fprintd over the system D-Bus,
  `net.reactivated.Fprint`)
- Enrolls a finger with live guidance: stage progress bar, plus the
  reader's own feedback translated into plain hints (good scan / retry /
  not centered / too fast…)
- Verifies a finger — a selected one, or "any" enrolled finger (which is
  also how you run a negative control: present a finger that was never
  enrolled and expect "No match")
- Deletes an enrolled finger, with confirmation
- **Login, unlock & sudo switch**: reads the real PAM state and toggles
  fingerprint sign-in through the distro's own tooling. The app runs
  unprivileged; only the toggle elevates, via the standard PolicyKit
  prompt, and the switch re-reads the configuration after every change
  so what it shows is always the system's actual state

## Distro support

Enroll / verify / delete ride on fprintd's D-Bus API and work on any
distro that ships fprintd. The sign-in switch goes through a per-family
PAM backend, detected from `/etc/os-release`:

| Family | Backend | Status |
|---|---|---|
| Debian, Ubuntu, Mint, Pop!_OS… | `pam-auth-update` profile | **Tested** (Ubuntu 26.04) |
| Fedora, RHEL, Rocky… | `authselect` (`with-fingerprint` feature) | Implemented, **untested** |
| openSUSE / SLES | `pam-config` | Implemented, **untested** |
| Arch | bundled helper edits `sudo`, `system-local-login`, `polkit-1` (one marked line each, removable) | Implemented, **untested** |
| anything else | the switch explains itself and disables | — |

The untested backends are labeled as such in the app's UI. Their parsers
and command shapes are covered by fixture tests
(`tests/test_pam_backends.py`); what fixtures cannot prove is the real
tools' behavior on their home distros. Diagnose any machine with:

```
sudowoodo --pam-info
```

## Install

Requirements: Python 3 with PyGObject, GTK 4, libadwaita 1, fprintd and
its PAM module (on Debian/Ubuntu: `python3-gi gir1.2-gtk-4.0
gir1.2-adw-1 fprintd libpam-fprintd`).

From source:

```
git clone https://github.com/Ultimum2000/sudowoodo.git
cd sudowoodo
install -Dm755 sudowoodo.py          ~/.local/bin/sudowoodo
install -Dm755 sudowoodo-pam-helper.py ~/.local/bin/sudowoodo-pam-helper.py
install -Dm644 sudowoodo.desktop     ~/.local/share/applications/sudowoodo.desktop
```

(`sudowoodo-pam-helper.py` must sit next to the app; it's only used on
Arch. `~/.local/bin` must be on your desktop session's PATH for the
launcher.)

Then launch **SudoWoodo** from your app grid, or run `sudowoodo`. It
must run inside your own desktop session: fprintd authorizes device
actions through PolicyKit for the active local user, so the same
actions are refused over SSH by design.

## The FS7606 findings

This project started with a Synaptics FS7606 (USB `06cb:00e9`) — a
match-on-chip sensor with a reputation for being unsupportable outside
Windows, because the Windows driver speaks to it over an encrypted
(TLS-shaped) channel. USB capture analysis plus a live Linux test
established that the encryption is a **Windows host-stack policy, not a
sensor requirement**: the sensor accepts libfprint's plaintext BMKT
protocol, and enroll + on-chip verify work with stock libfprint/fprintd.
Full analysis: [docs/fs7606-findings.md](docs/fs7606-findings.md).
The report prepared for the libfprint project is in
[docs/upstream-libfprint-report.md](docs/upstream-libfprint-report.md).

## Development

```
python3 tests/test_pam_backends.py   # fixture tests for the PAM shim
```

## License

MIT — see [LICENSE](LICENSE).
