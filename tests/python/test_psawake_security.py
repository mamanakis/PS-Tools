"""Offline fixtures for the Trivy report and shared Actions security gate."""

from pathlib import Path
import json
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'tools' / 'psawake_trivy_gate.py'
sys.path.insert(0, str(ROOT / 'tools'))
from psawake_trivy_gate import count_findings


class TrivyReportTests(unittest.TestCase):
    header = dict(SchemaVersion=2, ArtifactType='filesystem', ArtifactName='source')

    def test_clean_report_may_omit_empty_arrays(self):
        for extra in ({}, {'Results': []}, {'Results': [dict(Target='x.txt')]}):
            with self.subTest(extra=extra):
                self.assertEqual(count_findings(self.header | extra), 0)

    def test_count_across_targets(self):
        report = self.header | {'Results': [
            dict(Target='private-filename', Secrets=[{'Match': 'synthetic payload'}]),
            dict(Target='other-filename', Secrets=[{}, {}]),
        ]}
        self.assertEqual(count_findings(report), 3)
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / 'report.json'
            path.write_text(json.dumps(report), encoding='utf-8')
            result = subprocess.run([sys.executable, '-I', str(SCRIPT), 'count', str(path)], capture_output=True, text=True)
            self.assertEqual((result.returncode, result.stdout.strip(), result.stderr), (0, '3', ''))

    def test_reject_malformed_report_structures(self):
        for report in ({}, self.header | {'SchemaVersion': 3}, self.header | {'SchemaVersion': 2.0},
                       self.header | {'ArtifactType': 'repository'},
                       self.header | {'Results': None}, self.header | {'Results': [None]},
                       self.header | {'Results': [{'Target': 'x', 'Secrets': {}}]},
                       self.header | {'Results': [{'Target': 'x', 'Secrets': ['invalid']}]}):
            with self.subTest(report=report), self.assertRaises(ValueError):
                count_findings(report)

    def test_corrupt_report_diagnostic_is_redacted(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / 'sensitive-filename.json'
            header = json.dumps(self.header)[:-1]
            for malformed in ('{"malformed synthetic text', header + ', "Results": [NaN]}',
                              header + ', "Results": [null], "Results": []}'):
                with self.subTest(report=malformed):
                    path.write_text(malformed, encoding='utf-8')
                    result = subprocess.run([sys.executable, '-I', str(SCRIPT), 'count', str(path)],
                                            capture_output=True, text=True)
                    self.assertEqual((result.returncode, result.stdout), (1, ''))
                    self.assertEqual(result.stderr.strip(), 'Trivy report could not be summarized safely.')


@unittest.skipUnless(os.name == 'posix' and shutil.which('git'), 'Requires Git on a POSIX host')
class TrivyStageTests(unittest.TestCase):
    def test_stages_committed_bytes_not_archive_or_worktree(self):
        with tempfile.TemporaryDirectory() as work:
            repo = Path(work) / 'repo'
            repo.mkdir()

            def git(*args, **kwargs):
                return subprocess.run(['git', *args], cwd=repo, capture_output=True, check=True, **kwargs).stdout

            git('init', '-q')
            git('config', 'user.name', 'Offline Fixture')
            git('config', 'user.email', 'fixture@example.invalid')
            git('config', 'core.autocrlf', 'false')
            git('config', 'core.hooksPath', os.devnull)
            (repo / '.gitattributes').write_text('tracked.txt export-ignore\n', encoding='ascii')
            (repo / 'tracked.txt').write_bytes(b'Committed bytes\n')
            (repo / 'link').symlink_to('tracked.txt')
            git('add', '-A')
            git('commit', '-qm', 'Fixture')
            (repo / 'tracked.txt').write_bytes(b'Uncommitted bytes\n')
            (repo / 'untracked.txt').touch()
            dest = Path(work) / 'staged'
            run = subprocess.run([sys.executable, '-I', str(SCRIPT), 'stage', str(dest)], cwd=repo, capture_output=True, text=True)
            self.assertEqual((run.returncode, run.stdout, run.stderr), (0, '', ''))
            self.assertEqual(sorted(p.name for p in dest.iterdir()), ['.gitattributes', 'link', 'tracked.txt'])
            self.assertEqual((dest / 'tracked.txt').read_bytes(), b'Committed bytes\n')
            self.assertFalse((dest / 'link').is_symlink())
            self.assertEqual((dest / 'link').read_bytes(), b'tracked.txt')
            git('update-index', '--add', '--cacheinfo', f'160000,{git("rev-parse", "HEAD", text=True).strip()},other')
            git('commit', '-qm', 'Unsupported gitlink fixture')
            rejected = subprocess.run([sys.executable, '-I', str(SCRIPT), 'stage', str(dest.with_name('next'))],
                                      cwd=repo, capture_output=True, text=True)
            self.assertEqual((rejected.returncode, rejected.stdout), (1, ''))
            self.assertEqual(rejected.stderr.strip(), 'Could not stage committed source for Trivy.')


@unittest.skipUnless(os.name == 'posix' and shutil.which('bash'), 'Requires Bash on a POSIX host')
class SecurityGateTests(unittest.TestCase):
    def test_required_results_and_advisory_age(self):
        wf = ROOT / '.github/workflows/security.yml'
        summary_step = wf.read_text(encoding='utf-8').split('        run: |\n', 2)[1]
        shell = textwrap.dedent(summary_step.split('\n      - name:', 1)[0])
        good = dict(TRIVY_JOB='success', TRIVY='success', TRIVY_FINDINGS='0', ZIZMOR_JOB='success',
                    ZIZMOR='success', PINACT_JOB='success', PINACT='success', PINACT_AGE='success')
        cases = [({}, 0), ({'PINACT_AGE': 'failure'}, 0), ({'PINACT_AGE': ''}, 0),
                 ({'TRIVY_FINDINGS': '1'}, 1), ({'TRIVY_FINDINGS': ''}, 1)]
        for lane in ('TRIVY', 'ZIZMOR', 'PINACT'):
            for verdict in ('failure', 'cancelled', 'skipped', ''):
                cases.extend([({lane: verdict}, 1), ({lane + '_JOB': verdict}, 1)])
        with tempfile.TemporaryDirectory() as work:
            summary = Path(work) / 'summary'
            output = Path(work) / 'output'
            env = os.environ | good | dict(GITHUB_STEP_SUMMARY=str(summary), GITHUB_OUTPUT=str(output))
            for changes, expected in cases:
                with self.subTest(changes=changes):
                    summary.unlink(missing_ok=True)
                    output.unlink(missing_ok=True)
                    result = subprocess.run(['bash', '-s'], input=shell, env=env | changes, capture_output=True, text=True)
                    self.assertEqual(result.returncode, expected, result.stderr)
                    self.assertIn('Pinact minimum age | Advisory', summary.read_text(encoding='utf-8'))
                    if expected == 0:
                        self.assertEqual(output.read_text(encoding='ascii'), 'verified=true\n')
                    else:
                        self.assertFalse(output.exists())

    def test_ci_requires_security_verification_and_successful_fixtures(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        report = ci.split('      - name: Report required CI and security results\n', 1)[1]
        shell = textwrap.dedent(report.split('        run: |\n', 1)[1].split('\n      - name:', 1)[0])
        cases = [({}, 0), ({'SECURITY_VERIFIED': ''}, 1), ({'SECURITY': 'failure'}, 1)]
        cases.extend(({'SECURITY_FIXTURES': result}, 1) for result in ('failure', 'cancelled', 'skipped', ''))
        with tempfile.TemporaryDirectory() as work:
            summary = Path(work) / 'summary'
            env = os.environ | dict(LINT='success', PESTER='success', PACKAGE='success', ACCEPTANCE='success',
                                    SECURITY_FIXTURES='success', SECURITY='success', SECURITY_VERIFIED='true',
                                    GITHUB_STEP_SUMMARY=str(summary))
            for changes, expected in cases:
                with self.subTest(changes=changes):
                    summary.unlink(missing_ok=True)
                    run = subprocess.run(['bash', '-s'], input=shell, capture_output=True, text=True,
                                         env=env | changes)
                    self.assertEqual(run.returncode, expected, run.stderr)
                    fixture_result = changes.get('SECURITY_FIXTURES', 'success') or 'not reported'
                    self.assertIn(f'| Security regression fixtures (Ubuntu) | Required | {fixture_result} |',
                                  summary.read_text(encoding='utf-8'))
