#!/usr/bin/env python3
"""Validate the device profile, sign the last build and verify the result locally."""

import argparse
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import sys
import tempfile
import time
from zipfile import BadZipFile, ZipFile

ROOT = Path(__file__).resolve().parents[1]
CONFIG = Path.home() / ".config/jotfinch/harmony/debug/config.json"
UNSIGNED = ROOT / "entry/build/default/outputs/default/entry-default-unsigned.hap"
IDE = Path(os.environ.get("DEVECO_HOME", "/Applications/DevEco-Studio.app/Contents"))
SDK = Path(os.environ.get("DEVECO_SDK_HOME", IDE / "sdk"))
TOOLS = SDK / "default/openharmony/toolchains"
JAVA = Path(os.environ.get("JAVA_HOME", IDE / "jbr/Contents/Home")) / "bin/java"
BUNDLE = "plus.aimo.jotfinchos"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def private(path):
    info = path.stat()
    require(path.is_file() and info.st_uid == os.getuid() and not (info.st_mode & 0o077),
            f"Expected a private file owned by the current user (chmod 600): {path}")
    return path


def java_arg(value):
    value = str(value)
    require(not any(c in value for c in "\r\n\0"), "Invalid character in signer argument")
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def tool(directory, command, *args):
    # Java expands this argument file from the pipe. No passwords in argv, logs or files.
    options = ["-jar", TOOLS / "lib/hap-sign-tool.jar", command, *args]
    result = subprocess.run([JAVA, "@/dev/stdin"], cwd=directory,
                            input="\n".join(map(java_arg, options)) + "\n",
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    require(result.returncode == 0, f"DevEco {command} failed (exit {result.returncode})")


def device_id(target):
    hdc = TOOLS / "hdc"

    def query(*args):
        result = subprocess.run([hdc, *args], text=True, capture_output=True, timeout=15)
        require(result.returncode == 0, "HDC device query failed")
        return result.stdout.strip()

    devices = [s.strip() for s in query("list", "targets").splitlines() if s.strip() != "[Empty]"]
    if not target:
        require(len(devices) == 1, "Connect exactly one device or use --target")
        target = devices[0]
    require(target in devices, "HDC target unavailable")
    ids = re.findall(r"(?im)^\s*([a-f0-9]{64})\s*$", query("-t", target, "shell", "bm", "get", "-u"))
    require(len(ids) == 1, "Could not read device UDID from HDC")
    return ids[0].lower()


def manifest(hap):
    with ZipFile(hap) as z:
        require(z.testzip() is None and z.namelist().count("module.json") == 1, "Bad HAP")
        app = json.loads(z.read("module.json"))["app"]
    expected = json.loads((ROOT / "AppScope/app.json5").read_text())["app"]
    require(app["bundleName"] == BUNDLE == expected["bundleName"], "Wrong application bundle")
    require(all(app[k] == expected[k] for k in ("versionName", "versionCode")),
            "Outdated HAP, rebuild first")
    require(app["buildMode"] in ("debug", "release") and
            re.fullmatch(r"[0-9.]+", app["versionName"]), "Unexpected build metadata")
    return app


def check_profile(report, cert_chain, udid):
    require(report.get("verifiedPassed") is True, "Invalid profile signature")
    profile = report["content"]
    require(profile["type"] == "debug" and profile["bundle-info"]["bundle-name"] == BUNDLE,
            "Expected a Jotfinch debug profile")
    valid = profile["validity"]
    require(valid["not-before"] <= time.time() < valid["not-after"], "Profile is not valid today")
    debug = profile["debug-info"]
    require(debug["device-id-type"].lower() == "udid" and
            udid in [s.lower() for s in debug["device-ids"]], "Device is not authorized")
    certs = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", cert_chain, re.S)
    leaf = ssl.PEM_cert_to_DER_cert(profile["bundle-info"]["development-certificate"])
    require(leaf in map(ssl.PEM_cert_to_DER_cert, certs), "Wrong development certificate")
    return leaf


def sign(config, target):
    app = manifest(UNSIGNED)
    udid = device_id(target)
    settings = json.loads(private(config).read_text())
    profile = private(Path(settings["profileFile"]).expanduser().resolve())
    keystore = private(Path(settings["keystoreFile"]).expanduser().resolve())
    chain = Path(settings["appCertFile"]).expanduser().resolve()
    password_file = private(Path(settings["passwordFile"]).expanduser().resolve())
    folder = ROOT / "build/device"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = f"Jotfinch-{app['versionName']}-{app['buildMode']}-device.hap"
    with tempfile.TemporaryDirectory(dir=folder) as work:
        tmp = Path(work)
        report = tmp / "profile.json"
        tool(tmp, "verify-profile", "-inFile", profile, "-outFile", report)
        check_profile(json.loads(report.read_text()), chain.read_text(), udid)
        password = password_file.read_text().rstrip("\r\n")
        require(password, "Empty keystore password")
        output = tmp / name
        # HarmonyOS encodes 6.0.2(22) as 60002022. The signer needs the API level.
        api = int(app["minAPIVersion"]) % 1000
        tool(tmp, "sign-app", "-mode", "localSign", "-keyAlias", settings["keyAlias"],
             "-keyPwd", password, "-keystoreFile", keystore, "-keystorePwd", password,
             "-signAlg", "SHA256withECDSA", "-appCertFile", chain, "-profileFile", profile,
             "-compatibleVersion", api, "-inFile", UNSIGNED, "-outFile", output)
        embedded = tmp / "embedded.p7b"
        tool(tmp, "verify-app", "-inFile", output, "-outCertChain", tmp / "chain.cer",
             "-outProfile", embedded)
        require(embedded.read_bytes() == profile.read_bytes() and manifest(output) == app,
                "Signed HAP does not match supplied profile and build")
        output.chmod(0o600)
        output.replace(folder / name)
    print("Verified HAP (debug profile):", folder / name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=CONFIG)
    parser.add_argument("--target", help="HDC target when several devices are connected")
    params = parser.parse_args()
    try:
        sign(params.config.expanduser(), params.target)
    except (KeyError, ValueError, TypeError, OSError, BadZipFile, subprocess.TimeoutExpired) as error:
        sys.exit(f"Signing failed: {error}")
