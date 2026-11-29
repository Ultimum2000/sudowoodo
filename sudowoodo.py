#!/usr/bin/env python3
"""
SudoWoodo (Ubuntu) — native GTK4/libadwaita front end for fprintd.

Talks to the fprintd daemon over the system D-Bus
(net.reactivated.Fprint) — the same stack the fprintd-enroll CLI uses —
and provides list / enroll / verify / delete in a proper window.

Part of the FS7606 fingerprint project (EliteBook x360 1040 G8):
the Ubuntu half of a two-platform native UI. The macOS half will expose
the same operations from its own userspace BMKT driver.

Requires: python3-gi, GTK 4, libadwaita 1, fprintd.
Run it from your own desktop session (fprintd authorizes device actions
via PolicyKit for the active local user only).
"""

import getpass
import os
import shutil
import subprocess
import sys

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
from gi.repository import Adw, Gio, GLib, Gtk  # noqa: E402

FPRINT_NAME = "net.reactivated.Fprint"
MANAGER_PATH = "/net/reactivated/Fprint/Manager"
MANAGER_IFACE = "net.reactivated.Fprint.Manager"
DEVICE_IFACE = "net.reactivated.Fprint.Device"

FINGERS = [
    ("left-thumb", "Left thumb"),
    ("left-index-finger", "Left index finger"),
    ("left-middle-finger", "Left middle finger"),
    ("left-ring-finger", "Left ring finger"),
    ("left-little-finger", "Left little finger"),
    ("right-thumb", "Right thumb"),
    ("right-index-finger", "Right index finger"),
    ("right-middle-finger", "Right middle finger"),
    ("right-ring-finger", "Right ring finger"),
    ("right-little-finger", "Right little finger"),
]
FINGER_LABEL = dict(FINGERS)

ENROLL_HINTS = {
    "enroll-retry-scan": "That scan wasn't clear — lift your finger and touch again.",
    "enroll-swipe-too-short": "Swipe was too short — try again.",
    "enroll-too-fast": "Too fast — lift and touch again, a little slower.",
    "enroll-finger-not-centered": "Finger wasn't centered — try again.",
    "enroll-remove-and-retry": "Remove your finger, then touch again.",
}
ENROLL_FATAL = {
    "enroll-failed": "Enrollment failed.",
    "enroll-duplicate": "That finger is already enrolled (possibly for another user).",
    "enroll-data-full": "The reader's storage is full — delete a print first.",
    "enroll-disconnected": "The reader disconnected during enrollment.",
    "enroll-unknown-error": "The reader reported an unknown error.",
}
VERIFY_HINTS = {
    "verify-retry-scan": "Scan wasn't clear — lift and touch again.",
    "verify-swipe-too-short": "Swipe was too short — try again.",
    "verify-finger-not-centered": "Finger wasn't centered — try again.",
    "verify-remove-and-retry": "Remove your finger, then touch again.",
    "verify-too-fast": "Too fast — try again, a little slower.",
}


def friendly_error(err):
    msg = err.message or str(err)
    if "NoEnrolledPrints" in msg:
        return None  # caller treats this as "empty", not an error
    if "PermissionDenied" in msg or "Not Authorized" in msg:
        return ("Not authorized. Fingerprint actions are only allowed "
                "from your own active desktop session.")
    if "AlreadyInUse" in msg:
        return "The reader is in use by another application."
    return msg


# ---------- PAM backends (the platform shim) ----------
#
# Enroll/verify/delete ride on fprintd, which is the same everywhere.
# Turning fingerprint sign-in on/off is distro-specific, so it sits
# behind this small interface. Only the Debian backend is tested on
# real hardware (Ubuntu 26.04); the others are implemented against
# their tools' documented interfaces and are labeled untested in the
# UI until someone runs them on the real distro.


def parse_os_release(text):
    data = {}
    for line in text.splitlines():
        if "=" in line and not line.startswith("#"):
            key, _, value = line.partition("=")
            data[key.strip()] = value.strip().strip('"')
    return data


def read_os_release():
    try:
        with open("/etc/os-release", encoding="utf-8") as fh:
            return parse_os_release(fh.read())
    except OSError:
        return {}


def distro_family(osr):
    ids = {osr.get("ID", "")} | set(osr.get("ID_LIKE", "").split())
    if ids & {"debian", "ubuntu"}:
        return "debian"
    if ids & {"fedora", "rhel", "centos"}:
        return "fedora"
    if ids & {"suse", "opensuse", "sles"}:
        return "suse"
    if ids & {"arch"}:
        return "arch"
    return "unknown"


def common_auth_has_fprintd(path="/etc/pam.d/common-auth"):
    """True/False from the file itself; None if unreadable."""
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                stripped = line.strip()
                if not stripped.startswith("#") and "pam_fprintd.so" in stripped:
                    return True
        return False
    except OSError:
        return None


def parse_authselect_current(text):
    """True/False for the with-fingerprint feature in `authselect
    current` output; None when no profile is selected."""
    if not text or "Profile ID" not in text:
        return None
    return "with-fingerprint" in text


class PamBackend:
    name = "PAM"
    tested = False

    def available(self):
        return (False, "Not available.")

    def is_enabled(self):
        return None

    def apply_argv(self, desired):
        return None


class DebianBackend(PamBackend):
    name = "pam-auth-update"
    tested = True

    def available(self):
        if shutil.which("pam-auth-update"):
            return (True, "")
        return (False, "pam-auth-update is not installed.")

    def is_enabled(self):
        return common_auth_has_fprintd()

    def apply_argv(self, desired):
        return ["/usr/sbin/pam-auth-update",
                "--enable" if desired else "--disable", "fprintd"]


class FedoraBackend(PamBackend):
    name = "authselect"
    # Implemented against authselect's documented interface; untested
    # on a real Fedora system.

    def available(self):
        if not shutil.which("authselect"):
            return (False, "authselect is not installed.")
        if self._current_text() is None:
            return (False, "authselect has no profile selected.")
        return (True, "")

    def _current_text(self):
        try:
            out = subprocess.run(["authselect", "current"],
                                 capture_output=True, text=True, timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            return None
        if out.returncode != 0 or "Profile ID" not in out.stdout:
            return None
        return out.stdout

    def is_enabled(self):
        return parse_authselect_current(self._current_text())

    def apply_argv(self, desired):
        return ["/usr/bin/authselect",
                "enable-feature" if desired else "disable-feature",
                "with-fingerprint"]


class SuseBackend(PamBackend):
    name = "pam-config"
    # pam-config materializes /etc/pam.d/common-auth, so the state
    # scan is the same as Debian's; changes go through pam-config.

    def available(self):
        if shutil.which("pam-config"):
            return (True, "")
        return (False, "pam-config is not installed.")

    def is_enabled(self):
        return common_auth_has_fprintd()

    def apply_argv(self, desired):
        return ["/usr/sbin/pam-config",
                "--add" if desired else "--delete", "--fprintd"]


class ArchBackend(PamBackend):
    name = "direct PAM edits (Arch helper)"
    # Arch has no profile manager; a bundled helper adds/removes one
    # marked line in sudo / system-local-login / polkit-1.

    def _helper(self):
        return os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "sudowoodo-pam-helper.py")

    def available(self):
        if os.path.exists(self._helper()):
            return (True, "")
        return (False, "The Arch PAM helper is missing.")

    def is_enabled(self):
        try:
            out = subprocess.run(["python3", self._helper(), "state"],
                                 capture_output=True, text=True, timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            return None
        state = out.stdout.strip()
        if state == "enabled":
            return True
        if state == "disabled":
            return False
        return None  # partial or no target files: report as unknown

    def apply_argv(self, desired):
        return ["/usr/bin/python3", self._helper(),
                "enable" if desired else "disable"]


class UnsupportedBackend(PamBackend):
    name = "unsupported distro"

    def __init__(self, distro_id):
        self.distro_id = distro_id or "unknown"

    def available(self):
        return (False, f"Sign-in control isn't supported on "
                       f"'{self.distro_id}' yet.")


def detect_backend(osr=None):
    osr = osr if osr is not None else read_os_release()
    family = distro_family(osr)
    if family == "debian":
        return DebianBackend()
    if family == "fedora":
        return FedoraBackend()
    if family == "suse":
        return SuseBackend()
    if family == "arch":
        return ArchBackend()
    return UnsupportedBackend(osr.get("ID", ""))


class FingerprintApp(Adw.Application):
    def __init__(self):
        super().__init__(application_id="io.github.Ultimum2000.SudoWoodo")
        self.username = ""  # empty = "the user running this app" (no polkit setusername)
        self.device = None          # Gio.DBusProxy for the device
        self.device_path = None
        self.enrolled = []
        self.device_name = "Fingerprint reader"
        self.claimed = False
        self.mode = None            # None | "enroll" | "verify"
        self.enroll_target = None
        self.enroll_stages_total = 0
        self.enroll_stages_done = 0
        self._pam_busy = False
        self._pam_guard = False     # True while setting the switch from file state
        self.backend = detect_backend()

    # ---------- D-Bus plumbing ----------

    def connect_device(self):
        bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        manager = Gio.DBusProxy.new_sync(
            bus, Gio.DBusProxyFlags.NONE, None,
            FPRINT_NAME, MANAGER_PATH, MANAGER_IFACE, None)
        devices = manager.call_sync(
            "GetDevices", None, Gio.DBusCallFlags.NONE, 5000, None).unpack()[0]
        if not devices:
            return False
        self.device = Gio.DBusProxy.new_sync(
            bus, Gio.DBusProxyFlags.NONE, None,
            FPRINT_NAME, devices[0], DEVICE_IFACE, None)
        self.device_path = devices[0]
        name = self.device.get_cached_property("name")
        if name is not None:
            self.device_name = name.unpack()
        self.device.connect("g-signal", self.on_device_signal)
        return True

    def call(self, method, params=None):
        return self.device.call_sync(
            method, params, Gio.DBusCallFlags.NONE, 15000, None)

    def claim(self):
        if not self.claimed:
            self.call("Claim", GLib.Variant("(s)", (self.username,)))
            self.claimed = True
            # num-enroll-stages is only defined while claimed; the proxy's
            # cached copy predates the claim, so fetch it explicitly.
            try:
                bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
                value = bus.call_sync(
                    FPRINT_NAME, self.device_path,
                    "org.freedesktop.DBus.Properties", "Get",
                    GLib.Variant("(ss)", (DEVICE_IFACE, "num-enroll-stages")),
                    None, Gio.DBusCallFlags.NONE, 5000, None)
                stages = value.unpack()[0]
                if isinstance(stages, int) and stages > 0:
                    self.enroll_stages_total = stages
            except GLib.Error:
                pass

    def release(self):
        if self.claimed:
            try:
                self.call("Release")
            except GLib.Error:
                pass
            self.claimed = False

    def list_fingers(self):
        try:
            result = self.device.call_sync(
                "ListEnrolledFingers", GLib.Variant("(s)", (self.username,)),
                Gio.DBusCallFlags.NONE, 10000, None)
            return list(result.unpack()[0])
        except GLib.Error as err:
            if friendly_error(err) is None:
                return []
            raise

    # ---------- PAM integration (login / unlock / sudo) ----------

    def refresh_pam_state(self):
        ok, reason = self.backend.available()
        enabled = self.backend.is_enabled() if ok else None
        self._pam_guard = True
        if not ok:
            self.pam_switch.set_active(False)
            self.pam_switch.set_sensitive(False)
            self.pam_row.set_subtitle(reason)
        elif enabled is None:
            self.pam_switch.set_active(False)
            self.pam_switch.set_sensitive(False)
            self.pam_row.set_subtitle(
                "Could not determine the current sign-in state.")
        else:
            self.pam_switch.set_active(enabled)
            self.pam_switch.set_sensitive(not self._pam_busy)
            subtitle = (
                "Your fingerprint can sign you in and approve sudo."
                if enabled else
                "Fingerprints are enrolled, but not used to sign in.")
            if not self.backend.tested:
                subtitle += f" (via {self.backend.name} — untested here.)"
            self.pam_row.set_subtitle(subtitle)
        self._pam_guard = False

    def on_pam_switch_toggled(self, switch, _param):
        if self._pam_guard or self._pam_busy:
            return
        desired = switch.get_active()
        if desired == self.backend.is_enabled():
            return
        argv = self.backend.apply_argv(desired)
        if argv is None:
            self.refresh_pam_state()
            return
        self._pam_busy = True
        self.pam_switch.set_sensitive(False)
        self.pam_row.set_subtitle("Waiting for authorization…")
        try:
            proc = Gio.Subprocess.new(["pkexec"] + argv,
                                      Gio.SubprocessFlags.NONE)
        except GLib.Error as err:
            self._pam_busy = False
            self.show_toast(f"Could not start the change: {err.message}")
            self.refresh_pam_state()
            return
        proc.wait_check_async(None, self.on_pam_toggle_done, desired)

    def on_pam_toggle_done(self, proc, result, desired):
        cancelled = False
        try:
            proc.wait_check_finish(result)
        except GLib.Error:
            cancelled = True  # pkexec dismissed/denied, or the update failed
        self._pam_busy = False
        actual = self.backend.is_enabled()
        if actual == desired:
            self.show_toast(
                "Fingerprint sign-in is on." if desired
                else "Fingerprint sign-in is off.")
        elif cancelled:
            self.show_toast("No change — authorization was cancelled.")
        else:
            self.show_toast("The setting did not change.")
        self.refresh_pam_state()

    # ---------- UI construction ----------

    def do_activate(self):
        win = Adw.ApplicationWindow(application=self)
        win.set_title("SudoWoodo")
        win.set_default_size(520, 560)
        self.win = win

        self.toast = Adw.ToastOverlay()
        win.set_content(self.toast)
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        self.toast.set_child(root)

        header = Adw.HeaderBar()
        root.append(header)

        self.stack = Gtk.Stack()
        self.stack.set_transition_type(Gtk.StackTransitionType.CROSSFADE)
        self.stack.set_vexpand(True)
        root.append(self.stack)

        self.build_main_view()
        self.build_enroll_view()
        self.build_verify_view()
        self.build_status_view()

        win.connect("close-request", self.on_close)
        win.present()

        try:
            found = self.connect_device()
        except GLib.Error as err:
            found = False
            self.device_error = err.message
        if found:
            self.subtitle_label.set_text(self.device_name)
            self.refresh_list()
            self.stack.set_visible_child_name("main")
        else:
            self.status_title.set_text("No fingerprint reader found")
            self.status_body.set_text(
                "fprintd reported no usable device. If the reader is present, "
                "check that the fprintd service is running.")
            self.stack.set_visible_child_name("status")

    # main view ------------------------------------------------------------
    def build_main_view(self):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        box.set_margin_top(18)
        box.set_margin_bottom(18)
        box.set_margin_start(18)
        box.set_margin_end(18)

        title = Gtk.Label(label="Your fingerprints")
        title.add_css_class("title-2")
        title.set_xalign(0)
        box.append(title)

        self.subtitle_label = Gtk.Label(label="")
        self.subtitle_label.add_css_class("dim-label")
        self.subtitle_label.set_xalign(0)
        box.append(self.subtitle_label)

        pam_list = Gtk.ListBox()
        pam_list.add_css_class("boxed-list")
        pam_list.set_selection_mode(Gtk.SelectionMode.NONE)
        self.pam_row = Adw.ActionRow()
        self.pam_row.set_title("Login, unlock & sudo")
        self.pam_switch = Gtk.Switch()
        self.pam_switch.set_valign(Gtk.Align.CENTER)
        self.pam_switch.connect("notify::active", self.on_pam_switch_toggled)
        self.pam_row.add_suffix(self.pam_switch)
        pam_list.append(self.pam_row)
        box.append(pam_list)

        scrolled = Gtk.ScrolledWindow()
        scrolled.set_vexpand(True)
        self.finger_list = Gtk.ListBox()
        self.finger_list.add_css_class("boxed-list")
        self.finger_list.set_selection_mode(Gtk.SelectionMode.NONE)
        scrolled.set_child(self.finger_list)
        box.append(scrolled)

        self.empty_label = Gtk.Label(
            label="No fingerprints enrolled yet.\nEnroll one to get started.")
        self.empty_label.add_css_class("dim-label")
        box.append(self.empty_label)

        enroll_btn = Gtk.Button(label="Enroll a finger…")
        enroll_btn.add_css_class("suggested-action")
        enroll_btn.connect("clicked", self.on_enroll_open)
        box.append(enroll_btn)

        verify_btn = Gtk.Button(label="Test a finger (verify)")
        verify_btn.connect("clicked", self.on_verify_open)
        box.append(verify_btn)

        self.stack.add_named(box, "main")

    def refresh_list(self):
        while True:
            row = self.finger_list.get_row_at_index(0)
            if row is None:
                break
            self.finger_list.remove(row)
        try:
            fingers = self.list_fingers()
        except GLib.Error as err:
            self.show_toast(friendly_error(err) or "Could not list fingerprints.")
            fingers = []
        self.enrolled = fingers
        self.empty_label.set_visible(len(fingers) == 0)
        for finger in fingers:
            row = Adw.ActionRow()
            row.set_title(FINGER_LABEL.get(finger, finger))
            row.set_subtitle(finger)
            verify_btn = Gtk.Button(label="Verify")
            verify_btn.set_valign(Gtk.Align.CENTER)
            verify_btn.connect("clicked", self.on_verify_open, finger)
            row.add_suffix(verify_btn)
            delete_btn = Gtk.Button(label="Delete")
            delete_btn.add_css_class("destructive-action")
            delete_btn.set_valign(Gtk.Align.CENTER)
            delete_btn.connect("clicked", self.on_delete_clicked, finger)
            row.add_suffix(delete_btn)
            self.finger_list.append(row)
        self.refresh_pam_state()

    # enroll view ----------------------------------------------------------
    def build_enroll_view(self):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        for m in ("top", "bottom", "start", "end"):
            getattr(box, f"set_margin_{m}")(18)

        title = Gtk.Label(label="Enroll a finger")
        title.add_css_class("title-2")
        title.set_xalign(0)
        box.append(title)

        picker_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        picker_row.append(Gtk.Label(label="Finger:"))
        self.finger_dropdown = Gtk.DropDown()
        self.finger_model = Gtk.StringList()
        self.finger_dropdown.set_model(self.finger_model)
        picker_row.append(self.finger_dropdown)
        box.append(picker_row)

        self.enroll_status = Gtk.Label(label="Choose a finger, then start.")
        self.enroll_status.set_wrap(True)
        self.enroll_status.set_xalign(0)
        box.append(self.enroll_status)

        self.enroll_progress = Gtk.ProgressBar()
        self.enroll_progress.set_show_text(True)
        box.append(self.enroll_progress)

        btn_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        self.enroll_start_btn = Gtk.Button(label="Start enrollment")
        self.enroll_start_btn.add_css_class("suggested-action")
        self.enroll_start_btn.connect("clicked", self.on_enroll_start)
        btn_row.append(self.enroll_start_btn)
        self.enroll_cancel_btn = Gtk.Button(label="Cancel")
        self.enroll_cancel_btn.connect("clicked", self.on_session_cancel)
        btn_row.append(self.enroll_cancel_btn)
        back_btn = Gtk.Button(label="Back")
        back_btn.connect("clicked", self.on_back)
        btn_row.append(back_btn)
        box.append(btn_row)

        self.stack.add_named(box, "enroll")

    def on_enroll_open(self, _btn):
        self.finger_model.splice(0, self.finger_model.get_n_items(), [])
        self.enroll_choices = []
        for key, label in FINGERS:
            if key not in getattr(self, "enrolled", []):
                self.finger_model.append(label)
                self.enroll_choices.append(key)
        self.enroll_status.set_text(
            "Choose a finger, then start." if self.enroll_choices
            else "All ten fingers are already enrolled.")
        self.enroll_start_btn.set_sensitive(bool(self.enroll_choices))
        self.enroll_progress.set_fraction(0)
        self.enroll_progress.set_text("")
        self.stack.set_visible_child_name("enroll")

    def on_enroll_start(self, _btn):
        idx = self.finger_dropdown.get_selected()
        if idx == Gtk.INVALID_LIST_POSITION or not self.enroll_choices:
            return
        self.enroll_target = self.enroll_choices[idx]
        try:
            self.claim()
            self.enroll_stages_done = 0
            self.mode = "enroll"
            self.call("EnrollStart", GLib.Variant("(s)", (self.enroll_target,)))
        except GLib.Error as err:
            self.mode = None
            self.release()
            self.enroll_status.set_text(friendly_error(err) or "Could not start enrollment.")
            return
        total = self.enroll_stages_total if self.enroll_stages_total > 0 else "several"
        self.enroll_status.set_text(
            f"Touch the reader with your {FINGER_LABEL[self.enroll_target].lower()}. "
            f"It needs about {total} good scans — lift and touch again each time.")
        self.enroll_start_btn.set_sensitive(False)

    # verify view ----------------------------------------------------------
    def build_verify_view(self):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        for m in ("top", "bottom", "start", "end"):
            getattr(box, f"set_margin_{m}")(18)

        title = Gtk.Label(label="Verify a fingerprint")
        title.add_css_class("title-2")
        title.set_xalign(0)
        box.append(title)

        self.verify_status = Gtk.Label(
            label="Touch the reader with an enrolled finger.")
        self.verify_status.set_wrap(True)
        self.verify_status.set_xalign(0)
        box.append(self.verify_status)

        self.verify_result = Gtk.Label(label="")
        self.verify_result.set_wrap(True)
        self.verify_result.set_xalign(0)
        box.append(self.verify_result)

        btn_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        self.verify_again_btn = Gtk.Button(label="Verify again")
        self.verify_again_btn.connect("clicked", self.on_verify_again)
        btn_row.append(self.verify_again_btn)
        back_btn = Gtk.Button(label="Done")
        back_btn.add_css_class("suggested-action")
        back_btn.connect("clicked", self.on_session_cancel)
        btn_row.append(back_btn)
        box.append(btn_row)

        self.stack.add_named(box, "verify")

    def on_verify_open(self, _btn, finger="any"):
        self.verify_finger = finger
        self.verify_result.set_text("")
        self.stack.set_visible_child_name("verify")
        self.start_verify()

    def on_verify_again(self, _btn):
        self.verify_result.set_text("")
        self.start_verify()

    def start_verify(self):
        try:
            self.claim()
            self.mode = "verify"
            self.call("VerifyStart", GLib.Variant("(s)", (self.verify_finger,)))
        except GLib.Error as err:
            self.mode = None
            self.release()
            self.verify_status.set_text(friendly_error(err) or "Could not start verification.")
            return
        if self.verify_finger == "any":
            self.verify_status.set_text("Touch the reader with an enrolled finger.")
        else:
            self.verify_status.set_text(
                f"Touch the reader with your "
                f"{FINGER_LABEL.get(self.verify_finger, self.verify_finger).lower()}.")

    # status view (no device) ----------------------------------------------
    def build_status_view(self):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        for m in ("top", "bottom", "start", "end"):
            getattr(box, f"set_margin_{m}")(24)
        self.status_title = Gtk.Label(label="")
        self.status_title.add_css_class("title-2")
        self.status_title.set_wrap(True)
        box.append(self.status_title)
        self.status_body = Gtk.Label(label="")
        self.status_body.set_wrap(True)
        box.append(self.status_body)
        self.stack.add_named(box, "status")

    # ---------- actions ----------

    def on_delete_clicked(self, _btn, finger):
        dialog = Adw.MessageDialog.new(
            self.win, f"Delete {FINGER_LABEL.get(finger, finger)}?",
            "The fingerprint will be removed from the reader. "
            "This cannot be undone.")
        dialog.add_response("cancel", "Cancel")
        dialog.add_response("delete", "Delete")
        dialog.set_response_appearance("delete", Adw.ResponseAppearance.DESTRUCTIVE)
        dialog.set_default_response("cancel")
        dialog.connect("response", self.on_delete_confirmed, finger)
        dialog.present()

    def on_delete_confirmed(self, _dialog, response, finger):
        if response != "delete":
            return
        try:
            self.claim()
            self.call("DeleteEnrolledFinger", GLib.Variant("(s)", (finger,)))
            self.release()
            self.show_toast(f"Deleted {FINGER_LABEL.get(finger, finger)}.")
        except GLib.Error as err:
            self.release()
            self.show_toast(friendly_error(err) or "Delete failed.")
        self.refresh_list()

    def on_session_cancel(self, _btn):
        self.stop_session()
        self.stack.set_visible_child_name("main")
        self.refresh_list()

    def on_back(self, _btn):
        self.stop_session()
        self.enroll_start_btn.set_sensitive(True)
        self.stack.set_visible_child_name("main")
        self.refresh_list()

    def stop_session(self):
        if self.mode == "enroll":
            try:
                self.call("EnrollStop")
            except GLib.Error:
                pass
        elif self.mode == "verify":
            try:
                self.call("VerifyStop")
            except GLib.Error:
                pass
        self.mode = None
        self.release()

    def on_close(self, _win):
        self.stop_session()
        return False

    def show_toast(self, text):
        self.toast.add_toast(Adw.Toast(title=text))

    # ---------- fprintd signals ----------

    def on_device_signal(self, _proxy, _sender, signal_name, params):
        values = params.unpack()
        if signal_name == "EnrollStatus":
            result, done = values
            self.handle_enroll_status(result, done)
        elif signal_name == "VerifyStatus":
            result, done = values
            self.handle_verify_status(result, done)
        elif signal_name == "VerifyFingerSelected":
            finger = values[0]
            self.verify_status.set_text(
                f"Verifying against: {FINGER_LABEL.get(finger, finger)}")

    def handle_enroll_status(self, result, done):
        if result == "enroll-stage-passed":
            self.enroll_stages_done += 1
            total = self.enroll_stages_total
            if total and total > 0:
                self.enroll_progress.set_fraction(
                    min(self.enroll_stages_done / total, 1.0))
                self.enroll_progress.set_text(
                    f"{self.enroll_stages_done} of {total} scans")
            self.enroll_status.set_text("Good scan — lift your finger, then touch again.")
            return
        if result in ENROLL_HINTS and not done:
            self.enroll_status.set_text(ENROLL_HINTS[result])
            return
        # terminal states
        self.stop_session()
        self.enroll_start_btn.set_sensitive(True)
        if result == "enroll-completed":
            self.enroll_progress.set_fraction(1.0)
            self.enroll_progress.set_text("Done")
            self.enroll_status.set_text(
                f"Enrolled: {FINGER_LABEL.get(self.enroll_target, self.enroll_target)}. "
                "You can go back, or verify it from the main screen.")
            self.show_toast("Fingerprint enrolled.")
        else:
            self.enroll_status.set_text(
                ENROLL_FATAL.get(result, f"Enrollment ended: {result}"))

    def handle_verify_status(self, result, done):
        if result in VERIFY_HINTS and not done:
            self.verify_status.set_text(VERIFY_HINTS[result])
            return
        if not done:
            return
        self.stop_session()
        if result == "verify-match":
            self.verify_result.set_text("✓ Match — that finger is enrolled and verified.")
            self.verify_result.add_css_class("success")
        elif result == "verify-no-match":
            self.verify_result.set_text(
                "✗ No match — that finger is not one of the enrolled prints.")
        elif result == "verify-disconnected":
            self.verify_result.set_text("The reader disconnected.")
        else:
            self.verify_result.set_text(f"Verification ended: {result}")


def pam_info():
    """Headless diagnostic: which backend this distro gets, whether
    its tool is present, and the current sign-in state."""
    osr = read_os_release()
    backend = detect_backend(osr)
    ok, reason = backend.available()
    state = backend.is_enabled() if ok else None
    state_text = {True: "enabled", False: "disabled", None: "unknown"}[state]
    print(f"distro: {osr.get('ID', '?')} (ID_LIKE: {osr.get('ID_LIKE', '')})")
    print(f"backend: {backend.name}")
    print(f"available: {ok}{'' if ok else ' — ' + reason}")
    print(f"backend tested on real hardware: {'yes' if backend.tested else 'no'}")
    print(f"fingerprint sign-in state: {state_text}")


def main():
    if "--pam-info" in sys.argv:
        pam_info()
        return 0
    app = FingerprintApp()
    return app.run(sys.argv)


if __name__ == "__main__":
    sys.exit(main())
