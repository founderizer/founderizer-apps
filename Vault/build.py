#!/usr/bin/env python3
"""Build the standalone Mac vault. Download the pinned age release; never read a vault credential.

    build.py              the signed vault: its Developer ID profile inside, each program signed (release.sh)
    build.py --unsigned   the same bundle with no profile and no signature (release.sh --unsigned, which the build
                          Mac's user builder runs: the release server puts the profile in and signs, macbuild/README.md)
"""
import hashlib
import io
import os
from pathlib import Path
import platform
import plistlib
from datetime import datetime, timezone
import shutil
import subprocess
import sys
import tarfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "build/vault-dependencies"
AGE_SHA = {"arm64": "e2020b073c44f692685a24d6abc378817eb81ffaaf49fd0531ef8565f767f2f5",
           "amd64": "1d1e4bc66e1427edad7739ae7616157de0e79db8b6d2a1497d7d9925fb06a539"}
# The Developer ID Application identity that signs the vault, as `security find-identity -v -p codesigning` prints
# it. release.sh passes its own.
SIGNER = os.environ.get("FLEET_SIGN_IDENTITY", "")
FILTERED = hasattr(tarfile, "data_filter")             # Python 3.12, and 3.9.17 or later


def fetch(url, digest):
    with urllib.request.urlopen(url, timeout=60) as response:
        payload = response.read()
    if hashlib.sha256(payload).hexdigest() != digest:
        raise SystemExit("The age archive checksum does not match.")
    return payload


def run(*args, cwd=ROOT):
    subprocess.run(args, cwd=cwd, check=True)


def carries_no_library(app):
    """The vault is one program and the two age programs: no library of its own. A file that an earlier build left in
    the bundle would ride along into a release, so the bundle is made new each time and this checks it again."""
    found = [str(path.relative_to(app)) for path in app.rglob("*") if path.suffix == ".dylib" or path.name == "Frameworks"]
    if found:
        raise SystemExit("The vault bundle holds a library, which no build may carry: " + ", ".join(found))


def extract(archive, folder):
    """The age archive into the folder, with tarfile's data filter; on a Python that has none (Apple's 3.9, which the
    build Mac's builder runs: macbuild/README.md), the archive's files and folders only, each inside the folder, with
    no mode that sets an id and none that others write (shutil.copy2 would carry it into the bundle)."""
    if FILTERED:
        archive.extractall(folder, filter="data")
        return
    members = archive.getmembers()
    for member in members:
        parts = member.name.split("/")
        if member.name.startswith("/") or ".." in parts or not (member.isfile() or member.isdir()) \
                or member.mode & 0o7000:
            raise SystemExit("The age archive holds " + member.name + ", which no build takes.")
        member.mode &= 0o755
    archive.extractall(folder, members=members)


def checked_profile():
    """The Developer ID profile that FLEET_VAULT_PROFILE names, once it authorizes this helper's private Keychain group
    for distribution, and the identity that signs: the signed build's alone."""
    if not SIGNER:
        raise SystemExit("Set FLEET_SIGN_IDENTITY to the Developer ID Application identity that signs the vault.")
    profile_path = os.environ.get("FLEET_VAULT_PROFILE")
    if not profile_path:
        raise SystemExit("Set FLEET_VAULT_PROFILE to the Apple Developer ID profile for local.agent-fleet.vault.")
    profile = Path(profile_path).resolve()
    decoded = subprocess.run(["security", "cms", "-D", "-i", str(profile)], capture_output=True, check=True)
    metadata = plistlib.loads(decoded.stdout)
    allowed = metadata.get("Entitlements", {})
    identifier = "6EBZ756H9Q.local.agent-fleet.vault"
    groups = allowed.get("keychain-access-groups", [])
    if not ("OSX" in metadata.get("Platform", []) and metadata.get("ExpirationDate", datetime.min).replace(tzinfo=timezone.utc) > datetime.now(timezone.utc)
            and allowed.get("com.apple.application-identifier") == identifier
            and allowed.get("com.apple.developer.team-identifier") == "6EBZ756H9Q"
            and not allowed.get("get-task-allow", False)
            and (identifier in groups or "6EBZ756H9Q.*" in groups)):
        raise SystemExit("The profile does not authorize this helper's private Keychain group for distribution.")
    return profile


def main(arguments=()):
    """The vault's bundle in build/; with --unsigned the same bundle with no profile and no signature."""
    if list(arguments) not in ([], ["--unsigned"]):
        raise SystemExit("Usage: build.py [--unsigned]")
    signed = not arguments
    if platform.system() != "Darwin":
        raise SystemExit("Build on macOS with Swift, and with a Developer ID signing identity unless --unsigned.")
    profile = checked_profile() if signed else None
    CACHE.mkdir(parents=True, exist_ok=True)
    architecture = "arm64" if platform.machine() == "arm64" else "amd64"
    # Extract the pinned release again, so edits in the build cache cannot enter a signed release.
    with tarfile.open(fileobj=io.BytesIO(fetch(
            f"https://github.com/FiloSottile/age/releases/download/v1.3.2/age-v1.3.2-darwin-{architecture}.tar.gz",
            AGE_SHA[architecture]))) as archive:
        extract(archive, CACHE)
    run("swift", "build", "-c", "release", "--product", "FleetVault")
    app = ROOT / "build/Fleet Vault.app"
    # A new bundle each time: nothing of an earlier build stays in it.
    if app.is_symlink():
        raise SystemExit(str(app) + " is a symbolic link.")
    if app.exists():
        shutil.rmtree(app)
    for directory in ["MacOS", "Helpers", "Resources"]:
        (app / "Contents" / directory).mkdir(parents=True, exist_ok=True)
    shutil.copy2(ROOT / ".build/release/FleetVault", app / "Contents/MacOS/FleetVault")
    shutil.copy2(ROOT / "Vault/Info.plist", app / "Contents/Info.plist")
    if signed:
        shutil.copy2(profile, app / "Contents/embedded.provisionprofile")
    shutil.copy2(CACHE / "age/LICENSE", app / "Contents/Resources/age-LICENSE")
    # The Mac's root updater replaces itself with the one that a vault it has checked carries (Vault/update.zsh).
    shutil.copy2(ROOT / "Vault/update.zsh", app / "Contents/Resources/update.zsh")
    # Its installer rides along beside it, sealed by the same signature: a Mac's join line (the fleet's join.sh) checks
    # this vault and runs the install.py that it carries as root, with the update.zsh that install_updater needs.
    shutil.copy2(ROOT / "Vault/install.py", app / "Contents/Resources/install.py")
    # The starter that the updater puts in place on an agents' Mac (Vault/starter.zsh), sealed by the same signature.
    shutil.copy2(ROOT / "Vault/starter.zsh", app / "Contents/Resources/starter.zsh")
    for name in ["age", "age-keygen"]:
        target = app / "Contents/Helpers" / name
        shutil.copy2(CACHE / "age" / name, target)
        if signed:
            run("codesign", "--force", "--options", "runtime", "--timestamp", "--sign", SIGNER, str(target))
    carries_no_library(app)
    if signed:
        # Library validation remains enabled. All executable code has the same Developer ID.
        run("codesign", "--force", "--options", "runtime", "--timestamp", "--sign", SIGNER,
            "--entitlements", str(ROOT / "Vault/Entitlements.plist"), str(app))
        run("codesign", "--verify", "--deep", "--strict", str(app))
    print(app)


if __name__ == "__main__":
    main(sys.argv[1:])
