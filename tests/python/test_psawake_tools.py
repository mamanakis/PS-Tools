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
