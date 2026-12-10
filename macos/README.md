# SudoWoodo for macOS — fingerprint sudo and admin prompts on the Synaptics FS7606

> Items marked *(planned)* are not built yet. The Linux half is described in the [top-level README](../README.md).

SudoWoodo makes the Synaptics **FS7606** fingerprint sensor (USB `06cb:00e9`, found in the HP EliteBook x360 1040 G8 and relatives) usable on **macOS** (Hackintosh) and **Linux**. Both sides share the same prints: enroll once, use it on both.

It is **not Touch ID**. Apple Pay, App Store purchases, password managers and other apps that use LocalAuthentication can't use it; only real Apple hardware can. SudoWoodo covers `sudo` and the classic admin dialogs. The lock screen and login window stay password-only (see below).

---

## What works

| Where | macOS | Linux (Ubuntu) |
|---|---|---|
| Enroll / list / test / delete prints | SudoWoodo app + `sudowoodo-fp` CLI | SudoWoodo (Linux app) or built-in (GNOME Settings › Fingerprint, `fprintd-enroll`) |
| `sudo` | ✅ PAM module (`sudo_local`) | ✅ built-in (`pam_fprintd`) |
| Admin prompts (installers, Finder, fonts, "app wants to make changes") | ✅ authorization plugin, password fallback | ✅ built-in (polkit) |
| System Settings unlock (Tahoe) | ❌ password only, by design (see below) | ✅ built-in |
| Lock screen | ❌ password only, by design (see below) | ✅ built-in |
| Login window | ❌ password only, by design | ✅ built-in |
| Windows Hello prints | ❌ separate, not usable | ❌ separate, not usable |

## One set of prints for both systems

The FS7606 **stores and matches prints on the chip itself**. The OS only sends "enroll" or "identify" and gets back the ID of the matching print. That's why the same print works everywhere that speaks the sensor's plain protocol:

- **Ubuntu → macOS: works as is.** A print enrolled with Ubuntu's built-in tool is recognised on macOS. In the SudoWoodo app, press **Test Finger** once so it appears in the list, then turn on its **sudo** switch.
- **macOS → Ubuntu:** the print is on the chip, but Ubuntu's `fprintd` keeps its own record file for each finger (`/var/lib/fprint/<user>/…`) and ignores chip prints it has no record for. *(planned)* `sudowoodo-import` on the Linux side writes that record so Mac-enrolled prints work in Ubuntu too.
- **Deleting a print on either system deletes it for both.**
- **Windows** enrolls over an encrypted (TLS) channel into its own space. Windows Hello prints can't be used by macOS or Linux, and vice versa.

Print IDs use libfprint's format on both sides: `FP1-<YYYYMMDD>-<finger 1–10>-<8 hex>-<username>`. For example, `FP1-20261129-7-4A5C8586-alice` is a right index finger enrolled on 2026-11-29.

The sensor can't list its own prints (the firmware rejects that command), so each OS keeps its own list of the IDs it knows. On macOS that's `~/Library/Application Support/SudoWoodo/prints.txt`.

## About libfprint's "Not supportable" label

libfprint's wiki marks `06CB:00E9` as **"Not supportable"**, on the assumption that this sensor family only matches over a TLS-paired channel. On our unit, **plain (non-TLS) BMKT enroll and verify work end to end with stock libfprint**. Reported upstream as [libfprint #943](https://gitlab.freedesktop.org/libfprint/libfprint/-/issues/943). The macOS port adds a second, independent confirmation: the same on-chip print matches from macOS through our own driver, with no TLS pairing.

---

## macOS components

| Piece | What it is | Installed to |
|---|---|---|
| `fp_bmkt.c/.h` | Userspace driver (IOKit/IOUSBLib, **no kext**) speaking plaintext BMKT | built into everything below |
| `sudowoodo-fp` | CLI: `identify`, `list`, `enroll <finger>`, `delete <id>` | `~/sudowoodo-build/` |
| `SudoWoodo.app` | SwiftUI app: list, enroll, test, delete, per-print sudo switch | `~/Applications/` |
| `pam_sudowoodo.so` | PAM module for `sudo` | `/usr/local/lib/pam/` + `/etc/pam.d/sudo_local` |
| `SudoWoodoAuth.bundle` | Authorization plugin for admin prompts and the lock screen | `/Library/Security/SecurityAgentPlugins/` |
| `allowed` | Which print may sign in as which user: `<macos-user> <print id>` (root-owned) | `/usr/local/etc/sudowoodo/allowed` |

Requirements: Intel Mac or Hackintosh with the sensor's USB port mapped, macOS 26 (Tahoe) tested, Xcode command line tools. No kext, and no SIP changes needed for the sensor itself.

### Install (step by step, each part can be undone)

```bash
# 1. sudo by fingerprint
bash build.sh
~/sudowoodo-build/sudowoodo-fp identify          # touch: shows a print you enrolled on Linux, or
~/sudowoodo-build/sudowoodo-fp enroll right-index   # enroll a new one from macOS
sudo bash install.sh test        # allows the print(s) found above, plus a separate test service
~/sudowoodo-build/pamtest        # should say SUCCESS after a touch
sudo bash install.sh sudo        # enable for sudo (password still works after 3 misses / 10 s)
# You can also pass print ids explicitly: sudo bash install.sh sudo FP1-...

# 2. the app
bash app/build-app.sh

# 3. admin prompts
cd authplugin
bash build-auth.sh
sudo bash install-auth.sh test               # test-only rights
~/sudowoodo-build/authtest                   # panel appears; finger -> GRANTED
sudo bash install-auth.sh everyday           # everyday admin prompts

```

### Undo

```bash
sudo bash authplugin/uninstall-auth.sh       # every changed right restored, plugin removed
sudo bash uninstall.sh                       # sudo module off (add --all to remove the allowed file)
```

Every install script backs up what it changes first, to `/usr/local/etc/sudowoodo/backups/` (set `SUDOWOODO_BACKUP_DIR` to put them elsewhere). Apple's original authorization rules are saved in `/usr/local/etc/sudowoodo/rights-orig/`.

### How admin prompts work

macOS doesn't allow changes to its shared authorization *rules* (`authenticate-admin-nonshared` and friends), so SudoWoodo wraps individual *rights* instead. Each wrapped right becomes "fingerprint, **or** Apple's original rule" (`k-of-n = 1`):

- `system.preferences*`, `system.privilege.admin`, `system.install.software`, `com.apple.desktopservices`, font install and removal, `ServiceManagement.blesshelper`, `com.apple.auth.admin`, and a few system-extension, TCC and migration rights.
- A small SudoWoodo panel appears: touch the sensor, or press **Use Password** to get Apple's normal dialog, or **Cancel**.
- The plugin only accepts prints listed in `/usr/local/etc/sudowoodo/allowed`, and only for users in the `admin` group.

**System Settings on Tahoe** collects the password in its own in-app sheet (LocalAuthentication) *before* it asks the system. That sheet only offers a finger option for real Touch ID hardware. When SudoWoodo sees that sheet was used, it steps aside so the password you typed is used.

### Lock screen and login window: password only

Apple's normal lock screen and login window accept no third-party plugins. We tested two workarounds:
- **Classic lock screen** (`system.login.screensaver` wrapped, `screenUnlockMode = 2`): a finger unlocks, but macOS shows the older black lock screen. Apple says this is expected and can't be changed.
- **Typing the password** through a virtual keyboard (Karabiner DriverKit) after a finger match: keeps the normal look, but needs the password stored on the Mac and a third-party driver.

We chose to keep both screens password-only. The classic lock screen option is still in `authplugin/lock-screen.sh` (**experimental**, read the header first). The virtual-keyboard helper is not included.

---

## Debug build and diagnostics

Every part builds in two variants from the same source:

```bash
bash build.sh                      # release: quiet
DEBUG=1 bash build.sh              # debug: every USB frame, interrupt and error goes to the unified log
DEBUG=1 bash authplugin/build-auth.sh
DEBUG=1 bash app/build-app.sh
```

Re-run the matching install step after switching variants. The debug variant logs under subsystem `org.sudowoodo` (category `bmkt`); the plugin always logs under `org.sudowoodo.auth`, and the PAM module to the system log (`pam_sudowoodo`).

To report a problem, reproduce it (ideally on the debug build), then run:

```bash
bash sudowoodo-diag.sh             # last 24 h of logs; HOURS=2 for less
bash sudowoodo-diag.sh --identify  # also records one live identify (touch when asked)
```

It writes `sudowoodo-diag-<date>.tar.gz` to your Desktop and changes nothing. It contains the sensor's IORegistry entry, installed files with code signatures and build variant, the `allowed` file and app print list, the PAM config, every `org.sudowoodo.*` and wrapped authorization right, and the SudoWoodo, PAM and authd log lines. It includes your user name and print ids, but no fingerprint data (prints never leave the sensor) and no passwords. Look it over, then attach it to the issue.

The Linux half has its own: `tools/sudowoodo-diag-linux.sh`.

## Protocol notes (for developers)

| Item | Detail |
|---|---|
| Endpoints | bulk OUT `0x01`, bulk IN `0x81`, interrupt IN `0x83` |
| Command frame | `a7 fe <seq> <id> <len> <payload>` (no CRC). Polling uses `a8` |
| Reply frame | `00 00 fe <seq> <id> <len> <payload>`. `seq 0` = unsolicited event |
| Pending message | Interrupt `byte0 & 0x04` = a message is waiting. On macOS, read the interrupt pipe asynchronously (`ReadPipeAsync` + run loop); synchronous reads never return |
| Init | `0x11` INIT → `0x13` OK, or `0x12` (code 103 = already initialised, harmless) |
| Identify | `0x61` → `0x62` ready, then `0x64` OK (score, finger, print id) or `0x63` fail (213 bad scan, 404 no match) |
| Enroll | `0x51` `[0, 1, id]` → `0x54` / `0x55` progress / `0x59` OK |
| Delete | `0x81` `[slot, id]` → `0x83` |
| Unsupported on this firmware (`0xc1`, code 105) | `0x71` list prints, `0x74` storage capacity, `0xB1` version |

Reimplemented from libfprint's `synaptics` driver source; no libfprint code is linked on macOS.

## Credits and licence

- Protocol knowledge: libfprint's `synaptics` (BMKT) driver. The macOS driver is an independent reimplementation; no libfprint code is copied or linked.
- Linux half: libfprint and fprintd.
- MIT, see [LICENSE](../LICENSE).
