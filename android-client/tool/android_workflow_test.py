import contextlib
import io
import json
import sqlite3
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock

from android_workflow import Apk, DataIdentity, FIXTURE, PRODUCTION, SafetyError, TEST, Workflow


class AndroidSafetyTest(unittest.TestCase):
    def setUp(self):
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in ('platform-tools/adb', 'build-tools/36.0.0/aapt',
                     'build-tools/36.0.0/apksigner'):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        self.execute = Mock()
        self.workflow = Workflow(self.root, 'device-1', execute=self.execute)
        self.apk = self.root / 'candidate.apk'
        self.apk.write_bytes(b'fake apk')
        self.signer = 'a' * 64

    def apk_output(self, package):
        return [
            f"package: name='{package}' versionCode='1'",
            f'Signer #1 certificate SHA-256 digest: {self.signer}',
        ]

    def test_clean_install_requires_exact_model_before_package_operations(self):
        self.execute.side_effect = ['device', 'other-device']
        with self.assertRaises(SafetyError):
            self.workflow.verify_clean_device()
        self.assertEqual(self.execute.call_count, 2)

    def test_clean_install_rejects_another_android_user_profile(self):
        self.execute.side_effect = ['device', '24117RN76E', 'Redmi Note 14', '0',
                                    'UserInfo{0:Owner:4c13}\nUserInfo{10:Work:30}']
        with self.assertRaises(SafetyError):
            self.workflow.verify_clean_device()
        self.assertEqual(self.execute.call_count, 5)

    def test_clean_candidate_requires_backup_disabled(self):
        self.workflow.inspect_apk = Mock(return_value=Apk(TEST, 2, frozenset({self.signer})))
        self.execute.return_value = 'A: android:allowBackup(0x01010280)=(type 0x12)0xffffffff'
        with self.assertRaises(SafetyError):
            self.workflow.clean_candidate(self.apk)
        self.execute.assert_called_once()

    def test_clean_resume_refuses_a_receipt_for_another_device(self):
        recovery = self.root / 'recovery'
        recovery.mkdir(mode=0o700)
        (recovery / 'clean-install.used.json').write_text(json.dumps({
            'serial': 'different-device',
            'package': TEST,
        }))
        self.workflow.clean_candidate = Mock(return_value=Apk(TEST, 2, frozenset({self.signer})))
        with self.assertRaises(SafetyError):
            self.workflow.resume_clean_test(self.apk, recovery, 'fixture-approval')
        self.execute.assert_not_called()

    def test_recovery_rejects_authentication_data(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.executescript('''
            CREATE TABLE tasks(id INTEGER);
            CREATE TABLE task_sources(id INTEGER);
            CREATE TABLE kv(key TEXT, value TEXT);
            INSERT INTO kv VALUES ('app_language','uk');
        ''')
        self.assertEqual(self.workflow.validate_recovery_database(db)['kv'], 1)
        db.execute("INSERT INTO kv VALUES ('secret:dummy','synthetic')")
        with self.assertRaises(SafetyError):
            self.workflow.validate_recovery_database(db)

    def test_reset_refuses_protected_and_unknown_packages_before_adb(self):
        for operation in ('clear', 'uninstall'):
            for package in (PRODUCTION, TEST, FIXTURE + '.other', ''):
                with self.subTest(operation=operation, package=package):
                    with self.assertRaises(SafetyError):
                        self.workflow.reset_fixture(operation, package, f'{operation}:{package}:device-1')
        self.execute.assert_not_called()

    def test_reset_requires_exact_approval(self):
        with self.assertRaises(SafetyError):
            self.workflow.reset_fixture('clear', FIXTURE, f'uninstall:{FIXTURE}:device-1')
        self.execute.assert_not_called()

    def test_reset_refuses_substring_installation(self):
        self.execute.side_effect = ['device', f'package:{FIXTURE}.other']
        with self.assertRaises(SafetyError):
            self.workflow.reset_fixture('clear', FIXTURE, f'clear:{FIXTURE}:device-1')
        self.assertEqual(self.execute.call_count, 2)

    def test_reset_refuses_an_installed_manifest_mismatch(self):
        self.execute.side_effect = [
            'device', f'package:{FIXTURE}', 'package:/data/app/location/base.apk',
            '', *self.apk_output(TEST),
        ]
        with self.assertRaises(SafetyError):
            self.workflow.reset_fixture('uninstall', FIXTURE, f'uninstall:{FIXTURE}:device-1')
        self.assertEqual(self.execute.call_count, 6)
        self.assertTrue(all(call.args[3:4] != ('uninstall',)
                            for call in self.execute.call_args_list))

    def test_approved_reset_of_verified_fixture_is_exact(self):
        self.execute.side_effect = [
            'device', f'package:{FIXTURE}', 'package:/data/app/location/base.apk',
            '', *self.apk_output(FIXTURE), 'Success',
        ]
        with contextlib.redirect_stdout(io.StringIO()):
            self.workflow.reset_fixture('clear', FIXTURE, f'clear:{FIXTURE}:device-1')
        self.execute.assert_called_with(
            self.workflow.adb, '-s', 'device-1', 'shell', 'pm', 'clear', FIXTURE,
        )

    def test_fixture_runner_refuses_persistent_apk_before_adb(self):
        self.execute.side_effect = self.apk_output(TEST)
        with self.assertRaises(SafetyError):
            self.workflow.run_fixture(self.apk)
        self.assertEqual(self.execute.call_count, 2)

    def test_update_rejects_approval_for_another_apk_before_adb(self):
        self.execute.side_effect = self.apk_output(TEST)
        with self.assertRaises(SafetyError):
            self.workflow.test_update(self.apk, f'update:{TEST}:device-1:bad-sha')
        self.assertEqual(self.execute.call_count, 2)

    def test_install_does_not_fall_back_to_uninstall(self):
        self.execute.return_value = 'Failure'
        metadata = Apk(TEST, 1, frozenset({self.signer}))
        with self.assertRaises(SafetyError):
            self.workflow.install(metadata, TEST, metadata, self.apk)
        self.execute.assert_called_once_with(
            self.workflow.adb, '-s', 'device-1', 'install', '-r', self.apk,
        )

    def test_install_refuses_mismatch_or_downgrade(self):
        current = Apk(TEST, 2, frozenset({self.signer}))
        for candidate in (
            Apk(TEST, 2, frozenset({'b' * 64})),
            Apk(FIXTURE, 2, current.signers),
            Apk(TEST, 1, current.signers),
        ):
            with self.assertRaises(SafetyError):
                self.workflow.install(candidate, TEST, current, self.apk)
        self.execute.assert_not_called()

    def test_update_does_not_launch_when_data_identity_changes(self):
        import hashlib

        metadata = Apk(TEST, 1, frozenset({self.signer}))
        self.workflow.inspect_apk = Mock(return_value=metadata)
        self.workflow.verify_device = Mock()
        self.workflow.installed_apk = Mock(return_value=metadata)
        self.workflow.data_identity = Mock(side_effect=[
            DataIdentity(1001, 'before', ('1:1', '1:2', 'absent', 'absent', 'absent')),
            DataIdentity(1001, 'before', ('1:1', '1:2', 'absent', 'absent', 'absent')),
            DataIdentity(1001, 'before', ('1:1', '1:3', 'absent', 'absent', 'absent')),
        ])
        self.workflow.stop = Mock()
        self.workflow.test_database_fingerprint = Mock()
        self.workflow.install = Mock()
        self.workflow.start = Mock()
        digest = hashlib.sha256(self.apk.read_bytes()).hexdigest()
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SafetyError):
            self.workflow.test_update(self.apk, f'update:{TEST}:device-1:{digest}')
        self.workflow.install.assert_called_once()
        self.workflow.start.assert_not_called()


if __name__ == '__main__':
    unittest.main()
