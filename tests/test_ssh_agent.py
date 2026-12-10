import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

AGENT = Path(__file__).resolve().parents[1] / 'Sweepward/Resources/SSHAgent.py'
spec = importlib.util.spec_from_file_location('agent', AGENT)
agent = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agent)


class SSHAgentTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='sweepward-fixture-')
        self.root = Path(os.path.realpath(self.temp.name))
        (self.root / 'keep.txt').write_text('keep this')
        (self.root / 'old').mkdir()
        (self.root / 'old/a.bin').write_bytes(b'x' * 8192)
        (self.root / 'old/quoted \' $() 雪\nname').write_text('literal filename')

    def tearDown(self):
        self.temp.cleanup()

    def run_agent(self, request):
        process = subprocess.run([sys.executable, str(AGENT)], input=json.dumps({'version': 1, **request}),
                                 text=True, capture_output=True, timeout=10)
        return process.returncode, [json.loads(line) for line in process.stdout.splitlines()]

    def scan(self):
        code, records = self.run_agent({'action': 'scan', 'root': str(self.root)})
        self.assertEqual(code, 0, records)
        entries = {e['path']: e for record in records if record['type'] == 'entries' for e in record['entries']}
        return records, entries

    def cleanup_request(self, records, entries, paths):
        return {'action': 'cleanup', 'confirm': 'permanently-delete-selected', 'root': str(self.root),
                'rootToken': records[0]['rootToken'], 'device': records[0]['device'],
                'selections': [{'path': p, 'snapshot': {key: e['token'] for key, e in entries.items()
                                                       if key == p or key.startswith(p + '/')}} for p in paths]}

    def test_activity_fields_are_explicit_and_cleanup_token_unchanged(self):
        records, entries = self.scan()
        self.assertEqual(records[0]['platform'], sys.platform)
        self.assertEqual(records[0]['home'], os.path.expanduser('~'))
        entry = entries['old/a.bin']
        metadata = os.stat(self.root / 'old/a.bin')
        self.assertEqual(entry['mtime_ns'], metadata.st_mtime_ns)
        self.assertEqual(entry['token'], agent.token(metadata))

    def test_scan_is_read_only_and_preserves_awkward_names(self):
        before = {str(p): p.read_bytes() for p in self.root.rglob('*') if p.is_file()}
        records, entries = self.scan()
        self.assertIn("old/quoted ' $() 雪\nname", entries)
        self.assertEqual(records[-1]['count'], 4)
        self.assertEqual(records[-1]['errors'], 0)
        self.assertEqual(before, {str(p): p.read_bytes() for p in self.root.rglob('*') if p.is_file()})

    def test_hardlinks_count_once_and_sparse_sizes_are_allocated(self):
        os.link(self.root / 'old/a.bin', self.root / 'linked.bin')
        with open(self.root / 'sparse.bin', 'wb') as f:
            f.truncate(8 * 1024 * 1024)
        records, entries = self.scan()
        self.assertEqual(entries['old/a.bin']['size'] + entries['linked.bin']['size'],
                         (self.root / 'old/a.bin').stat().st_blocks * 512)
        self.assertLess(entries['sparse.bin']['size'], entries['sparse.bin']['logicalSize'])
        self.assertEqual(records[-1]['bytes'], sum(e['size'] for e in entries.values()))

    def test_symlink_is_recorded_and_never_followed(self):
        (self.root / 'escape').symlink_to(self.root.parent, target_is_directory=True)
        records, entries = self.scan()
        self.assertEqual(entries['escape']['kind'], 'symlink')
        self.assertTrue(entries['escape']['excluded'])
        self.assertFalse(any(p.startswith('escape/') for p in entries))
        self.assertEqual(records[-1]['excluded'], 1)

    def test_cleanup_deletes_only_selected_fixture(self):
        records, entries = self.scan()
        code, receipts = self.run_agent(self.cleanup_request(records, entries, ['old']))
        self.assertEqual(code, 0, receipts)
        self.assertFalse((self.root / 'old').exists())
        self.assertEqual((self.root / 'keep.txt').read_text(), 'keep this')
        self.assertEqual(receipts[-1]['type'], 'cleanupDone')

    def test_changed_nested_file_blocks_cleanup_before_any_delete(self):
        records, entries = self.scan()
        (self.root / 'old/a.bin').write_bytes(b'changed')
        code, receipts = self.run_agent(self.cleanup_request(records, entries, ['old']))
        self.assertNotEqual(code, 0)
        self.assertEqual(receipts[-1]['type'], 'fatal')
        self.assertTrue((self.root / 'old/a.bin').exists())
        self.assertTrue((self.root / "old/quoted ' $() 雪\nname").exists())

    def test_renamed_or_replaced_root_is_rejected(self):
        records, entries = self.scan()
        request = self.cleanup_request(records, entries, ['old'])
        request['rootToken'] = 'wrong-root'
        code, _ = self.run_agent(request)
        self.assertNotEqual(code, 0)
        self.assertTrue((self.root / 'old/a.bin').exists())

    def test_ancestor_symlink_swap_cannot_escape(self):
        records, entries = self.scan()
        request = self.cleanup_request(records, entries, ['old/a.bin'])
        (self.root / 'old').rename(self.root / 'saved')
        (self.root / 'old').symlink_to(self.root / 'saved', target_is_directory=True)
        # Bypass only the root mtime gate to exercise descriptor-bound ancestor traversal.
        request['rootToken'] = agent.token(os.stat(self.root))
        code, _ = self.run_agent(request)
        self.assertNotEqual(code, 0)
        self.assertTrue((self.root / 'saved/a.bin').exists())

    def test_new_nested_file_blocks_cleanup(self):
        records, entries = self.scan()
        (self.root / 'old/new.txt').write_text('new')
        code, _ = self.run_agent(self.cleanup_request(records, entries, ['old']))
        self.assertNotEqual(code, 0)
        self.assertTrue((self.root / 'old/new.txt').exists())

    def test_missing_nested_file_blocks_cleanup(self):
        records, entries = self.scan()
        (self.root / 'old/a.bin').unlink()
        code, _ = self.run_agent(self.cleanup_request(records, entries, ['old']))
        self.assertNotEqual(code, 0)
        self.assertTrue((self.root / "old/quoted ' $() 雪\nname").exists())

    def test_unsafe_selections_are_rejected(self):
        records, entries = self.scan()
        for unsafe in ('', '..', '/etc', 'old/../keep.txt'):
            request = self.cleanup_request(records, entries, ['old'])
            request['selections'][0]['path'] = unsafe
            code, _ = self.run_agent(request)
            self.assertNotEqual(code, 0, unsafe)
        self.assertTrue((self.root / 'keep.txt').exists())

    def test_all_selections_validated_before_any_delete(self):
        records, entries = self.scan()
        request = self.cleanup_request(records, entries, ['keep.txt', 'old'])
        (self.root / 'old/a.bin').write_text('new contents')
        code, _ = self.run_agent(request)
        self.assertNotEqual(code, 0)
        self.assertTrue((self.root / 'keep.txt').exists())

    def test_confirmation_and_protocol_required(self):
        records, entries = self.scan()
        request = self.cleanup_request(records, entries, ['old'])
        request.pop('confirm')
        code, _ = self.run_agent(request)
        self.assertNotEqual(code, 0)
        self.assertTrue((self.root / 'old/a.bin').exists())
        code, _ = self.run_agent({'version': 2, 'action': 'scan', 'root': str(self.root)})
        self.assertNotEqual(code, 0)

    def test_permission_failure_is_a_coverage_gap(self):
        real_scandir = agent.os.scandir
        def fail(fd):
            if os.fstat(fd).st_ino == (self.root / 'old').stat().st_ino:
                raise PermissionError('fixture access denied')
            return real_scandir(fd)
        output = io.StringIO()
        with patch.object(agent.os, 'scandir', side_effect=fail), contextlib.redirect_stdout(output):
            agent.scan({'root': str(self.root)})
        records = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual(records[-1]['errors'], 1)
        self.assertTrue(any(r['type'] == 'warning' for r in records))

    def test_protected_system_and_account_roots(self):
        for path in ('/', '/etc', '/etc/ssh', '/home', '/home/someone', '/Users/someone',
                     '/usr/local', os.path.expanduser('~')):
            self.assertTrue(agent.protected(path), path)
        self.assertFalse(agent.protected(str(self.root / 'old')))


if __name__ == '__main__':
    unittest.main()
