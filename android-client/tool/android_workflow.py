#!/usr/bin/env python3
"""Android device operations for Homework Planner with fixed package boundaries."""

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import stat
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import time


PRODUCTION = 'com.example.homework_planner'
TEST = f'{PRODUCTION}.verification'
FIXTURE = f'{PRODUCTION}.evaluation_fixture'
REDMI_NOTE_14 = '24117RN76E'
REDMI_MARKET_NAME = 'Redmi Note 14'
MAIN_ACTIVITY = f'{PRODUCTION}.MainActivity'
DATA_PATHS = (
    'databases/homework_planner.db',
    'no_backup/telegram-config.v1',
    'no_backup/telegram-session',
    'no_backup/telegram-session-rebuilt',
    'no_backup/telegram_evaluation.db',
    'databases/homework_planner.db.attachments',
)


class SafetyError(Exception):
    pass


def require(condition, explanation):
    if not condition:
        raise SafetyError(explanation)


def command(*args):
    result = subprocess.run(args, capture_output=True, text=True, timeout=120)
    if result.returncode != 0:
        # Device errors can contain private data or host paths. Do not relay raw output.
        raise SafetyError(f'{Path(args[0]).name} failed (exit {result.returncode}).')
    return result.stdout


@dataclass(frozen=True)
class Apk:
    package: str
    version: int
    signers: frozenset[str]


@dataclass(frozen=True)
class DataIdentity:
    app_id: int
    first_install: str
    files: tuple[str, ...]


class Workflow:
    def __init__(self, sdk, serial, execute=command):
        require(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.:-]*', serial),
                'An explicit, valid device serial is required.')
        self.serial = serial
        self.adb = sdk / 'platform-tools' / 'adb'
        versions = [
            item for item in (sdk / 'build-tools').glob('*')
            if re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', item.name)
            and (item / 'aapt').is_file() and (item / 'apksigner').is_file()
        ]
        require(versions and self.adb.is_file(), 'ADB, aapt and apksigner are required.')
        tools = max(versions, key=lambda item: tuple(map(int, item.name.split('.'))))
        self.sdk = sdk
        self.tools = tools
        self.aapt = tools / 'aapt'
        self.apksigner = tools / 'apksigner'
        self.execute = execute

    def device(self, *args):
        return self.execute(self.adb, '-s', self.serial, *args)

    def verify_device(self):
        require(self.device('get-state').strip() == 'device',
                'The selected device is unavailable or unauthorized.')

    def inspect_apk(self, path):
        output = self.execute(self.aapt, 'dump', 'badging', path)
        metadata = re.findall(r"^package: name='([a-zA-Z0-9_.]+)' versionCode='([0-9]+)'", output, re.M)
        require(len(metadata) == 1, 'The APK package and version could not be verified.')
        package, version = metadata[0]
        require(package in (TEST, FIXTURE), 'This workflow does not handle that APK package.')
        signature = self.execute(self.apksigner, 'verify', '--print-certs', path)
        signers = re.findall(r'^Signer #[0-9]+ certificate SHA-256 digest: ([a-fA-F0-9]{64})$', signature, re.M)
        require(signers, 'The APK signing certificate could not be verified.')
        return Apk(package, int(version), frozenset(s.lower() for s in signers))

    def installed_apk(self, package, directory, *, optional=False):
        require(package in (TEST, FIXTURE), 'This workflow does not inspect that installation.')
        installed = self.device('shell', 'pm', 'list', 'packages', package).splitlines()
        if optional and not installed:
            return None
        require(f'package:{package}' in installed, 'The exact target package is not installed.')
        paths = self.device('shell', 'pm', 'path', package).splitlines()
        bases = [path.removeprefix('package:') for path in paths
                 if re.fullmatch(r'package:/data/app/[^\s]+/base\.apk', path)]
        require(len(bases) == 1, 'The installed base APK could not be identified.')
        path = directory / 'installed.apk'
        self.device('pull', bases[0], path)
        result = self.inspect_apk(path)
        require(result.package == package, 'Installed APK identity does not match the requested package.')
        return result

    def data_identity(self):
        # Test only. Request inode/presence metadata for fixed paths, with no file reads.
        output = self.device('shell', 'dumpsys', 'package', TEST)
        app_ids = re.findall(r'^\s+(?:appId|userId)=([0-9]+)$', output, re.M)
        first_install = re.findall(r'^\s+firstInstallTime=(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})$', output, re.M)
        require(len(set(app_ids)) == len(set(first_install)) == 1,
                'Could not verify persistent Test installation metadata.')
        files = []
        for path in ('.', *DATA_PATHS):
            script = f'if [ -e {path} ]; then stat -c %d:%i {path}; else echo absent; fi'
            entry = self.device('shell', 'run-as', TEST, 'sh', '-c', f"'{script}'").strip()
            require(re.fullmatch(r'[0-9]+:[0-9]+|absent', entry),
                    'Could not verify persistent Test data metadata.')
            files.append(entry)
        require(files[0] != 'absent' and files[1] != 'absent',
                'The existing Test data directory and database must be identifiable.')
        return DataIdentity(int(app_ids[0]), first_install[0], tuple(files))

    def install(self, apk, package, before, path):
        require(package in (TEST, FIXTURE) and apk.package == package,
                'APK and installation target do not match.')
        if before is not None:
            require(before.signers == apk.signers, 'Signing certificates differ. Existing app was preserved.')
            require(before.version <= apk.version, 'An APK downgrade is refused.')
        # This is the only install path. A failure is terminal, with no uninstall fallback.
        result = self.device('install', '-r', path)
        require('Success' in result.splitlines(), 'Android did not confirm a successful replacement.')

    def test_database_fingerprint(self):
        # Hash only Test's normal SQLite files on-device, while the process is stopped.
        fingerprints = []
        for suffix in ('', '-wal', '-journal'):
            path = f'databases/homework_planner.db{suffix}'
            script = f'if [ -f {path} ]; then sha256sum {path}; else echo absent; fi'
            entry = self.device('shell', 'run-as', TEST, 'sh', '-c', f"'{script}'").strip()
            require(entry == 'absent' or re.fullmatch(r'[a-f0-9]{64}  ' + re.escape(path), entry),
                    'Could not verify the Test database checksum.')
            fingerprints.append(entry)
        require(fingerprints[0] != 'absent', 'The Test database is missing.')
        return tuple(fingerprints)

    def stop(self, package):
        require(package in (TEST, FIXTURE), 'This workflow does not restart that package.')
        self.device('shell', 'am', 'force-stop', package)

    def start(self, package):
        require(package in (TEST, FIXTURE), 'This workflow does not launch that package.')
        result = self.device('shell', 'am', 'start', '-W', '-n', f'{package}/{MAIN_ACTIVITY}')
        require('Status: ok' in result.splitlines(), 'Android did not confirm the launch.')
        pid = self.device('shell', 'pidof', package).strip()
        require(re.fullmatch(r'[0-9]+', pid), 'The expected app process is unavailable.')
        return pid

    def test_update(self, path, approval=None):
        with TemporaryDirectory(prefix='hp-android-') as temp:
            directory = Path(temp)
            staged = directory / 'candidate.apk'
            shutil.copyfile(path, staged)
            apk = self.inspect_apk(staged)
            require(apk.package == TEST, 'Only the persistent Test APK can be used for a Test update.')
            with staged.open('rb') as stream:
                digest = hashlib.file_digest(stream, 'sha256').hexdigest()
            key = f'update:{TEST}:{self.serial}:{digest}'
            if approval is not None:
                require(approval == key, 'Approval must match the exact APK, package and device.')
            self.verify_device()
            before = self.installed_apk(TEST, directory)
            require(before.signers == apk.signers, 'Signing certificates differ. Existing app was preserved.')
            require(before.version <= apk.version, 'An APK downgrade is refused.')
            identity = self.data_identity()
            print(f'Target {TEST} on {self.serial}, version {before.version} → {apk.version}.', flush=True)
            print(f'Existing database verified. Telegram config present: {identity.files[2] != "absent"}. '
                  f'Session directories present: {sum(item != "absent" for item in identity.files[3:5])}.',
                  flush=True)
            if approval is None:
                print(f'Exact approval for this APK: {key}')
                return
            self.stop(TEST)
            identity = self.data_identity()
            fingerprint = self.test_database_fingerprint()
            self.install(apk, TEST, before, staged)
            require(self.data_identity() == identity, 'Test data identity changed after the APK update.')
            require(self.test_database_fingerprint() == fingerprint,
                    'The Test database changed during the APK update.')
            self.start(TEST)
            after = self.data_identity()
            require(after.app_id == identity.app_id and after.first_install == identity.first_install
                    and all(prior == 'absent' or current == prior
                            for prior, current in zip(identity.files, after.files, strict=True)),
                    'Previously present Test data identity changed after cold start.')
            require(self.installed_apk(TEST, directory) == apk, 'Installed APK identity changed unexpectedly.')
            print('Test updated in place and cold-started. Database bytes and existing data identities verified.')

    def run_fixture(self, path, *, timeout_seconds=90, verify_restart=False):
        require(1 <= timeout_seconds <= 420, 'Invalid disposable test timeout.')
        with TemporaryDirectory(prefix='hp-android-') as temp:
            directory = Path(temp)
            staged = directory / 'candidate.apk'
            shutil.copyfile(path, staged)
            apk = self.inspect_apk(staged)
            require(apk.package == FIXTURE, 'The integration-test APK must be the exact disposable package.')
            self.verify_device()
            before = self.installed_apk(FIXTURE, directory, optional=True)
            self.install(apk, FIXTURE, before, staged)
            require(self.installed_apk(FIXTURE, directory) == apk, 'Fixture installation identity could not be verified.')
        self._run_installed_fixture(timeout_seconds)
        if verify_restart:
            self._run_installed_fixture(timeout_seconds)
            print('Disposable fixture cold restart verified.', flush=True)

    def _run_installed_fixture(self, timeout_seconds):
        cutoff = self.device('shell', 'date', '+%s').strip()
        require(re.fullmatch(r'[0-9]+', cutoff), 'The device clock is unavailable.')
        self.stop(FIXTURE)
        pid = self.start(FIXTURE)
        deadline = time.monotonic() + timeout_seconds
        while time.monotonic() < deadline:
            raw = self.device('logcat', '-d', f'--pid={pid}', '-v', 'epoch', '-s', 'flutter:I')
            for line in raw.splitlines():
                match = re.fullmatch(
                    r'\s*(\d+)\.\d+\s+\d+\s+\d+\s+I flutter\s*: .*?'
                    r'\+(\d+)(?: -\d+)?: (All tests passed!|Some tests failed\.)', line,
                )
                if match and int(match[1]) >= int(cutoff):
                    require(match[3] == 'All tests passed!', 'Disposable integration test failed.')
                    print(f'Disposable Flutter runner passed (+{match[2]}, including teardown).')
                    return
            time.sleep(1)
        raise SafetyError('No disposable integration test result was captured.')

    def verify_clean_device(self):
        self.verify_device()
        require(
            self.device('shell', 'getprop', 'ro.product.model').strip() == REDMI_NOTE_14
            and self.device('shell', 'getprop', 'ro.product.marketname').strip() == REDMI_MARKET_NAME,
            'Clean Test installation is restricted to the verified Redmi Note 14 model.',
        )
        require(self.device('shell', 'am', 'get-current-user').strip() == '0',
                'Clean Test installation requires the verified Android user 0.')
        users = self.device('shell', 'pm', 'list', 'users')
        require(re.findall(r'UserInfo\{([0-9]+):', users) == ['0'],
                'Other Android profiles are present. Global package removal refused.')

    def clean_candidate(self, path):
        apk = self.inspect_apk(path)
        require(apk.package == TEST, 'The clean installation candidate must be Homework Planner Test.')
        manifest = self.execute(self.aapt, 'dump', 'xmltree', path, 'AndroidManifest.xml')
        require(re.search(r'android:allowBackup[^=\n]*=\(type 0x12\)0x0\b', manifest),
                'The candidate must disable Android backup.')
        badging = self.execute(self.aapt, 'dump', 'badging', path)
        require(re.search(r"^native-code: 'arm64-v8a'\s*$", badging, re.M),
                'The candidate must be the signed ARM64-only APK.')
        require("application-label:'Homework Planner Test'" in badging,
                'The candidate must have the persistent Test application label.')
        return apk

    def _device_file(self, args, *, payload=None, output=None):
        result = subprocess.run((self.adb, '-s', self.serial, *args),
                                input=payload, stdout=output or subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=120)
        require(result.returncode == 0, 'Android could not transfer a scoped Test file.')
        return result.stdout

    def recovery_snapshot(self, directory, *, inspect=False):
        self.verify_device()
        targets = [p for p in (self.sdk / 'platforms').glob('android-*')
                   if p.name.removeprefix('android-').isdecimal() and (p / 'android.jar').is_file()]
        require(targets and (self.tools / 'd8').is_file(), 'Android SDK compiler is required for recovery.')
        platform = max(targets, key=lambda p: int(p.name.removeprefix('android-')))
        jar = 'code_cache/planner-clean-recovery.jar'
        snapshot = 'code_cache/planner-clean-recovery.db'
        cleanup = (jar, snapshot, snapshot + '-journal', snapshot + '-wal', snapshot + '-shm')
        with TemporaryDirectory(prefix='hp-test-recovery-') as temp:
            build = Path(temp)
            self.execute('javac', '--release', '11', '-cp', platform / 'android.jar',
                         '-d', build, Path(__file__).with_name('AndroidRecoverySnapshot.java'))
            helper = build / 'recovery.jar'
            self.execute(self.tools / 'd8', '--min-api', '28', '--output', helper,
                         build / 'AndroidRecoverySnapshot.class')
            clean = ' && '.join(
                f'if [ -f {path} ]; then unlink {path}; fi' for path in cleanup)
            self.device('shell', 'run-as', TEST, 'sh', '-c', f'"{clean}"')
            try:
                upload = f'cat > {jar} && chmod 400 {jar}'
                self._device_file(('shell', 'run-as', TEST, 'sh', '-c', f'"{upload}"'),
                                  payload=helper.read_bytes())
                mode = 'inspect' if inspect else 'export'
                command = f'CLASSPATH={jar} app_process /system/bin AndroidRecoverySnapshot {mode}'
                result = self.device('shell', 'run-as', TEST, 'sh', '-c', f'"{command}"')
                if inspect:
                    expected = {'tasks', 'sources', 'academic_subjects', 'timetable_slots',
                                'college_monitors', 'telegram_chat_sync', 'sync_jobs', 'saved_setup'}
                    counts = dict(re.findall(r'^([a-z_]+)=([0-9]+)$', result, re.M))
                    require(counts.keys() == expected and set(counts.values()) == {'0'},
                            'Clean Test database was not empty after first launch.')
                    return
                local = directory / 'recoverable.db'
                self._read_recovery_snapshot(snapshot, local)
                evaluation = directory / 'evaluation.db'
                self.device('shell', 'run-as', TEST, 'unlink', snapshot)
                script = (f'if [ -f {DATA_PATHS[4]} ]; then '
                          f'CLASSPATH={jar} app_process /system/bin AndroidRecoverySnapshot evaluation; '
                          'else echo absent; fi')
                result = self.device('shell', 'run-as', TEST, 'sh', '-c', f'"{script}"')
                if result.strip() != 'absent':
                    self._read_recovery_snapshot(snapshot, evaluation)
            finally:
                self.device('shell', 'run-as', TEST, 'sh', '-c', f'"{clean}"')

        with sqlite3.connect(f'{local.as_uri()}?mode=ro', uri=True) as db:
            counts = self.validate_recovery_database(db)
            keys = []
            if 'collected_items' in counts:
                columns = {row[1] for row in db.execute("PRAGMA table_info(collected_items)")}
                if 'storage_key' in columns:
                    keys = [row[0] for row in db.execute(
                        'SELECT DISTINCT storage_key FROM collected_items WHERE storage_key IS NOT NULL')]
        attachments = directory / 'attachments'
        attachments.mkdir(mode=0o700)
        missing = 0
        for key in keys:
            require(isinstance(key, str) and re.fullmatch(r'[a-f0-9]{64}(\.[a-z0-9]{1,12})?', key),
                    'The database contains an invalid attachment reference.')
            path = f'databases/homework_planner.db.attachments/{key}'
            probe = f'if [ -f {path} ] && [ ! -L {path} ]; then echo present; else echo absent; fi'
            state = self.device('shell', 'run-as', TEST, 'sh', '-c', f'"{probe}"').strip()
            require(state in ('present', 'absent'), 'Could not inspect a referenced attachment.')
            if state == 'absent':
                missing += 1
                continue
            target = attachments / key
            with target.open('xb') as stream:
                self._device_file(('exec-out', 'run-as', TEST, 'cat', path), output=stream)
            target.chmod(0o600)
            require(digest_file(target) == key.split('.')[0],
                    'A recovered attachment does not match its stored checksum.')
        evaluation_counts = {}
        if evaluation.is_file():
            with sqlite3.connect(f'{evaluation.as_uri()}?mode=ro', uri=True) as db:
                evaluation_counts = self.validate_recovery_database(db, evaluation=True)
        return {'tables': counts, 'attachments': len(keys) - missing,
                'missing_attachments': missing, 'evaluation': evaluation_counts}

    def _read_recovery_snapshot(self, remote, local):
        with local.open('xb') as stream:
            self._device_file(('exec-out', 'run-as', TEST, 'cat', remote), output=stream)
        local.chmod(0o600)

    @staticmethod
    def validate_recovery_database(db, *, evaluation=False):
        require(db.execute('PRAGMA integrity_check').fetchall() == [('ok',)],
                'The recovery database failed SQLite integrity verification.')
        # The export retains intentional application tables and rows, excluding
        # credential stores, serialized sync requests, and private sessions.
        tables = {row[0] for row in db.execute(
                  "SELECT name FROM sqlite_master WHERE type='table'")}
        allowed = {
            'sqlite_sequence', 'android_metadata', 'tasks', 'task_sources', 'sources', 'collected_items',
            'collected_messages', 'timetable_slots', 'academic_subjects', 'academic_subject_labels',
            'academic_subject_mappings', 'college_monitors', 'college_pages', 'college_page_monitors',
            'college_detection', 'telegram_chat_sync', 'telegram_inbox', 'telegram_changes',
            'telegram_detection_sources', 'telegram_detection_queue', 'telegram_detection_candidates',
            'telegram_detection_evidence', 'kv',
        }
        if evaluation:
            required = {'evaluation_runs', 'evaluation_chats', 'evaluation_snapshots',
                        'evaluation_messages', 'evaluation_examples'}
            allowed = required | {'sqlite_sequence', 'android_metadata'}
        else:
            required = {'tasks', 'task_sources', 'kv'}
        require(required <= tables <= allowed,
                'The backup contains unexpected tables or is incomplete.')
        if not evaluation:
            settings = {row[0] for row in db.execute('SELECT key FROM kv')}
            require(settings <= {'academic_plan', 'app_language', 'timetable_week_anchor', 'timezone',
                                 'batch_byte_budget', 'college_processing_mode',
                                 'telegram_detection_aliases', 'telegram_detection_mode'},
                    'The recovery database contains an unexpected settings key.')
        require(not db.execute('PRAGMA foreign_key_check').fetchone(),
                'The recovery database contains incomplete evidence references.')
        return {table: db.execute(f'SELECT count(*) FROM {table}').fetchone()[0]
                for table in sorted(tables - {'sqlite_sequence', 'android_metadata'})}

    def prepare_clean_test(self, apk_path, recovery_dir):
        self.verify_clean_device()
        candidate = self.clean_candidate(apk_path)
        require(len(self.device('shell', 'pm', 'path', TEST).splitlines()) == 1,
                'The previous Test installation has splits. A complete APK backup is required.')
        recovery_dir.mkdir(mode=0o700)
        before = self.installed_apk(TEST, recovery_dir)
        old_path = recovery_dir / 'installed.apk'
        old_path.chmod(0o600)
        require(candidate.signers == before.signers and candidate.version > before.version,
                'The clean replacement must have the same signer and a newer version.')
        self.stop(TEST)
        self.data_identity()
        fingerprints = self.test_database_fingerprint()
        recovered = self.recovery_snapshot(recovery_dir)
        require(tuple(fingerprints) == self.test_database_fingerprint(),
                'The Test database changed while creating its backup.')
        manifest = {
            'serial': self.serial, 'package': TEST, 'previous_version': before.version,
            'replacement_version': candidate.version, 'signers': sorted(candidate.signers),
            'replacement_sha256': digest_file(apk_path), 'old_sha256': digest_file(old_path),
            'recovery_sha256': digest_file(recovery_dir / 'recoverable.db'),
            'database_fingerprint': fingerprints, 'recovered': recovered,
            'evaluation_sha256': (digest_file(recovery_dir / 'evaluation.db')
                                  if recovered['evaluation'] else None),
            'approval': secrets.token_hex(24),
        }
        write_private_json(recovery_dir / 'clean-install.json', manifest)
        print(f'Backup verified for {TEST} on {self.serial}.', flush=True)
        return manifest['approval']

    def replace_clean_test(self, apk_path, recovery_dir, approval):
        require(stat.S_IMODE(recovery_dir.stat().st_mode) == 0o700,
                'The Test recovery directory must be private.')
        ticket = recovery_dir / 'clean-install.json'
        candidate = self.clean_candidate(apk_path)
        manifest = json.loads(ticket.read_text())
        require(manifest['serial'] == self.serial and manifest['package'] == TEST
                and manifest['approval'] == approval and bool(approval)
                and manifest['replacement_sha256'] == digest_file(apk_path)
                and manifest['replacement_version'] == candidate.version
                and manifest['signers'] == sorted(candidate.signers),
                'Clean approval must match this device, signed APK and one-time recovery plan.')
        old_path = recovery_dir / 'installed.apk'
        require(manifest['old_sha256'] == digest_file(old_path)
                and manifest['recovery_sha256'] == digest_file(recovery_dir / 'recoverable.db'),
                'The verified Test recovery files have changed.')
        if manifest['evaluation_sha256']:
            require(manifest['evaluation_sha256'] == digest_file(recovery_dir / 'evaluation.db'),
                    'The verified evaluation archive has changed.')
        attachments = list((recovery_dir / 'attachments').iterdir())
        require(len(attachments) == manifest['recovered']['attachments']
                and all(path.is_file() and not path.is_symlink()
                        and digest_file(path) == path.name.split('.')[0] for path in attachments),
                'The verified attachment files have changed.')
        self.verify_clean_device()
        require(len(self.device('shell', 'pm', 'path', TEST).splitlines()) == 1,
                'The previous Test installation layout changed after the backup.')
        with TemporaryDirectory(prefix='hp-clean-test-') as temp:
            directory = Path(temp)
            before = self.installed_apk(TEST, directory)
            require(digest_file(directory / 'installed.apk') == manifest['old_sha256']
                    and before.signers == candidate.signers and before.version < candidate.version,
                    'The installed Test APK differs from the approved recovery plan.')
            staged = directory / 'candidate.apk'
            shutil.copyfile(apk_path, staged)
            require(digest_file(staged) == manifest['replacement_sha256'],
                    'The staged APK differs from the approved replacement.')
            self.stop(TEST)
            require(self.test_database_fingerprint() == tuple(manifest['database_fingerprint']),
                    'The existing Test data changed since backup.')
            used = recovery_dir / 'clean-install.used.json'
            os.link(ticket, used)
            ticket.unlink()
            require('Success' in self.device('uninstall', TEST).splitlines(),
                    'Android did not confirm uninstalling the intended Test package.')
            self._finish_clean_test(candidate, staged, directory, manifest)

    def resume_clean_test(self, apk_path, recovery_dir, approval):
        # The used receipt can only finish the installation. This entry point
        # has no path that removes a package or replaces an unexpected APK.
        require(stat.S_IMODE(recovery_dir.stat().st_mode) == 0o700,
                'The Test recovery directory must be private.')
        require(not (recovery_dir / 'clean-install.json').exists(),
                'The clean removal approval must already have been consumed.')
        receipt = recovery_dir / 'clean-install.used.json'
        manifest = json.loads(receipt.read_text())
        candidate = self.clean_candidate(apk_path)
        require(manifest['serial'] == self.serial and manifest['package'] == TEST
                and manifest['approval'] == approval and bool(approval)
                and manifest['replacement_sha256'] == digest_file(apk_path)
                and manifest['replacement_version'] == candidate.version
                and manifest['signers'] == sorted(candidate.signers)
                and manifest['old_sha256'] == digest_file(recovery_dir / 'installed.apk')
                and manifest['recovery_sha256'] == digest_file(recovery_dir / 'recoverable.db'),
                'The used receipt must match the verified device, artifact and recovery files.')
        self.verify_clean_device()
        with TemporaryDirectory(prefix='hp-resume-clean-test-') as temp:
            directory = Path(temp)
            staged = directory / 'candidate.apk'
            shutil.copyfile(apk_path, staged)
            require(digest_file(staged) == manifest['replacement_sha256'],
                    'The staged APK differs from the approved replacement.')
            installed = self.installed_apk(TEST, directory, optional=True)
            if installed is None:
                self._finish_clean_test(candidate, staged, directory, manifest)
            else:
                self._verify_clean_install(candidate, directory, manifest)

    def _finish_clean_test(self, candidate, staged, directory, manifest):
        # Collect only the package install result code. Do not log Android's
        # full diagnostics or automatically reinstall the old APK on a denial.
        result = subprocess.run((self.adb, '-s', self.serial, 'install',
                                 '--no-streaming', '--user', '0', staged),
                                capture_output=True, text=True, timeout=180)
        if result.returncode != 0 or 'Success' not in result.stdout.splitlines():
            status = re.search(r'\bINSTALL_(?:FAILED|PARSE_FAILED)_[A-Z0-9_]+\b',
                               result.stdout + '\n' + result.stderr)
            suffix = f' ({status[0]})' if status else ''
            raise SafetyError(f'Android declined the Test APK{suffix}. The verified recovery backup '
                              'and the used receipt are available to resume.')
        self._verify_clean_install(candidate, directory, manifest)

    def _verify_clean_install(self, candidate, directory, manifest):
        require(self.installed_apk(TEST, directory) == candidate
                and digest_file(directory / 'installed.apk') == manifest['replacement_sha256'],
                'Installed APK does not match the verified Stage 7.4 APK.')
        self.verify_no_account_files(before_start=True)
        self.start(TEST)
        print('The approved Test APK was clean-installed and launched.', flush=True)

    def verify_no_account_files(self, *, before_start=False):
        # Check presence only. No secret, preference or session contents are read.
        paths = [*DATA_PATHS[1:4], 'app_webview/Default/Cookies', 'app_webview/Cookies',
                 'app_webview/Default/Network/Cookies']
        if before_start:
            paths += [DATA_PATHS[0], DATA_PATHS[4], DATA_PATHS[5], 'shared_prefs']
        for path in paths:
            script = f'if [ -e {path} ]; then echo present; else echo absent; fi'
            require(self.device('shell', 'run-as', TEST, 'sh', '-c', f'"{script}"').strip() == 'absent',
                    'An account or session artifact was present after the clean installation.')

    def reset_fixture(self, operation, package, approval):
        require(operation in ('clear', 'uninstall') and package == FIXTURE,
                'Only the exact disposable integration package can be cleared or uninstalled.')
        require(approval == f'{operation}:{FIXTURE}:{self.serial}',
                'Destruction requires exact approval for the operation, disposable package and device.')
        self.verify_device()
        with TemporaryDirectory(prefix='hp-android-') as temp:
            self.installed_apk(FIXTURE, Path(temp))
        args = ('shell', 'pm', 'clear', FIXTURE) if operation == 'clear' else ('uninstall', FIXTURE)
        require('Success' in self.device(*args).splitlines(),
                'Android did not confirm the disposable reset.')
        print(f'{operation} succeeded for the disposable package.')


def digest_file(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def write_private_json(path, value):
    with path.open('x') as stream:
        path.chmod(0o600)
        json.dump(value, stream, indent=2)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    default_sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT') or Path.home() / 'Android/Sdk'
    parser.add_argument('--sdk', type=Path, default=default_sdk)
    parser.add_argument('--serial', required=True)
    actions = parser.add_subparsers(dest='action', required=True)
    for action in ('run-fixture', 'plan-test-update', 'update-test'):
        sub = actions.add_parser(action)
        sub.add_argument('apk', type=Path)
        if action == 'run-fixture':
            sub.add_argument('--timeout', type=int, default=90)
            sub.add_argument('--verify-restart', action='store_true')
        if action == 'update-test':
            sub.add_argument('--approve', required=True)
    for action in ('plan-clean-test', 'clean-test', 'resume-clean-test'):
        sub = actions.add_parser(action)
        sub.add_argument('apk', type=Path)
        sub.add_argument('recovery', type=lambda value: Path(value).resolve())
        if action != 'plan-clean-test':
            sub.add_argument('--approve', required=True)
    actions.add_parser('verify-clean-data')
    reset = actions.add_parser('reset-fixture')
    reset.add_argument('operation', choices=('clear', 'uninstall'))
    reset.add_argument('package')
    reset.add_argument('--approve', required=True)
    args = parser.parse_args()
    try:
        workflow = Workflow(args.sdk, args.serial)
        match args.action:
            case 'run-fixture':
                workflow.run_fixture(args.apk, timeout_seconds=args.timeout, verify_restart=args.verify_restart)
            case 'plan-test-update':
                workflow.test_update(args.apk)
            case 'update-test':
                workflow.test_update(args.apk, args.approve)
            case 'plan-clean-test':
                approval = workflow.prepare_clean_test(args.apk, args.recovery)
                print(f'One-time clean installation approval: {approval}')
            case 'clean-test':
                workflow.replace_clean_test(args.apk, args.recovery, args.approve)
            case 'resume-clean-test':
                workflow.resume_clean_test(args.apk, args.recovery, args.approve)
            case 'verify-clean-data':
                workflow.verify_clean_device()
                workflow.recovery_snapshot(None, inspect=True)
                workflow.verify_no_account_files()
                print('Academic plan, tasks and monitored sources are empty. Account artifacts absent.')
            case 'reset-fixture':
                workflow.reset_fixture(args.operation, args.package, args.approve)
    except (SafetyError, OSError, subprocess.TimeoutExpired, sqlite3.Error) as error:
        message = str(error) if isinstance(error, SafetyError) else type(error).__name__
        parser.exit(1, f'Android workflow stopped: {message}\n')


if __name__ == '__main__':
    main()
