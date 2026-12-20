"""Sign one macOS distribution in an isolated temporary keychain.

The input archive contains only the binary, icon and property list. No code in
the archive is executed. The release workflow pins this tool by SHA-256.
"""
import argparse
import base64
import hashlib
import os
from pathlib import Path
import plistlib
import secrets
import shlex
import signal
import subprocess
import tarfile
import tempfile

BUNDLE = "plus.aimo.jotfinch"
LEAF = "c3aa0f3a354286f00aab33b9509b88f92ceb01f430cfd9fdda9f4c414ddddf1a"
IDENTITY = "0ba150ed1bd31b03660d8387bb0b68bb499d99a7"
REQUIREMENT = f'identifier "{BUNDLE}" and certificate leaf = H"{IDENTITY}"'
EXPECTED = {"Info.plist", "MacOS/Jotfinch", "Resources/Jotfinch.icns"}


def run(tool, *args):
    # Never include arguments in exceptions: the security tool accepts passwords.
    command = ["/usr/bin/" + tool, *map(str, args)]
    proc = subprocess.run(command, capture_output=True, text=True)
    if proc.returncode:
        msg = f"{tool} failed ({proc.returncode})"
        if tool in ("codesign", "lipo", "hdiutil"):
            msg += ": " + proc.stderr.strip()
        raise SystemExit(msg)
    return proc.stdout.strip()


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def stage(archive, root, arch, version, build):
    app = root / "image/Jotfinch.app"
    contents = app / "Contents"
    with tarfile.open(archive, "r:gz") as incoming:
        require(len(incoming.getmembers()) == len(EXPECTED) and set(incoming.getnames()) == EXPECTED,
                "Unexpected application payload")
        for entry in incoming:
            require(entry.isfile() and entry.size < 64 * 1024 * 1024, "Invalid application file")
            path = contents / entry.name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(incoming.extractfile(entry).read())
            path.chmod(0o755 if entry.name == "MacOS/Jotfinch" else 0o644)
    binary = contents / "MacOS/Jotfinch"
    require(run("lipo", "-archs", binary) == arch, "Wrong architecture")
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == BUNDLE and info["CFBundleExecutable"] == "Jotfinch"
            and info["CFBundleVersion"] == build and info["CFBundleShortVersionString"] == version,
            "Invalid bundle identifier or version")
    require(info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == ["jotfinch"], "Missing sign-in scheme")
    return app


def verify(app, tmp):
    run("codesign", "--verify", "--strict", "--all-architectures", "-R", "=" + REQUIREMENT, app)
    prefix = tmp / "cert"
    run("codesign", "-d", "--extract-certificates=" + str(prefix), app)
    certificate = (tmp / "cert0").read_bytes()
    require(hashlib.sha256(certificate).hexdigest() == LEAF, "Wrong distribution certificate")
    check = subprocess.run(["/usr/bin/codesign", "-d", "-r-", app], capture_output=True, text=True)
    rules = (check.stdout + check.stderr).lower()
    require(check.returncode == 0 and "designated =>" in rules and IDENTITY in rules
            and BUNDLE in rules and "cdhash" not in rules, "Unstable signing requirement")


def sign(app, tmp, pfx, password):
    keychain = tmp / "temporary.keychain-db"
    original = shlex.split(run("security", "list-keychains", "-d", "user"))
    unlock = secrets.token_urlsafe(48)
    try:
        run("security", "create-keychain", "-p", unlock, keychain)
        run("security", "set-keychain-settings", "-lut", "1200", keychain)
        run("security", "unlock-keychain", "-p", unlock, keychain)
        run("security", "import", pfx, "-k", keychain, "-P", password, "-T", "/usr/bin/codesign")
        run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", unlock, keychain)
        run("security", "list-keychains", "-d", "user", "-s", *original, keychain)
        identities = run("security", "find-identity", "-p", "codesigning", keychain)
        require(IDENTITY in identities.lower(), "Unexpected signing identity")
        run("codesign", "--force", "--sign", IDENTITY, "--keychain", keychain,
            "--identifier", BUNDLE, "--requirements", "=designated => " + REQUIREMENT,
            "--options", "runtime", "--timestamp=none", app)
    finally:
        try:
            run("security", "list-keychains", "-d", "user", "-s", *original)
        finally:
            if keychain.exists():
                run("security", "delete-keychain", keychain)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("arch", choices=("arm64", "x86_64"))
    parser.add_argument("version")
    parser.add_argument("build")
    parser.add_argument("--credentials", type=Path, help="Local signing directory. Omit in Actions.")
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, lambda *_: exit_interrupted())
    name = "Jotfinch-macOS-" + args.arch
    folder = Path("dist").resolve()
    with tempfile.TemporaryDirectory(prefix="jf-sign-") as work:
        tmp = Path(work)
        pfx = tmp / "identity.p12"
        if args.credentials:
            pfx.write_bytes((args.credentials / "release.p12").read_bytes())
            password = (args.credentials / "signing.pass").read_text().strip()
        else:
            pfx.write_bytes(base64.b64decode(os.environ.pop("JF_SIGNING_P12"), validate=True))
            password = os.environ.pop("JF_SIGNING_PASSWORD")
        require(password, "No certificate password")
        app = stage(folder / (name + ".tar.gz"), tmp, args.arch, args.version, args.build)
        sign(app, tmp, pfx, password)
        pfx.unlink()
        verify(app, tmp)
        (app.parent / "Applications").symlink_to("/Applications")
        image = folder / (name + ".dmg")
        run("hdiutil", "create", "-ov", "-format", "UDZO", "-fs", "HFS+", "-volname", "Jotfinch",
            "-srcfolder", app.parent, image)
        run("hdiutil", "verify", image)
        print(name, "version", args.version, "build", args.build, "verified leaf SHA-256", LEAF)
        print("DMG SHA-256", hashlib.sha256(image.read_bytes()).hexdigest(), "size", image.stat().st_size)


def exit_interrupted():
    raise SystemExit(130)


if __name__ == "__main__":
    main()
