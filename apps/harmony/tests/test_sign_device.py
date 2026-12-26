"""Device signing guardrails. Run on the host without HDC, a key or a real profile."""
import importlib.util
import json
from pathlib import Path
import ssl
import tempfile
import time
import unittest
from unittest.mock import patch
from zipfile import ZipFile

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/sign-device.py"
SPEC = importlib.util.spec_from_file_location("sign_device", SCRIPT)
sign = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sign)
CERT = ssl.DER_cert_to_PEM_cert(b"synthetic certificate")


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.profile = {
            "type": "debug",
            "bundle-info": {"bundle-name": sign.BUNDLE, "development-certificate": CERT},
            "debug-info": {"device-id-type": "udid", "device-ids": ["ABC"]},
            "validity": {"not-before": time.time() - 60, "not-after": time.time() + 60},
        }
        self.result = {"verifiedPassed": True, "content": self.profile}

    def check(self, cert=CERT, device="abc"):
        sign.check_profile(self.result, cert, device)

    def test_valid_profile_with_multiple_certificates(self):
        self.check(ssl.DER_cert_to_PEM_cert(b"issuer") + CERT)

    def test_reject_invalid_signature_expired_or_release_profile(self):
        for key, value in [("type", "release"), ("validity", {"not-before": 0, "not-after": 1})]:
            with patch.dict(self.profile, {key: value}), self.assertRaises(ValueError):
                self.check()
        self.result["verifiedPassed"] = False
        with self.assertRaises(ValueError):
            self.check()

    def test_reject_wrong_certificate_device_or_bundle(self):
        with self.assertRaises(ValueError):
            self.check(cert=ssl.DER_cert_to_PEM_cert(b"another"))
        with self.assertRaises(ValueError):
            self.check(device="def")
        self.profile["bundle-info"]["bundle-name"] = "example.invalid"
        with self.assertRaises(ValueError):
            self.check()

    def test_reject_stale_build(self):
        app = json.loads((sign.ROOT / "AppScope/app.json5").read_text())["app"]
        with tempfile.TemporaryDirectory() as work:
            hap = Path(work) / "unsigned.hap"
            for code in (app["versionCode"], -1):
                with ZipFile(hap, "w") as archive:
                    data = dict(app, versionCode=code, buildMode="debug")
                    archive.writestr("module.json", json.dumps({"app": data}))
                if code < 0:
                    with self.assertRaises(ValueError):
                        sign.manifest(hap)
                else:
                    self.assertEqual(sign.manifest(hap), data)

    def test_password_is_only_sent_to_stdin(self):
        example = 'sample "with spaces" \\'
        with patch.object(sign.subprocess, "run") as run:
            run.return_value.returncode = 0
            sign.tool(".", "sign-app", "-keyPwd", example)
            self.assertEqual(run.call_args.args[0], [sign.JAVA, "@/dev/stdin"])
            self.assertIn(sign.java_arg(example), run.call_args.kwargs["input"])
        with self.assertRaises(ValueError):
            sign.java_arg("first\nsecond")

    def test_password_permissions(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "password"
            path.touch(mode=0o600)
            self.assertEqual(sign.private(path), path)
            path.chmod(0o644)
            with self.assertRaises(ValueError):
                sign.private(path)


if __name__ == "__main__":
    unittest.main()
