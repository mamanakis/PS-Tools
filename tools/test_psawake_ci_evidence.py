"""Offline CI evidence and optional workflow helper contract tests."""

import copy
import hashlib
import io
import json
import locale
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch
import zipfile

import psawake_ci_evidence as ev


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.identity = dict(tree='a' * 40, leg='pwsh7', min_coverage=85, image_version='v1')
        self.tested = 'b' * 40
        self.tip = 'c' * 40
        self.artifact = dict(id=8, name=ev.artifact_name(self.identity), expired=False,
                             digest='sha256:unused', workflow_run={'id': 9})
        self.run = dict(id=9, status='completed', conclusion='success', event='pull_request',
                        path=ev.WORKFLOW + '@refs/pull/4/merge', repository={'id': 1},
                        head_repository={'id': 1}, actor={'login': 'maintainer'},
                        triggering_actor={'login': 'maintainer'}, head_sha=self.tip, run_attempt=2,
                        pull_requests=[{'base': {'ref': 'main', 'repo': {'id': 1}},
                                        'head': {'repo': {'id': 1}}}])
        self.commit = dict(sha=self.tested, tree={'sha': self.identity['tree']}, parents=[{'sha': self.tip}])
        self.job = dict(id=10, conclusion='success', name=ev.LEGS['pwsh7'][1],
                        steps=[{'name': ev.STEP, 'conclusion': 'success'}])
        self.api = Mock()
        self.api.get.side_effect = lambda path: {
            '/actions/artifacts?name=' + self.artifact['name'] + '&per_page=10': {'artifacts': [self.artifact]},
            '/actions/runs/9': self.run, f'/git/commits/{self.tested}': self.commit,
            '/actions/runs/9/attempts/2/jobs?per_page=100': {'jobs': [self.job]},
        }[path]
        self.receipt = dict(identity=copy.deepcopy(self.identity), fresh=True, tested_commit=self.tested,
                            run_id=9, run_attempt=2, coverage_percent=87.4)
        self.api.receipt.return_value = self.receipt

    def match(self):
        return ev.find_evidence(self.api, self.identity, 1, {'maintainer'}, 99)

    def test_exact_match_accepts_different_pr_tip_and_test_merge(self):
        self.assertEqual(self.match(), (9, 2, 10, 87.4))

    def test_fork_is_rejected_before_download(self):
        self.run['head_repository']['id'] = 18
        self.assertIsNone(self.match())
        self.api.receipt.assert_not_called()

    def test_untrusted_rerun_is_rejected(self):
        self.run['triggering_actor']['login'] = 'untrusted'
        self.assertIsNone(self.match())

    def test_receipt_from_wrong_attempt_or_reuse_is_rejected(self):
        self.receipt['run_attempt'] = 1
        self.assertIsNone(self.match())
        self.receipt.update(run_attempt=2, fresh=False)
        self.assertIsNone(self.match())

    def test_mismatched_image_or_tree_is_rejected(self):
        self.receipt['identity']['image_version'] = 'different'
        self.assertIsNone(self.match())
        self.receipt['identity'] = self.identity
        self.commit['tree']['sha'] = 'e' * 40
        self.assertIsNone(self.match())

    def test_skip_or_subthreshold_is_rejected(self):
        self.job['steps'][0]['conclusion'] = 'skipped'
        self.assertIsNone(self.match())
        self.job['steps'][0]['conclusion'] = 'success'
        self.receipt['coverage_percent'] = 84.9
        self.assertIsNone(self.match())

    def test_expired_and_unavailable_artifact_is_a_miss(self):
        self.artifact['expired'] = True
        self.assertIsNone(self.match())
        self.api.receipt.assert_not_called()
        self.artifact['expired'] = False
        self.api.receipt.side_effect = OSError('unavailable')
        self.assertIsNone(self.match())

    def test_archive_digest_and_layout(self):
        def create(name):
            output = io.BytesIO()
            with zipfile.ZipFile(output, 'w') as archive:
                archive.writestr(name, json.dumps(self.receipt))
            data = output.getvalue()
            return data, 'sha256:' + hashlib.sha256(data).hexdigest()

        data, digest = create('test-evidence.json')
        self.assertEqual(ev.decode_receipt(data, digest), self.receipt)
        with self.assertRaises(ValueError):
            ev.decode_receipt(data, 'sha256:wrong')
        with self.assertRaises(ValueError):
            ev.decode_receipt(*create('../test-evidence.json'))

    def test_opt_in_is_required_for_reuse_and_manual_never_reuses(self):
        environment = dict(GITHUB_EVENT_NAME='push', GITHUB_REF='refs/heads/main',
                           PSAWAKE_CI_TRUSTED_ACTORS='maintainer', GITHUB_REPOSITORY='owner/repo',
                           GITHUB_REPOSITORY_ID='1', GITHUB_RUN_ID='99', PSAWAKE_CI_REUSE='false')
        with patch.dict(os.environ, environment), patch.object(ev, 'GitHub'), \
                patch.object(ev, 'fingerprint', return_value=(self.identity, self.tested)), \
                patch.object(ev, 'find_evidence', return_value=(9, 2, 10, 87.4)) as find, \
                patch.object(ev, 'actions_line') as output:
            ev.probe('pwsh7')
            self.assertTrue(find.called)
            self.assertNotIn(('GITHUB_OUTPUT', 'reuse=true'), [c.args for c in output.call_args_list])
            os.environ['PSAWAKE_CI_REUSE'] = 'true'
            ev.probe('pwsh7')
            output.assert_called_with('GITHUB_OUTPUT', 'reuse=true')
            find.reset_mock()
            os.environ['GITHUB_EVENT_NAME'] = 'workflow_dispatch'
            ev.probe('pwsh7')
            find.assert_not_called()


@unittest.skipUnless(os.name == 'nt', 'Runs in the Windows CI lint job.')
class WorkflowHelperTests(unittest.TestCase):
    def test_plan_whatif_and_stale_index_on_both_engines(self):
        source = Path(__file__).with_name('Invoke-PSAwakeWorkflow.ps1')
        for engine in ('pwsh', 'powershell'):
            with self.subTest(engine=engine), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                tools = root / 'tools'
                tools.mkdir()
                script = tools / source.name
                shutil.copyfile(source, script)

                def git(*args):
                    return subprocess.check_output(['git', *args], cwd=root, text=True).strip()

                shell = shutil.which(engine)
                self.assertIsNotNone(shell)

                def call(command):
                    return subprocess.run([shell, '-NoProfile', '-NonInteractive', '-Command', command],
                                          cwd=root, encoding=locale.getpreferredencoding(False),
                                          errors='replace', capture_output=True, timeout=30)

                git('init', '-q', '-b', 'test-branch')
                git('config', 'user.name', 'Test')
                git('config', 'user.email', 'test@example.invalid')
                (root / 'tracked.txt').write_text('first\n', encoding='ascii')
                git('add', 'tracked.txt')
                git('commit', '-qm', 'First')
                sha = git('rev-parse', 'HEAD')
                (root / 'tracked.txt').write_text('second\n', encoding='ascii')
                (root / 'message.txt').write_text('Second\n', encoding='ascii')
                git('add', 'tracked.txt')
                plan = call('& ./tools/Invoke-PSAwakeWorkflow.ps1 | ConvertTo-Json -Compress')
                self.assertEqual(plan.returncode, 0, plan.stderr)
                plan_id = json.loads(plan.stdout)['PlanId']
                args = f' -Action Commit -PlanId {plan_id} -MessageFile message.txt'
                result = call('& ./tools/Invoke-PSAwakeWorkflow.ps1' + args + ' -WhatIf')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(git('rev-parse', 'HEAD'), sha)
                (root / 'tracked.txt').write_text('changed after review\n', encoding='ascii')
                git('add', 'tracked.txt')
                stale = call('& ./tools/Invoke-PSAwakeWorkflow.ps1' + args)
                self.assertNotEqual(stale.returncode, 0)
                self.assertIn('plan is stale', stale.stderr)
                self.assertEqual(git('rev-parse', 'HEAD'), sha)
                fresh = call('& ./tools/Invoke-PSAwakeWorkflow.ps1 | ConvertTo-Json -Compress')
                self.assertEqual(fresh.returncode, 0, fresh.stderr)
                new_id = json.loads(fresh.stdout)['PlanId']
                result = call('& ./tools/Invoke-PSAwakeWorkflow.ps1' + args.replace(plan_id, new_id))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotEqual(git('rev-parse', 'HEAD'), sha)
                self.assertEqual(git('log', '-1', '--format=%s'), 'Second')
                self.assertIn('?? message.txt', git('status', '--porcelain'))


if __name__ == '__main__':
    unittest.main()
