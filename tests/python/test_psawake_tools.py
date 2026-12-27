"""Offline tests for PSAwake contributor tooling.

Run ``python -B -m unittest discover -s tests/python`` from the checkout root.
Python-only cases use temporary fixtures and no network. Windows additionally
runs the PowerShell integration cases on both installed PowerShell editions.
"""

import copy
import hashlib
import io
import json
import locale
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError
import zipfile

REPO_ROOT = Path(__file__).resolve().parents[2]
TOOLS_DIR = REPO_ROOT / 'tools'
# Import the checkout's production modules, not copies or a site-installed module.
sys.path.insert(0, str(TOOLS_DIR))

import psawake_check_docs_links as links
import psawake_check_workflows as cw
import psawake_ci_evidence as ev


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.identity = dict(tree='a' * 40, leg='pwsh7', min_coverage=85, image_version='v1')
        self.tested = 'b' * 40
        self.artifact = dict(name=ev.artifact_name(self.identity))
        self.receipt = dict(identity=copy.deepcopy(self.identity), fresh=True, tested_commit=self.tested,
                            run_id=9, run_attempt=2, coverage_percent=87.4)

    def test_fingerprint_isolates_desktop_module_path_only(self):
        environment = dict(GITHUB_SHA=self.tested, ImageOS='win-image', ImageVersion='v1',
                           RUNNER_ARCH='X64', RUNNER_OS='Windows', PsModulePath='core-modules')
        for leg, edition, version, executable in (
            ('winps51', 'Desktop', '5.1.26100.1', 'powershell'),
            ('pwsh7', 'Core', '7.6.0', 'pwsh'),
        ):
            with self.subTest(leg=leg), patch.dict(os.environ, environment, clear=True):
                parent_env = dict(os.environ)
                child_output = json.dumps(dict(edition=edition, ps=version, pester='6.0.0', min_coverage=85))
                with (
                    patch.object(ev.platform, 'version', return_value='10.0.26100'),
                    patch.object(ev.subprocess, 'check_output', side_effect=[
                        self.identity['tree'] + '\n', self.tested + '\n', child_output,
                    ]) as check_output,
                ):
                    identity, commit = ev.fingerprint(leg)
                self.assertEqual(commit, self.tested)
                self.assertEqual((identity['leg'], identity['edition'], identity['ps']), (leg, edition, version))
                self.assertEqual(check_output.call_args.args[0][0], executable)
                child_env = check_output.call_args.kwargs.get('env')
                if leg == 'winps51':
                    self.assertEqual(child_env, {key: value for key, value in parent_env.items()
                                                 if key.upper() != 'PSMODULEPATH'})
                else:
                    self.assertIsNone(child_env)
                self.assertEqual(dict(os.environ), parent_env)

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
                           GITHUB_SERVER_URL='https://github.com', EVIDENCE_TOKEN='job-token',
                           PSAWAKE_CI_TRUSTED_ACTORS='maintainer', GITHUB_REPOSITORY='owner/repo',
                           GITHUB_REPOSITORY_ID='1', GITHUB_RUN_ID='99', PSAWAKE_CI_REUSE='false')
        with (patch.dict(os.environ, environment, clear=True), patch.object(ev, 'GitHub'),
              patch.object(ev, 'fingerprint', return_value=(self.identity, self.tested)),
              patch.object(ev, 'event_payload', return_value={}),
              patch.object(ev, 'find_evidence', return_value=(9, 2, 10, 87.4)) as find,
              patch.object(ev, 'actions_line') as output):
            ev.probe('pwsh7')
            find.assert_called_once()
            self.assertNotIn(('GITHUB_OUTPUT', 'reuse=true'), [c.args for c in output.call_args_list])
            self.assertTrue(any('Would reuse (recorder attestation)' in c.args[1]
                                and '/actions/runs/9/job/10' in c.args[1] for c in output.call_args_list))
            os.environ['PSAWAKE_CI_REUSE'] = 'true'
            output.reset_mock()
            ev.probe('pwsh7')
            self.assertEqual(output.call_args.args, ('GITHUB_OUTPUT', 'reuse=true'))
            for miss in (None, ev.Miss('no proof'), TimeoutError()):
                find.return_value = miss
                find.side_effect = miss if isinstance(miss, Exception) else None
                output.reset_mock()
                ev.probe('pwsh7')
                self.assertNotIn(('GITHUB_OUTPUT', 'reuse=true'), [c.args for c in output.call_args_list])
            find.reset_mock()
            for event, ref in [('workflow_dispatch', ev.BASE), ('pull_request', 'refs/pull/9/merge'),
                               ('merge_group', 'refs/heads/gh-readonly-queue/example'),
                               ('push', 'refs/heads/master')]:
                os.environ.update(GITHUB_EVENT_NAME=event, GITHUB_REF=ref)
                ev.probe('pwsh7')
            find.assert_not_called()

    def test_record_requires_this_steps_coverage(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # A stale receipt and coverage file are not evidence of a fresh Pester run.
            receipt = root / 'test-evidence.json'
            receipt.write_text('stale', encoding='ascii')
            (root / 'psawake-pester-coverage.txt').write_text('99', encoding='ascii')
            env = dict(EVIDENCE_ARTIFACT=self.artifact['name'], RUNNER_TEMP=tmp,
                       GITHUB_RUN_ID='99', GITHUB_RUN_ATTEMPT='2')
            with (patch.dict(os.environ, env, clear=True),
                  patch.object(ev, 'fingerprint', return_value=(self.identity, self.tested)),
                  patch.object(ev, 'actions_line') as output):
                with self.assertRaises(KeyError):
                    ev.record('pwsh7')
                self.assertEqual(receipt.read_text(encoding='ascii'), 'stale')
                output.assert_not_called()
                os.environ['COVERAGE_PERCENT'] = 'NaN'
                with self.assertRaises(ValueError):
                    ev.record('pwsh7')
                output.assert_not_called()
                os.environ['COVERAGE_PERCENT'] = '87.4'
                ev.record('pwsh7')
                output.assert_called_once_with('GITHUB_OUTPUT', 'ready=true')
                self.assertEqual(json.loads(receipt.read_text(encoding='utf-8'))['coverage_percent'], 87.4)


class AttestationTests(unittest.TestCase):
    def setUp(self):
        self.revision, self.head, self.tested, self.tree, self.merge = ('a'*40, 'b'*40, 'c'*40, 'd'*40, 'e'*40)
        self.repo = 313
        self.run = self.make_run(51, 2, 10, ev.WORKFLOW, 'pull_request', self.head)
        self.pull = dict(number=9, state='closed', merged=True, merge_commit_sha=self.merge,
                         merged_at='2026-12-26T12:05:00Z',
                         head={'sha': self.head, 'repo': {'id': self.repo}},
                         base={'ref': 'main', 'sha': self.revision, 'repo': {'id': self.repo}})
        self.push = dict(before=self.revision, after=self.merge, ref=ev.BASE, repository={'id': self.repo},
                         forced=False, created=False, deleted=False)
        self.identity = dict(schema=1, tree=self.tree, leg='pwsh7', edition='Core', ps='7.6.0',
                             pester='6.3.0', min_coverage=85, image='win', image_version='v1',
                             os='Windows', windows='winbuild', architecture='X64')
        self.receipt = dict(identity=copy.deepcopy(self.identity), tested_commit=self.tested, fresh=True,
                            coverage_percent=100.0, run_id=51, run_attempt=2)
        self.raw = self.zipped(self.receipt)
        self.digest = 'sha256:' + hashlib.sha256(self.raw).hexdigest()
        self.artifact = dict(id=71, name=ev.artifact_name(self.identity), expired=False, digest=self.digest,
                             workflow_run={'id': 51, 'repository_id': self.repo,
                                           'head_repository_id': self.repo, 'head_sha': self.head})
        self.job = {'id': 81}
        self.actors = {'actor': 'reviewer', 'triggering_actor': 'reviewer'}
        self.publisher = dict(run_id=61, attempt=1, reviewed_sha=self.revision,
                              observed_at='2026-12-26T12:03:00+00:00')
        self.pubrun = self.make_run(61, 1, 11, ev.RECORDER, 'workflow_run', self.revision)
        self.pubjob = dict(id=91, name='Sign recorded evidence', run_id=61,
                           status='completed', conclusion='success', started_at='2026-12-26T12:02:00Z',
                           completed_at='2026-12-26T12:04:00Z', steps=[
                               dict(name=x, status='completed', conclusion='success')
                               for x in [ev.CAPTURE, ev.SIGN['pwsh7']]])
        self.api = Mock()
        self.api.zip_bytes.return_value = self.raw
        self.paths = {
            '/pulls/9': self.pull,
            '/git/commits/'+self.tested: dict(sha=self.tested, tree={'sha': self.tree},
                                             parents=[{'sha': x} for x in (self.revision, self.head)]),
            '/actions/workflows/pester-evidence.yml': {'id': 11, 'path': ev.RECORDER},
            '/actions/runs/61': self.pubrun,
            '/actions/runs/61/attempts/1': self.pubrun,
            '/actions/runs/61/attempts/1/jobs?per_page=100': {'total_count': 1, 'jobs': [self.pubjob]},
            '/actions/runs/51': self.run,
            '/actions/runs/51/attempts/2': copy.deepcopy(self.run),
            '/actions/artifacts/71': copy.deepcopy(self.artifact),
        }
        self.api.get.side_effect = self.paths.__getitem__
        self.claim = ev.payload(self.repo, self.pull, self.run, self.actors,
                               self.artifact, self.receipt, self.job, self.publisher, self.revision)

    @staticmethod
    def zipped(value):
        data = io.BytesIO()
        with zipfile.ZipFile(data, 'w') as z:
            z.writestr('test-evidence.json', json.dumps(value))
        return data.getvalue()

    def make_run(self, run, attempt, wid, path, event, sha):
        return dict(id=run, run_attempt=attempt, workflow_id=wid, path=path, event=event,
                    head_sha=sha, head_branch='main', repository={'id': self.repo},
                    head_repository={'id': self.repo}, status='completed', conclusion='success',
                    pull_requests=[], actor={'login': 'reviewer'}, triggering_actor={'login': 'reviewer'})

    def claim_check(self, claim=None):
        return ev.validate_claim(self.api, self.claim if claim is None else claim, self.artifact,
                                self.receipt, self.run, self.actors, self.job, self.repo,
                                self.revision, self.push, self.identity)

    def test_verified_values_accepted_without_live_array(self):
        self.assertEqual(self.claim_check(), self.publisher)
        self.assertEqual(self.run['pull_requests'], [])  # fixture only

    def test_signed_coverage_number_spelling_does_not_change_claim(self):
        # The receipt contains 100.0, but the signed JSON can encode it as 100.
        signed = json.loads(json.dumps(dict(self.claim, coverage_percent=100)))
        self.assertIs(type(self.receipt['coverage_percent']), float)
        self.assertIs(type(signed['coverage_percent']), int)
        self.assertEqual(self.claim_check(signed), self.publisher)
        self.assertIs(type(signed['coverage_percent']), int)  # No in-place rewrite.

    def test_wrong_or_invalid_claimed_coverage_is_rejected(self):
        for coverage in (99.999, 85, 84.99, 101, '100', True, None, float('nan'), float('inf')):
            with self.subTest(coverage=coverage), self.assertRaisesRegex(ev.Miss, 'predicate coverage differs'):
                self.claim_check(dict(self.claim, coverage_percent=coverage))
        missing = dict(self.claim)
        del missing['coverage_percent']
        with self.assertRaisesRegex(ev.Miss, 'predicate coverage differs'):
            self.claim_check(missing)

    def test_coverage_normalization_keeps_other_numbers_type_strict(self):
        for field in ('schema', 'source_run_id', 'source_attempt', 'receipt_artifact_id', 'repository_id'):
            with self.subTest(field=field), self.assertRaisesRegex(ev.Miss, 'predicate differs'):
                self.claim_check(dict(self.claim, coverage_percent=100, **{field: float(self.claim[field])}))

    def test_wrong_predicate_values_rejected(self):
        for field, wrong in {'repository_id': 999, 'head_repository_id': 999, 'base_repository_id': 999,
                             'target_ref': 'refs/heads/other', 'source_run_id': 50, 'source_attempt': 1,
                             'base_sha': 'f'*40, 'source_job_id': 82, 'receipt_artifact_id': 72, 'tested_commit': 'f'*40,
                             'tested_tree': 'f'*40, 'source_head_sha': 'f'*40, 'schema': True,
                             'receipt_zip_digest': 'sha256:'+'c'*64, 'pr_number': True}.items():
            with self.subTest(field=field), self.assertRaises(ev.Miss):
                self.claim_check(dict(self.claim, **{field: wrong}))

    def test_toolchain_mismatch_rejected(self):
        for k, v in [('tree', 'f'*40), ('image_version', 'v2'), ('pester', '6.0.0'), ('ps', '7.7.0')]:
            with self.subTest(k=k), self.assertRaisesRegex(ev.Miss, 'tree/toolchain'):
                self.claim_check(dict(self.claim, identity=dict(self.identity, **{k: v})))

    def test_tree_mismatch_from_actual_commit_rejected(self):
        self.paths['/git/commits/'+self.tested]['tree']['sha'] = 'f'*40
        with self.assertRaisesRegex(ev.Miss, 'tree mismatch'):
            self.claim_check()

    def test_unresolvable_commit_is_separate_miss(self):
        self.api.get.side_effect = HTTPError(None, 404, 'Gone', None, None)
        with self.assertRaisesRegex(ev.Miss, 'original tested commit no longer resolves'):
            ev.resolve_tested(self.api, self.receipt)

    def test_wrong_push_or_pr_target_rejected(self):
        self.push['after'] = 'f'*40
        with self.assertRaisesRegex(ev.Miss, 'exact PR merge'):
            self.claim_check()
        self.push['after'] = self.merge
        self.pull['base']['ref'] = 'other'
        with self.assertRaisesRegex(ev.Miss, 'target'):
            self.claim_check()

    def test_recorder_missed_window_is_separate(self):
        self.pubjob['completed_at'] = '2026-12-26T12:06:00Z'
        with self.assertRaisesRegex(ev.Miss, 'pre-merge window'):
            self.claim_check()
        with self.assertRaisesRegex(ev.Miss, 'pre-merge window'):
            ev.associated_pr(self.api, self.run, self.run, self.repo, self.revision)

    def test_pr_open_snapshot_rejects_closed_even_with_association(self):
        refs = {'number': 9, 'head': self.pull['head'], 'base': self.pull['base']}
        self.run['pull_requests'] = [refs]
        with self.assertRaisesRegex(ev.Miss, 'no longer open'):
            ev.associated_pr(self.api, self.run, self.run, self.repo, self.revision)
        self.pull.update(state='open', merged=False)
        self.pull['base']['sha'] = self.revision
        self.assertEqual(ev.associated_pr(self.api, self.run, self.run, self.repo, self.revision), self.pull)

    def test_stale_epoch_and_wrong_repo_or_workflow(self):
        path = '/actions/runs/51/attempts/2'
        original = self.paths[path]
        for key, value in [('run_attempt', 1), ('id', 50), ('workflow_id', 11), ('repository', {'id': 3}),
                           ('event', 'push'), ('conclusion', 'failure')]:
            with self.subTest(key=key), self.assertRaises(ev.Miss):
                self.paths[path] = dict(original, **{key: value})
                ev.exact_run(self.api, 51, 2, 10, ev.WORKFLOW, 'pull_request', self.repo)
        self.paths[path] = original
        self.run['run_attempt'] = 3
        with self.assertRaises(ev.Miss):
            ev.exact_run(self.api, 51, 2, 10, ev.WORKFLOW, 'pull_request', self.repo)

    def test_both_source_actors_required(self):
        for key in ('actor', 'triggering_actor'):
            with self.subTest(key=key), self.assertRaisesRegex(ev.Miss, 'untrusted'):
                ev.source_actors(dict(self.run, **{key: {'login': 'unapproved'}}), {'reviewer'})

    def test_encoded_receipt_must_have_exact_zip_digest_and_attempt(self):
        self.assertEqual(ev.checked_receipt(self.artifact, self.raw, self.run, 'pwsh7', self.identity), self.receipt)
        json_digest = 'sha256:' + hashlib.sha256(json.dumps(self.receipt).encode()).hexdigest()
        with self.assertRaisesRegex(ValueError, 'digest mismatch'):
            ev.checked_receipt(dict(self.artifact, digest=json_digest), self.raw, self.run)
        with self.assertRaisesRegex(ev.Miss, 'wrong receipt run, attempt'):
            ev.checked_receipt(self.artifact, self.raw, dict(self.run, run_attempt=1))
        actual = self.paths['/actions/artifacts/71']
        actual['workflow_run']['id'] = 99
        with self.assertRaisesRegex(ev.Miss, 'owner'):
            ev.artifact_zip(self.api, self.artifact, self.run, self.repo)
        self.api.zip_bytes.assert_not_called()

    def test_pester_step_cannot_be_skipped(self):
        j = copy.deepcopy(self.pubjob)
        j.update(run_id=51, name=ev.LEGS['pwsh7'][1])
        j['steps'] = [{'name': ev.STEP, 'status': 'completed', 'conclusion': 'skipped'}]
        self.paths['/actions/runs/51/attempts/2/jobs?per_page=100'] = {'total_count': 1, 'jobs': [j]}
        with self.assertRaisesRegex(ev.Miss, 'fresh job'):
            ev.source_jobs(self.api, self.run)

    def test_cli_contract_uses_exact_bytes_and_restricts_signer(self):
        def cli(cmd, **kwargs):
            self.assertEqual(Path(cmd[3]).read_bytes(), self.raw)
            for option, value in {'--signer-workflow': f'owner/PS-Tools/{ev.RECORDER}',
                                  '--signer-digest': self.revision, '--source-digest': self.revision,
                                  '--source-ref': ev.BASE, '--predicate-type': ev.PREDICATE,
                                  '--repo': 'owner/PS-Tools', '--format': 'json'}.items():
                self.assertEqual(cmd[cmd.index(option)+1], value)
            self.assertIn('--deny-self-hosted-runners', cmd)
            self.assertEqual(kwargs['env']['GH_TOKEN'], 'read-token')
            statement = {'predicateType': ev.PREDICATE, 'predicate': self.claim,
                         'subject': [{'digest': {'sha256': self.digest[7:]}}]}
            return subprocess.CompletedProcess(cmd, 0, json.dumps([{'verificationResult': {'statement': statement}}]).encode())
        with patch.object(ev.subprocess, 'run', side_effect=cli):
            self.assertEqual(ev.verify_attestation('owner/PS-Tools', self.revision, self.raw, self.digest, 'read-token'), self.claim)

    def test_missing_bad_or_untrusted_signature_never_uses_stdout_on_failure(self):
        for reason in ('wrong workflow', 'wrong revision', 'no attestation', 'bad signature'):
            with self.subTest(reason=reason), patch.object(ev.subprocess, 'run', return_value=
                    subprocess.CompletedProcess([], 1, json.dumps(self.claim).encode(), reason.encode())):
                with self.assertRaisesRegex(ev.Miss, 'untrusted'):
                    ev.verify_attestation('owner/PS-Tools', self.revision, self.raw, self.digest, 'read-token')
        with patch.object(ev.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, b'[]')):
            with self.assertRaisesRegex(ev.Miss, 'missing'):
                ev.verify_attestation('owner/PS-Tools', self.revision, self.raw, self.digest, 'read-token')

    def install_source_fixtures(self):
        """Two fresh production-named jobs and receipts from the same attempt."""
        self.paths['/actions/workflows/ci.yml'] = {'id': 10, 'path': ev.WORKFLOW}
        self.paths['/actions/runs/51/attempts/2/jobs?per_page=100'] = {
            'total_count': 2, 'jobs': [
                dict(id=81 + index, name=name, run_id=51, status='completed', conclusion='success',
                     steps=[dict(name=x, status='completed', conclusion='success') for x in
                            [ev.STEP, ev.REPORT, 'Record fresh Pester evidence', ev.RECEIPT]])
                for index, (_, name) in enumerate(ev.LEGS.values())]}
        desktop_identity = dict(self.identity, leg='winps51', edition='Desktop', ps='5.1.26100.1')
        desktop_raw = self.zipped(dict(self.receipt, identity=desktop_identity))
        desktop_artifact = dict(self.artifact, id=72, name=ev.artifact_name(desktop_identity),
                                digest='sha256:' + hashlib.sha256(desktop_raw).hexdigest())
        self.paths['/actions/artifacts/72'] = desktop_artifact
        self.paths['/actions/runs/51/artifacts?per_page=100'] = {
            'total_count': 2, 'artifacts': [self.artifact, desktop_artifact]}
        self.paths[f'/actions/artifacts?per_page=10&name={self.artifact["name"]}'] = {
            'total_count': 1, 'artifacts': [self.artifact]}
        self.api.zip_bytes.side_effect = lambda aid, digest: {71: self.raw, 72: desktop_raw}[aid]
        return desktop_raw

    def test_publish_captures_both_original_zips_at_event_base(self):
        desktop_raw = self.install_source_fixtures()
        self.pull.update(state='open', merged=False, merge_commit_sha=self.tested)
        refs = {'number': 9, 'head': self.pull['head'], 'base': self.pull['base']}
        self.run['pull_requests'] = [refs]
        self.paths['/actions/runs/51/attempts/2']['pull_requests'] = [refs]
        with tempfile.TemporaryDirectory() as directory:
            env = dict(GITHUB_EVENT_NAME='workflow_run', GITHUB_REF=ev.BASE, GITHUB_SHA=self.revision,
                       GITHUB_SERVER_URL='https://github.com', GITHUB_REPOSITORY='owner/PS-Tools',
                       GITHUB_REPOSITORY_ID=str(self.repo), GITHUB_RUN_ID='61', GITHUB_RUN_ATTEMPT='1',
                       RUNNER_TEMP=directory, EVIDENCE_TOKEN='token', PSAWAKE_CI_TRUSTED_ACTORS='reviewer')
            event = dict(action='completed', repository={'id': self.repo}, workflow_run=self.run)
            output = Path(directory) / 'psawake-pester-proof'
            with (patch.dict(os.environ, env, clear=True), patch.object(ev, 'GitHub', return_value=self.api),
                  patch.object(ev, 'event_payload', return_value=event), patch.object(ev, 'actions_line') as emit,
                  patch.object(ev.subprocess, 'check_output', return_value=self.revision + '\n')):
                ev.main(['publish'])
                self.assertEqual(emit.call_args.args, ('GITHUB_OUTPUT', 'ready=true'))
                for leg, raw, job, artifact in [('pwsh7', self.raw, 81, 71), ('winps51', desktop_raw, 82, 72)]:
                    files = output / leg
                    self.assertEqual((files / 'receipt.zip').read_bytes(), raw)
                    proof = json.loads((files / 'proof.json').read_bytes())
                    self.assertEqual(proof['base_sha'], self.revision)
                    self.assertEqual(proof['source_attempt'], 2)
                    self.assertEqual(proof['source_job_id'], job)
                    self.assertEqual(proof['receipt_artifact_id'], artifact)
                    self.assertEqual(proof['receipt_zip_digest'], 'sha256:' + hashlib.sha256(raw).hexdigest())
                self.pull['state'] = 'closed'
                emit.reset_mock()
                ev.main(['publish'])
                emit.assert_not_called()

    def test_main_lookup_finds_signed_match_but_never_uses_a_live_array_as_fallback(self):
        self.install_source_fixtures()
        args = (self.api, self.identity, self.repo, {'reviewer'}, 200, 'owner/PS-Tools',
                self.push, self.merge, 'read-token')
        # A closed PR's base field can reflect a later tip, not the tested base.
        self.pull['base']['sha'] = 'f' * 40
        with patch.object(ev, 'verify_attestation', return_value=self.claim) as verify:
            self.assertEqual(ev.find_evidence(*args), (51, 2, 81, 100.0))
            verify.assert_called_once_with('owner/PS-Tools', self.revision, self.raw, self.digest, 'read-token')
        self.run['pull_requests'] = [{'number': 9, 'head': self.pull['head'], 'base': self.pull['base']}]
        with patch.object(ev, 'verify_attestation', side_effect=ev.Miss('no signature')):
            self.assertIsNone(ev.find_evidence(*args))
        with patch.object(ev, 'verify_attestation', return_value=self.claim):
            self.push['before'] = '1' * 40
            self.assertIsNone(ev.find_evidence(*args))
        for flag in ('forced', 'created', 'deleted'):
            with self.subTest(flag=flag), self.assertRaisesRegex(ev.Miss, 'not a normal push'):
                ev.push_base(dict(self.push, **{flag: True}), self.merge, self.repo)

    def test_recorder_run_revision_and_signing_step_are_required(self):
        self.pubrun['head_sha'] = 'f' * 40
        with self.assertRaisesRegex(ev.Miss, 'untrusted recorder branch or revision'):
            self.claim_check()
        self.pubrun['head_sha'] = self.revision
        self.pubjob['steps'][1]['conclusion'] = 'skipped'
        with self.assertRaisesRegex(ev.Miss, 'required step did not pass'):
            self.claim_check()


class DocsLinkTests(unittest.TestCase):
    def test_package_links_use_real_targets_and_anchors(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'guide.md').write_text('# Heading # with closing marks ###\n# Heading # with closing marks\n',
                                          encoding='utf-8')
            (root / 'README.md').write_text(
                '[heading](guide.md#heading--with-closing-marks)\n'
                '[duplicate](guide.md#heading--with-closing-marks-1)\n'
                '```md\n```not-a-closing-fence\n[example](not-real.md)\n```\n'
                '[missing](guide.md#missing)\n[wrong case](Guide.md)\n',
                encoding='utf-8',
            )
            self.assertEqual(links.check(root, package=True), [
                'README.md:7: missing heading guide.md#missing',
                'README.md:8: missing local target Guide.md',
            ])

    def test_missing_or_undecodable_markdown_is_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'bad.md').write_bytes(b'\xff')
            with patch.object(links.subprocess, 'check_output', return_value=b'gone.md\0bad.md\0'):
                errors = links.check(root)
            self.assertEqual(len(errors), 2)
            self.assertTrue(errors[0].startswith('bad.md: cannot read Markdown'))
            self.assertTrue(errors[1].startswith('gone.md: cannot read Markdown'))


def _engine_env(engine, **extra):
    env = {key: value for key, value in os.environ.items()
           if engine != 'powershell' or key.upper() != 'PSMODULEPATH'}
    env.update(extra)
    return env


@unittest.skipUnless(os.name == 'nt', 'Runs in the Windows CI lint job.')
class StagedWorkflowTests(unittest.TestCase):
    def test_yaml_paths_and_partial_staging_on_both_engines(self):
        for engine in ('pwsh', 'powershell'):
            with self.subTest(engine=engine), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                tools = root / 'tools'
                tools.mkdir()
                checker = TOOLS_DIR / 'Test-PSAwakeStagedFormatting.ps1'
                shutil.copyfile(Path(cw.__file__), tools / Path(cw.__file__).name)
                (root / 'PSAwake.BuildSettings.psd1').write_text('@{ Targets = @() }', encoding='ascii')
                wf_dir = root / '.github' / 'workflows'
                wf_dir.mkdir(parents=True)

                def git(*args):
                    return subprocess.check_output(['git', *args], cwd=root)

                shell = shutil.which(engine)
                self.assertIsNotNone(shell)
                env = _engine_env(engine, PATH=str(Path(sys.executable).parent) + os.pathsep + os.environ['PATH'])

                def run_checker():
                    return subprocess.run(
                        [shell, '-NoProfile', '-NonInteractive', '-File', str(checker), '-RepositoryPath', str(root)],
                        cwd=root, env=env, capture_output=True, timeout=30,
                    )

                git('init', '-q')
                valid = b'jobs:\n  build:\n    env:\n      TAG: ${{ matrix.tag }}\n'
                invalid = valid.replace(b'matrix', b'marix')
                workflow = wf_dir / 'build.yml'
                workflow.write_bytes(valid)
                git('-c', 'core.autocrlf=false', 'add', '--', '.')
                workflow.write_bytes(invalid)
                result = run_checker()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(workflow.read_bytes(), invalid)
                renamed = workflow.with_suffix('.yaml')
                git('mv', '.github/workflows/build.yml', '.github/workflows/build.yaml')
                git('-c', 'core.autocrlf=false', 'add', '--', '.github/workflows/build.yaml')
                renamed.write_bytes(valid)
                index = (root / '.git' / 'index').read_bytes()
                result = run_checker()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(b'marix', result.stderr)
                self.assertEqual(renamed.read_bytes(), valid)
                self.assertEqual((root / '.git' / 'index').read_bytes(), index)


@unittest.skipUnless(os.name == 'nt', 'Runs in the Windows CI lint job.')
class WorkflowHelperTests(unittest.TestCase):
    def test_plan_whatif_and_stale_index_on_both_engines(self):
        source = TOOLS_DIR / 'Invoke-PSAwakeWorkflow.ps1'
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
                env = _engine_env(engine)

                def call(command):
                    return subprocess.run([shell, '-NoProfile', '-NonInteractive', '-Command', command],
                                          cwd=root, env=env, encoding=locale.getpreferredencoding(False),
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


@unittest.skipUnless(os.name == 'nt', 'Run in the Windows CI lint job on both engines.')
class AidedWorkflowTests(unittest.TestCase):
    def test_reviewed_metadata_and_github_writes(self):
        source = TOOLS_DIR / 'Invoke-PSAwakeWorkflow.ps1'
        pr_template = REPO_ROOT / '.github' / 'pull_request_template.md'
        for engine in ('pwsh', 'powershell'):
            with self.subTest(engine=engine), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                checkout = root / 'checkout'
                checkout.mkdir()
                tools = checkout / 'tools'
                tools.mkdir()
                shutil.copyfile(source, tools / source.name)
                gh_dir = checkout / '.github'
                gh_dir.mkdir()
                shutil.copyfile(pr_template, gh_dir / pr_template.name)
                manifest = checkout / 'PSAwake.psd1'
                manifest.write_bytes(b"@{\r\n    ModuleVersion = '2.5.0'\r\n    ReleaseNotes = 'Old'\r\n}\r\n")
                changelog = checkout / 'CHANGELOG.md'
                changelog.write_bytes(b'# Changelog\n\n## [Unreleased]\n\n### Added\n- New thing.\n\n'
                                      b'## [2.5.0] - 2026-01-01\n\n- Old thing.\n\n'
                                      b'[Unreleased]: https://github.com/owner/repo/compare/v2.5.0...HEAD\n')

                def git(*args):
                    return subprocess.check_output(['git', *args], cwd=checkout, text=True).strip()

                git('init', '-q', '-b', 'test-branch')
                git('config', 'user.name', 'Test')
                git('config', 'user.email', 'test@example.invalid')
                git('config', 'core.autocrlf', 'false')
                git('add', '--', '.')
                git('commit', '-qm', 'Fixture')
                sha = git('rev-parse', 'HEAD')
                shim = root / 'gh.cmd'
                fixture = root / 'fake_gh.py'
                fixture.write_text('''import json, os, sys
from pathlib import Path
parts = sys.argv[1:]
endpoint = parts[-1]
head = os.environ['GUIDE_HEAD']
log = Path('..') / 'posts.jsonl'
if '--method' in parts:
    body = json.loads(Path(parts[parts.index('--input') + 1]).read_text(encoding='utf-8'))
    with log.open('a', encoding='utf-8') as stream:
        print(json.dumps(body), file=stream)
    print(json.dumps(dict(number=33, html_url='https://github.com/owner/repo/issues/33', head={'sha': head})))
elif endpoint.startswith('search/issues?'):
    print(json.dumps(dict(incomplete_results=False, items=[])))
elif '/git/ref/heads/' in endpoint:
    print(json.dumps(dict(object={'sha': head})))
elif '/issues?' in endpoint:
    posted = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
    print(json.dumps([dict(item, number=33, html_url='https://github.com/owner/repo/issues/33') for item in posted if 'labels' in item]))
elif '/issues/33' in endpoint:
    print('{"number": 33}')
elif '/issues/34' in endpoint:
    print('{"number": 34}')
elif '/issues/35' in endpoint:
    print('{"number": 35, "pull_request": {}}')
elif '/pulls?' in endpoint:
    print('[]')
else:
    raise SystemExit(2)
''', encoding='ascii')
                shim.write_bytes(b'@echo off\r\nexit /b 111\r\n')
                shell = shutil.which(engine)
                self.assertIsNotNone(shell)
                env = _engine_env(engine, PATH=str(root) + os.pathsep + os.environ['PATH'], GUIDE_HEAD=sha,
                                  GUIDE_PYTHON=sys.executable, GUIDE_FIXTURE=str(fixture))
                self.assertEqual(Path(shutil.which('gh', path=env['PATH'])), shim)

                def call(arguments, expect_success=True):
                    function = 'function gh { & $env:GUIDE_PYTHON $env:GUIDE_FIXTURE @args }; '
                    command = function + '& ./tools/Invoke-PSAwakeWorkflow.ps1 ' + arguments + ' | ConvertTo-Json -Compress -Depth 12'
                    out = subprocess.run([shell, '-NoProfile', '-NonInteractive', '-Command', command],
                                         cwd=checkout, env=env, encoding=locale.getpreferredencoding(False),
                                         errors='replace', capture_output=True, timeout=40)
                    if expect_success:
                        self.assertEqual(out.returncode, 0, out.stderr)
                        return json.loads(out.stdout) if out.stdout.strip() else None
                    self.assertNotEqual(out.returncode, 0, out.stdout)
                    return out.stderr

                self.assertEqual(call('-Action Guide -WhatIf')['Head'], sha)
                meta = "-Action PrepareRelease -Version '2.5.1' -ReleaseDate '2026-02-01' -ReleaseNotes 'A reviewed change'"
                self.assertEqual(git('status', '--porcelain'), '')
                draft = call(meta + ' -Preview')
                self.assertEqual(draft['Version'], '2.5.1')
                self.assertEqual(git('status', '--porcelain'), '')
                code = draft['ApprovalHash']
                self.assertIn('stale', call(meta.replace('reviewed', 'different') + f' -ApprovalHash {code}', False))
                call(meta + f' -ApprovalHash {code}')
                self.assertIn(b"ModuleVersion = '2.5.1'\r\n", manifest.read_bytes())
                self.assertIn(b'## [Unreleased]\n\n## [2.5.1] - 2026-02-01\n\n### Added\n- New thing.', changelog.read_bytes())
                self.assertIn(b'/compare/v2.5.0...v2.5.1', changelog.read_bytes())
                self.assertEqual(git('diff', '--cached', '--name-only'), '')

                issue_file = root / 'issue.md'
                issue_file.write_text('## Problem / Use Case\n\nRepeat steps.\n\n## Proposed Solution\n\nGuide the workflow.\n\n'
                                      '## Alternatives Considered\n\nKeep manual steps.\n', encoding='ascii')
                issue = "-Action OpenIssue -Repository owner/repo -Title 'Guide workflow' -IssueBodyFile ../issue.md"
                call("-Action FindIssues -Repository owner/repo -Query 'guide'")
                draft = call(issue + ' -Preview')
                self.assertEqual(draft['Title'], '[Feature]: Guide workflow')
                posts = root / 'posts.jsonl'
                self.assertFalse(posts.exists())
                self.assertIn('stale', call(issue, False))
                code = draft['ApprovalHash']
                self.assertEqual(call(issue + f' -ApprovalHash {code}')['Number'], 33)
                self.assertEqual(call(issue + f' -ApprovalHash {code}')['Action'], 'ExistingIssue')
                self.assertEqual(len(posts.read_text().splitlines()), 1)
                (root / 'summary.md').write_text('Explain guided issue to PR.', encoding='ascii')
                pr = (f'-Action OpenDraftPR -Repository owner/repo -ExpectedHead {sha} -ExpectedBranch test-branch '
                      "-IssueNumber 33 -Title 'Guide workflow' -SummaryFile ../summary.md")
                self.assertIn('stale', call(pr, False))
                self.assertEqual(len(posts.read_text().splitlines()), 1)
                multi_pr = (f'-Action OpenDraftPR -Repository owner/repo -ExpectedHead {sha} -ExpectedBranch test-branch '
                            "-IssueNumber 33,34,33 -IssueRelation Resolves -Title 'Guide workflow' -SummaryFile ../summary.md")
                multi_draft = call(multi_pr + ' -Preview')
                self.assertIn('\nResolves #33, Resolves #34\n', multi_draft['Body'])
                bad_pr = (f'-Action OpenDraftPR -Repository owner/repo -ExpectedHead {sha} -ExpectedBranch test-branch '
                          "-IssueNumber 33,35 -IssueRelation Closes -Title 'Guide workflow' -SummaryFile ../summary.md")
                self.assertIn('not an issue', call(bad_pr + ' -Preview', False))
                draft = call(pr + ' -Preview')
                self.assertIn('Refs #33', draft['Body'])
                self.assertTrue(draft['Draft'])
                code = draft['ApprovalHash']
                (root / 'summary.md').write_text('Changed without approval.', encoding='ascii')
                self.assertIn('stale', call(pr + f' -ApprovalHash {code}', False))
                self.assertEqual(len(posts.read_text().splitlines()), 1)
                (root / 'summary.md').write_text('Explain guided issue to PR.', encoding='ascii')
                call(pr + f' -ApprovalHash {code}')
                posted = json.loads(posts.read_text().splitlines()[-1])
                self.assertEqual(posted['body'], draft['Body'])
                self.assertTrue(posted['draft'])


class WorkflowExpressionTests(unittest.TestCase):
    def test_repo_workflows_have_no_unrecognized_named_values(self):
        wf_dir = REPO_ROOT / '.github' / 'workflows'
        workflows = sorted(list(wf_dir.glob('*.yml')) + list(wf_dir.glob('*.yaml')))
        self.assertTrue(workflows)
        for wf in workflows:
            issues = cw.find_issues(wf.read_text(encoding='utf-8'))
            self.assertEqual(issues, [], f'{wf.name}: {issues}')

    def test_valid_expressions_pass(self):
        workflow = """
jobs:
  test:
    runs-on: windows-latest
    if: github.event_name != 'pull_request' && needs.lint.result == 'success'
    steps:
      - name: Run
        if: always() && steps.pester.outcome != 'skipped'
        shell: pwsh
        env:
          TAG: ${{ matrix.tag }}
          REF: ${{ github.ref }}
          TMP: ${{ runner.temp }}
          ART: ${{ steps.evidence.outputs.artifact }}
          VAR: ${{ vars.PSAWAKE_CI_REUSE }}
          SEC: ${{ secrets.GITHUB_TOKEN }}
          NEED: ${{ needs.lint.result }}
          INP: ${{ inputs.mode }}
          HAS_STR: ${{ contains(github.ref, 'marix') }}
          PROP: ${{ github.event.marix }}
        run: |
          echo "${{ matrix.tag }}"
"""
        self.assertEqual(cw.find_issues(workflow), [])

    def test_catches_context_unavailable_in_step_shell_and_ifs(self):
        workflow = """
jobs:
  test:
    runs-on: windows-latest
    if: matrix.tag == 'pwsh7'
    steps:
      - name: Run
        if: secrets.GITHUB_TOKEN != ''
        shell: ${{ matrix.shell }}
        run: echo ok
"""
        issues = cw.find_issues(workflow)
        self.assertEqual([(i['name'], i['line'], i['location']) for i in issues], [
            ('matrix', 5, 'jobs.<id>.if'),
            ('secrets', 8, 'steps.if'),
            ('matrix', 9, 'steps.shell'),
        ])
        self.assertTrue(all(i['suggestion'] is None for i in issues))

    def test_catches_marix_typo_and_suggests_matrix(self):
        workflow = "jobs:\n  test:\n    env:\n      TAG: ${{ marix.tag }}\n"
        issues = cw.find_issues(workflow)
        self.assertEqual(len(issues), 1)
        self.assertEqual(issues[0]['name'], 'marix')
        self.assertEqual(issues[0]['line'], 4)
        self.assertEqual(issues[0]['suggestion'], 'matrix')

    def test_comments_numeric_literals_and_step_block_boundaries(self):
        workflow = """
jobs:
  test:
    # YAML comment with ${{ not_a_context }}
    steps:
      - run: |
          # Script line text includes ${{ marix.tag }}
          echo value
        shell: ${{ matrix.shell }}
      - if: 1.2e+3 != 0xff
        run: echo ok
"""
        issues = cw.find_issues(workflow)
        self.assertEqual([(i['name'], i['location']) for i in issues], [
            ('marix', 'steps.run'), ('matrix', 'steps.shell'),
        ])

    def test_detects_and_fixes_folded_implicit_conditions(self):
        text = textwrap.dedent("""\
            jobs:
              build:
                if: >- # Folded job condition
                  gibthub.ref == 'refs/heads/main'
                steps:
                  - if: &condition >-
                      success() &&
                      marix.os == 'Windows' &&
                      contains('inside a string: marix.os', 'Windows')
                    run: echo ok
                  - if: >-
                      ${{ matrix.os == 'Windows' }}
                    run: echo explicit
            """)
        issues = cw.find_issues(text)
        self.assertEqual([(i['line'], i['name'], i['suggestion']) for i in issues],
                         [(4, 'gibthub', 'github'), (8, 'marix', 'matrix')])
        updated, count = cw.apply_fixes(text, issues)
        self.assertEqual(count, 2)
        self.assertIn("contains('inside a string: marix.os', 'Windows')", updated)
        self.assertEqual(cw.find_issues(updated), [])

    def test_multiline_plain_if_checks_job_and_step_contexts(self):
        text = textwrap.dedent("""\
            jobs:
              build:
                if: success() &&
                  matrix.enabled
                steps:
                  - if: success() &&
                      marix.os == 'Windows' # gibthub.ref is not part of the expression
                    run: echo ok
                  - if: github.ref == 'refs/heads/main'
                    run: echo main
            """)
        issues = cw.find_issues(text)
        self.assertEqual([(i['line'], i['name'], i['location'], i['suggestion']) for i in issues], [
            (4, 'matrix', 'jobs.<id>.if', None), (7, 'marix', 'steps.if', 'matrix'),
        ])
        fixed, count = cw.apply_fixes(text, issues)
        self.assertEqual(count, 1)
        self.assertEqual(fixed, text.replace('marix.os', 'matrix.os'))
        self.assertEqual(cw.find_issues(fixed), issues[:1])

    def test_yaml_comments_and_anchored_run_scalar(self):
        data = textwrap.dedent("""\
            jobs:
              build:
                runs-on: windows-latest # ignore ${{ marix.runner }}
                steps:
                  - name: "Check # ${{ marix.name }}" # ignore ${{ unknown.example }}
                    run: &shared |2- # ignore ${{ marix.after_anchor }}
                      # still interpolated: ${{ marix.in_script }}
                      echo hello
                  - run: *shared
            """)
        findings = cw.find_issues(data)
        self.assertEqual([(item['line'], item['name']) for item in findings], [(5, 'marix'), (7, 'marix')])
        fixed, count = cw.apply_fixes(data, findings)
        self.assertEqual(count, 2)
        self.assertEqual(cw.find_issues(fixed), [])
        self.assertIn('ignore ${{ marix.after_anchor }}', fixed)
        self.assertIn('still interpolated: ${{ matrix.in_script }}', fixed)

    def test_reports_unterminated_expression_and_missing_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wf = root / 'broken.yml'
            workflow = 'env:\n  REF: ${{ github.ref\n'
            wf.write_text(workflow, encoding='utf-8')
            self.assertEqual(cw.main(['--fix', str(wf), str(root / 'missing.yml')]), 1)
            self.assertEqual(wf.read_text(encoding='utf-8'), workflow)
            self.assertEqual(cw.find_issues(workflow)[0]['message'], 'unterminated Actions expression')
            continued = cw.find_issues(workflow + '  NEXT: ${{ githbu.ref }}\n')
            self.assertEqual(continued[0]['message'], 'unterminated Actions expression')
            self.assertEqual(continued[1]['name'], 'githbu')

    def test_fix_rewrites_marix_to_matrix(self):
        with tempfile.TemporaryDirectory() as tmp:
            wf_dir = Path(tmp) / '.github' / 'workflows'
            wf_dir.mkdir(parents=True)
            wf = wf_dir / 'ci.yml'
            wf.write_text("jobs:\n  test:\n    env:\n      TAG: ${{ marix.tag }}\n", encoding='utf-8')

            rc = cw.main(['--fix', str(wf)])
            self.assertEqual(rc, 0)
            self.assertEqual(wf.read_text(encoding='utf-8'), "jobs:\n  test:\n    env:\n      TAG: ${{ matrix.tag }}\n")
            self.assertEqual(cw.main([str(wf)]), 0)

    def test_fix_preserves_bom_and_line_endings(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'fidelity.yml'
            original = b'\xef\xbb\xbfjobs:\r\n  test:\r\n    env:\r\n      KEY: ${{ marix.value }}'
            path.write_bytes(original)
            self.assertEqual(cw.main(['--fix', str(path)]), 0)
            self.assertEqual(path.read_bytes(), original.replace(b'marix.value', b'matrix.value'))


if __name__ == '__main__':
    unittest.main()
