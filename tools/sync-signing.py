#!/usr/bin/env python3
"""Signs Sync into a release, and checks an app that has it (docs/development.md, "Sync").

macOS doesn't start an app that was signed for iCloud unless a provisioning profile inside it allows exactly that, for that
certificate. Nothing else notices: codesign, notarization and Gatekeeper all pass such an app.

  tools/sync-signing.py entitlements <Developer ID profile> <out.plist>   what a release with Sync is signed for
  tools/sync-signing.py check <app>                                       fails when the profile in <app> doesn't fit
"""
import datetime
import pathlib
import plistlib
import subprocess
import sys
import tempfile

CONTAINER = "iCloud.com.sanskarthapa.Aere-Browser"
RELEASE_ID = "com.sanskarthapa.Aere-Browser"
SOURCE = pathlib.Path(__file__).resolve().parent.parent / "Aere Browser" / "Aere_Browser+Sync.entitlements"
APP_ID = "com.apple.application-identifier"
TEAM = "com.apple.developer.team-identifier"
ENVIRONMENT = "com.apple.developer.icloud-container-environment"
PUSH = "com.apple.developer.aps-environment"


def fail(message):
    sys.exit(f"error: {message}")


def read_profile(path):
    result = subprocess.run(["security", "cms", "-D", "-i", str(path)], capture_output=True)
    if result.returncode != 0 or not result.stdout:
        fail(f"{path} isn't a provisioning profile")
    return plistlib.loads(result.stdout)


def allows(allowed, wanted):
    """Whether a profile's value covers what an app is signed for."""
    if isinstance(wanted, list):
        return all(allows(allowed, item) for item in wanted)
    if isinstance(allowed, list):
        return any(allows(item, wanted) for item in allowed)
    if isinstance(allowed, str) and isinstance(wanted, str) and allowed.endswith("*"):
        return wanted.startswith(allowed[:-1])
    return allowed == wanted


def problems(signed, profile, certificate, now):
    """What would keep macOS from starting an app signed for `signed` with `certificate`."""
    found = []
    granted = profile.get("Entitlements", {})
    if CONTAINER not in signed.get("com.apple.developer.icloud-container-identifiers", []):
        found.append(f"the app isn't signed for {CONTAINER}")
    for key in (APP_ID, TEAM, ENVIRONMENT, PUSH):
        if key not in signed:
            found.append(f"the app is signed without {key}")
    for key, value in signed.items():
        if (key == APP_ID or key.startswith("com.apple.developer.")) and not allows(granted.get(key), value):
            found.append(f"the profile doesn't allow {key} = {value}")
    if certificate not in profile.get("DeveloperCertificates", []):
        found.append("the profile is for another signing certificate")
    if profile["ExpirationDate"] <= now:
        found.append(f"the profile ended on {profile['ExpirationDate']:%Y-%m-%d}")
    return found


def entitlements(profile_path, out):
    profile = read_profile(profile_path)
    if not profile.get("ProvisionsAllDevices"):
        fail(f"{profile_path} is for registered Macs only; a release needs a Developer ID profile")
    team = profile["TeamIdentifier"][0]
    text = SOURCE.read_text().replace("$(AERE_ICLOUD_ENVIRONMENT)", "Production").replace("$(AERE_PUSH_ENVIRONMENT)", "production")
    if "$(" in text:
        fail(f"{SOURCE.name} has a build setting this script doesn't know")
    signed = plistlib.loads(text.encode())
    signed[APP_ID] = f"{team}.{RELEASE_ID}"
    signed[TEAM] = team
    with open(out, "wb") as file:
        plistlib.dump(signed, file)


def check(app):
    app = pathlib.Path(app)
    embedded = app / "Contents" / "embedded.provisionprofile"
    if not embedded.is_file():
        fail(f"there is no provisioning profile in {app}")
    profile = read_profile(embedded)
    signed = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(app)], capture_output=True).stdout.rstrip(b"\0")
    if not signed:
        fail(f"{app} has no entitlements")
    with tempfile.TemporaryDirectory() as folder:
        subprocess.run(["codesign", "-d", f"--extract-certificates={folder}/certificate", str(app)], capture_output=True, check=True)
        certificate = pathlib.Path(folder, "certificate0").read_bytes()
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    found = problems(plistlib.loads(signed), profile, certificate, now)
    if found:
        fail("macOS wouldn't start this app:\n  " + "\n  ".join(found))
    print(f"==> Sync: the profile \"{profile.get('Name')}\" fits, until {profile['ExpirationDate']:%Y-%m-%d}.")
    if profile.get("ProvisionsAllDevices"):
        print("    It runs on every Mac.")
    else:
        print("    It runs on the Macs with these provisioning UDIDs:")
        devices = profile.get("ProvisionedDevices", [])
        print("\n".join(f"      {device}" for device in devices))
        hardware = subprocess.run(["system_profiler", "SPHardwareDataType"], capture_output=True, text=True).stdout
        mine = [line.split(":", 1)[1].strip() for line in hardware.splitlines() if "Provisioning UDID:" in line]
        if mine and mine[0] not in devices:
            print("warning: this Mac isn't one of them, so the app won't start here", file=sys.stderr)


if __name__ == "__main__":
    arguments = sys.argv[1:]
    if len(arguments) == 3 and arguments[0] == "entitlements":
        entitlements(*arguments[1:])
    elif len(arguments) == 2 and arguments[0] == "check":
        check(arguments[1])
    else:
        sys.exit(__doc__)
