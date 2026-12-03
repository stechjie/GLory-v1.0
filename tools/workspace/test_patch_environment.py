import json
from pathlib import Path
import tempfile
import unittest
import zipfile
from unittest.mock import patch
import patch_environment as env
import glory_build as b

class EnvironmentTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.stage = self.root / "stage"
        self.boot = dict(base_id="glory-fixture", platform="android", channel="internal",
                         backend_url=env.TARGETS["internal"][1], firebase_host="glory-patches.web.app")
        for name, value in [(env.ACCOUNT, 'const DEFAULT_BACKEND_URL := "https://api.gogoglory.com"\n'),
                            (env.NETWORK, 'const SERVER_HOST := "battle.gogoglory.com"\n'),
                            (env.CERT, b.PROD_DTLS_PEM)]:
            p = self.stage / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(value)
        self.base = self.root / "base.zip"
        with zipfile.ZipFile(self.base, "w") as z:
            z.writestr("patcher/boot.json", json.dumps(self.boot))
        source = self.root / "patch-stage" / env.CERT
        source.parent.mkdir(parents=True)
        source.write_text('extends RefCounted\nconst PEM := """' + (Path(__file__).parent / "fixtures/test-battle-cert.pem").read_text() + '"""\n')
        self.source = source

    def test_restores_test_endpoints_and_certificate(self):
        result = env.configure_stage(self.stage, self.boot, self.base)
        self.assertEqual(result["environment"], "test")
        self.assertIn('"https://test-api.gogoglory.com"', (self.stage/env.ACCOUNT).read_text())
        self.assertIn('"test-battle.gogoglory.com"', (self.stage/env.NETWORK).read_text())
        self.assertEqual(b.pem_sha256((self.stage/env.CERT).read_bytes()), b.TEST_DTLS_SHA256)

    def test_mixed_boot_rejected(self):
        with self.assertRaises(ValueError):
            env.expected_target(dict(self.boot, backend_url=env.TARGETS["production"][1]))

    def test_base_channel_mismatch_rejected(self):
        with self.assertRaises(ValueError):
            env.configure_stage(self.stage, dict(self.boot, platform="ios"), self.base)

    def test_wrong_certificate_source_rejected(self):
        self.source.write_text(b.PROD_DTLS_PEM)
        with self.assertRaises(ValueError):
            env.configure_stage(self.stage, self.boot, self.base)

    def test_compiled_probe_rejects_prod_even_if_boot_internal(self):
        actual = dict(account=env.TARGETS["production"][1], battle=env.TARGETS["production"][2],
                      pin=env.TARGETS["production"][3], port=8080, protocol=49)
        with patch("patch_environment.subprocess.run") as run:
            run.return_value.returncode=0
            run.return_value.stderr=""
            run.return_value.stdout="ENVIRONMENT_PROBE "+json.dumps(actual)
            with self.assertRaisesRegex(ValueError, "wrong environment"):
                env.verify_overlay("/fake-engine", self.base)

if __name__ == "__main__":
    unittest.main()
