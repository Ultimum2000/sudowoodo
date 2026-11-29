#!/usr/bin/env python3
"""
Fixture tests for SudoWoodo's PAM backend shim.

The parsers and the Arch helper are pure logic, so they can be tested
without the distros they target: gi is stubbed out, the app module is
loaded from file, and every backend decision is driven by fixture
inputs. What this does NOT prove: that authselect / pam-config behave
as documented on a real Fedora / openSUSE system — those backends stay
labeled untested in the UI until someone runs them there.

Run: python3 tests/test_pam_backends.py
"""

import importlib.util
import os
import sys
import tempfile
import types
from unittest.mock import MagicMock

# --- stub gi before importing the app module ---
gi = types.ModuleType("gi")
gi.require_version = lambda *a, **k: None
repo = MagicMock()
gi.repository = repo
sys.modules["gi"] = gi
sys.modules["gi.repository"] = repo

HERE = os.path.dirname(os.path.abspath(__file__))
APP_PATH = os.path.join(HERE, "..", "sudowoodo.py")
HELPER_PATH = os.path.join(HERE, "..", "sudowoodo-pam-helper.py")


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


app = load_module("fingerprint_manager", APP_PATH)
helper = load_module("pam_arch_helper", HELPER_PATH)

FAILURES = []


def check(label, actual, expected):
    if actual == expected:
        print(f"  ok  {label}")
    else:
        FAILURES.append(label)
        print(f"FAIL  {label}: got {actual!r}, expected {expected!r}")


print("== os-release parsing + family mapping ==")
cases = [
    ('NAME="Ubuntu"\nID=ubuntu\nID_LIKE=debian\n', "debian"),
    ('ID=debian\n', "debian"),
    ('ID=linuxmint\nID_LIKE="ubuntu debian"\n', "debian"),
    ('ID=fedora\nID_LIKE="rhel fedora"\n', "fedora"),
    ('ID=rocky\nID_LIKE="rhel centos fedora"\n', "fedora"),
    ('ID=opensuse-tumbleweed\nID_LIKE="opensuse suse"\n', "suse"),
    ('ID=arch\n', "arch"),
    ('ID=void\n', "unknown"),
    ('ID=nixos\n', "unknown"),
]
for text, family in cases:
    osr = app.parse_os_release(text)
    check(f"family for {osr.get('ID')}", app.distro_family(osr), family)
    backend = app.detect_backend(osr)
    expected_cls = {
        "debian": "DebianBackend", "fedora": "FedoraBackend",
        "suse": "SuseBackend", "arch": "ArchBackend",
        "unknown": "UnsupportedBackend",
    }[family]
    check(f"backend for {osr.get('ID')}", type(backend).__name__, expected_cls)

print("== common-auth scan ==")
with tempfile.TemporaryDirectory() as td:
    p = os.path.join(td, "common-auth")
    with open(p, "w") as fh:
        fh.write("auth [success=2 default=ignore] pam_unix.so\n")
    check("no fprintd line", app.common_auth_has_fprintd(p), False)
    with open(p, "w") as fh:
        fh.write("#auth pam_fprintd.so (commented out)\n")
    check("commented line does not count", app.common_auth_has_fprintd(p), False)
    with open(p, "w") as fh:
        fh.write("auth [success=3 default=ignore] pam_fprintd.so max-tries=1\n")
    check("active line counts", app.common_auth_has_fprintd(p), True)
    check("missing file", app.common_auth_has_fprintd(p + ".nope"), None)

print("== authselect output parsing ==")
check("feature on", app.parse_authselect_current(
    "Profile ID: sssd\nEnabled features:\n- with-fingerprint\n"), True)
check("feature off", app.parse_authselect_current(
    "Profile ID: sssd\nEnabled features:\n- with-silent-lastlog\n"), False)
check("no profile", app.parse_authselect_current(
    "No existing configuration detected.\n"), None)
check("empty output", app.parse_authselect_current(""), None)
check("none output", app.parse_authselect_current(None), None)

print("== apply command shapes ==")
check("debian enable", app.DebianBackend().apply_argv(True),
      ["/usr/sbin/pam-auth-update", "--enable", "fprintd"])
check("debian disable", app.DebianBackend().apply_argv(False),
      ["/usr/sbin/pam-auth-update", "--disable", "fprintd"])
check("fedora enable", app.FedoraBackend().apply_argv(True),
      ["/usr/bin/authselect", "enable-feature", "with-fingerprint"])
check("fedora disable", app.FedoraBackend().apply_argv(False),
      ["/usr/bin/authselect", "disable-feature", "with-fingerprint"])
check("suse enable", app.SuseBackend().apply_argv(True),
      ["/usr/sbin/pam-config", "--add", "--fprintd"])
check("suse disable", app.SuseBackend().apply_argv(False),
      ["/usr/sbin/pam-config", "--delete", "--fprintd"])

print("== arch helper round-trip ==")
with tempfile.TemporaryDirectory() as td:
    sudo = os.path.join(td, "sudo")
    login = os.path.join(td, "system-local-login")
    with open(sudo, "w") as fh:
        fh.write("#%PAM-1.0\nauth include system-auth\n"
                 "account include system-auth\n")
    with open(login, "w") as fh:
        fh.write("#%PAM-1.0\nauth required pam_unix.so\n")
    helper.TARGETS = [sudo, login, os.path.join(td, "polkit-1")]
    check("initial state", helper.state(), "disabled")
    for path in helper.existing_targets():
        helper.enable_file(path)
    check("state after enable", helper.state(), "enabled")
    lines = helper.read_lines(sudo)
    check("managed line inserted before first auth line",
          lines.index(helper.LINE) < lines.index("auth include system-auth"),
          True)
    check("marker directly above managed line",
          lines[lines.index(helper.LINE) - 1], helper.MARKER)
    for path in helper.existing_targets():
        helper.enable_file(path)  # idempotent
    check("enable is idempotent",
          helper.read_lines(sudo).count(helper.LINE), 1)
    for path in helper.existing_targets():
        helper.disable_file(path)
    check("state after disable", helper.state(), "disabled")
    check("original content restored",
          helper.read_lines(sudo),
          ["#%PAM-1.0", "auth include system-auth",
           "account include system-auth"])
    helper.TARGETS = [os.path.join(td, "nonexistent")]
    check("no target files", helper.state(), "none")

print()
if FAILURES:
    print(f"{len(FAILURES)} FAILURES")
    sys.exit(1)
print("ALL FIXTURE TESTS PASSED")
