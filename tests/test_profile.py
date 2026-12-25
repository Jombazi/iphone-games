import datetime
import hashlib
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'scripts' / 'prepare_profile.py'


class ProfileTests(unittest.TestCase):
    def prepare(self, identifier, expiry=datetime.datetime(2099, 1, 1), *, test_profile_id=False):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source, output = root / 'profile.plist', root / 'entitlements.plist'
            cert = b'test certificate bytes'
            source.write_bytes(plistlib.dumps({
                'ExpirationDate': expiry,
                'ProvisionedDevices': ['fixture'],
                'DeveloperCertificates': [cert],
                'Entitlements': {'application-identifier': identifier,
                                 'com.apple.developer.team-identifier': 'TEAM',
                                 'get-task-allow': False},
            }))
            result = subprocess.run([sys.executable, str(SCRIPT), str(source), str(output),
                                     'com.example.second', hashlib.sha1(cert).hexdigest()],
                                    capture_output=True, text=True,
                                    env=dict(os.environ, TEST_PROFILE_APP_IDENTIFIER=str(test_profile_id).lower()))
            return result, plistlib.loads(output.read_bytes()) if output.exists() else None

    def test_opt_in_uses_explicit_profile_entitlement_unchanged(self):
        result, entitlements = self.prepare('PREFIX.com.different.app', test_profile_id=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        assert entitlements is not None
        self.assertEqual(entitlements['application-identifier'], 'PREFIX.com.different.app')

    def test_expands_wildcard_to_stable_bundle_id(self):
        result, entitlements = self.prepare('PREFIX.*')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(entitlements['application-identifier'], 'PREFIX.com.example.second')
        self.assertEqual(entitlements['com.apple.developer.team-identifier'], 'TEAM')

    def test_rejects_incompatible_explicit_profile(self):
        result, _ = self.prepare('PREFIX.com.different.app')
        self.assertIn('does not authorize', result.stderr)
        self.assertNotEqual(result.returncode, 0)

    def test_rejects_expired_profile(self):
        result, _ = self.prepare('PREFIX.*', datetime.datetime(2000, 1, 1))
        self.assertIn('expired', result.stderr)
        self.assertNotEqual(result.returncode, 0)
