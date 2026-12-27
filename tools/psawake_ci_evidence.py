"""Probe or record optional Pester evidence inside the Windows Actions matrix.

CI invokes ``python tools/psawake_ci_evidence.py {probe,record} {pwsh7,winps51}``
with the Actions checkout, runner metadata and output paths. Record also needs
EVIDENCE_ARTIFACT and COVERAGE_PERCENT from this job. Probe can write reuse=true
only for a verified match on a main push with reuse enabled. Missing/malformed
inputs or unavailable evidence leave the real Pester gate enabled. For local
verification, run the offline fixtures instead of invoking these Actions commands.
"""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import time
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
import zipfile


WORKFLOW = '.github/workflows/ci.yml'
STEP = 'Run Pester Suite & Enforce Coverage'
LEGS = {
    'pwsh7': ('pwsh', 'Pester & Coverage (PowerShell 7 (Core))'),
    'winps51': ('powershell', 'Pester & Coverage (Windows PowerShell 5.1 (Desktop))'),
}
SHA = re.compile(r'[0-9a-f]{40}')
REPO = re.compile(r'[A-Za-z0-9-]+/[A-Za-z0-9_.-]+')
LIMIT = 64 * 1024


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class GitHub:
    def __init__(self, repo, token):
        if not REPO.fullmatch(repo) or not token:
            raise ValueError('Repository or Actions token unavailable.')
        self.root = 'https://api.github.com/repos/' + repo
        self.token = token
        self.opener = build_opener(NoRedirect())
        self.deadline = time.monotonic() + 15

    def timeout(self):
        remaining = self.deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError('Evidence lookup budget exhausted.')
        return min(5, remaining)

    def request(self, path):
        return Request(self.root + path, headers={
            'Authorization': 'Bearer ' + self.token,
            'Accept': 'application/vnd.github+json',
            'X-GitHub-Api-Version': '2022-11-28',
        })

    def get(self, path):
        with self.opener.open(self.request(path), timeout=self.timeout()) as response:
            data = response.read(2 * 1024 * 1024 + 1)
        if len(data) > 2 * 1024 * 1024:
            raise ValueError('API response too large.')
        return json.loads(data)

    def receipt(self, artifact_id, digest):
        # Do not forward the Actions token to the signed storage URL.
        try:
            with self.opener.open(self.request(f'/actions/artifacts/{artifact_id}/zip'), timeout=self.timeout()):
                raise ValueError('Unexpected response for the artifact ZIP.')
        except HTTPError as error:
            with error:
                url = error.headers.get('Location', '')
                dest = urlsplit(url)
                if error.code != 302 or dest.scheme != 'https' or not dest.hostname or dest.username:
                    raise ValueError('Invalid artifact download redirect.') from None
        with self.opener.open(Request(url), timeout=self.timeout()) as response:
            data = response.read(LIMIT + 1)
        return decode_receipt(data, digest)


def decode_receipt(data, digest):
    """Read a size-limited receipt whose archive digest and layout match."""
    if len(data) > LIMIT or digest != 'sha256:' + hashlib.sha256(data).hexdigest():
        raise ValueError('Artifact archive size or digest mismatch.')
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        members = archive.infolist()
        if (len(members) != 1 or members[0].filename != 'test-evidence.json'
                or members[0].file_size > 8192):
            raise ValueError('Unexpected evidence archive layout.')
        return json.loads(archive.read(members[0]))


def fingerprint(leg):
    """Identify the checked-out tree and its matrix toolchain."""
    tree = subprocess.check_output(['git', 'rev-parse', 'HEAD^{tree}'], text=True, timeout=10).strip()
    commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True, timeout=10).strip()
    if not SHA.fullmatch(tree) or not SHA.fullmatch(commit) or commit != os.environ['GITHUB_SHA']:
        raise ValueError('Checkout does not match the workflow event.')
    command = (
        "$ErrorActionPreference = 'Stop'; "
        "$settings = Import-PowerShellDataFile -LiteralPath './PSAwake.BuildSettings.psd1'; "
        "@{ edition = $PSVersionTable.PSEdition; ps = $PSVersionTable.PSVersion.ToString(); "
        "pester = $settings.PesterVersion; min_coverage = [int]$settings.MinCoverage } | ConvertTo-Json -Compress"
    )
    child_env = None
    if leg == 'winps51':
        # PowerShell 7 only removes its module paths when it launches Desktop directly.
        # Python is an intermediary here, so let Desktop rebuild its default path.
        child_env = {name: value for name, value in os.environ.items()
                     if name.upper() != 'PSMODULEPATH'}
    shell = json.loads(subprocess.check_output(
        [LEGS[leg][0], '-NoProfile', '-NonInteractive', '-Command', command],
        text=True, timeout=30, env=child_env,
    ))
    identity = dict(shell, schema=1, tree=tree, leg=leg, image=os.environ['ImageOS'],
                    image_version=os.environ['ImageVersion'], windows=platform.version(),
                    architecture=os.environ['RUNNER_ARCH'], os=os.environ['RUNNER_OS'])
    if not all(identity.values()) or identity['os'] != 'Windows':
        raise ValueError('Incomplete Windows toolchain fingerprint.')
    return identity, commit


def artifact_name(identity):
    """Return the deterministic artifact key for a toolchain/tree identity."""
    payload = json.dumps(identity, sort_keys=True, separators=(',', ':')).encode('ascii')
    return 'psawake-pester-evidence-' + hashlib.sha256(payload).hexdigest()


def trusted_run(run, repository_id, trusted):
    """Require a successful same-repository PR run from a trusted producer."""
    return (
        run.get('status') == 'completed' and run.get('conclusion') == 'success'
        and run.get('event') == 'pull_request' and run.get('path', '').split('@')[0] == WORKFLOW
        and (run.get('repository') or {}).get('id') == repository_id
        and (run.get('head_repository') or {}).get('id') == repository_id
        and ((run.get('actor') or {}).get('login') or '').lower() in trusted
        and ((run.get('triggering_actor') or {}).get('login') or '').lower() in trusted
        and any(pr.get('base', {}).get('ref') == 'main'
                and pr.get('base', {}).get('repo', {}).get('id') == repository_id
                and pr.get('head', {}).get('repo', {}).get('id') == repository_id
                for pr in run.get('pull_requests', []))
    )


def find_evidence(api, identity, repository_id, trusted, current_run):
    """Return a verified run, attempt, job and coverage, or None on a miss."""
    name = artifact_name(identity)
    query = urlencode({'name': name, 'per_page': 10})
    artifacts = api.get('/actions/artifacts?' + query)['artifacts']
    for artifact in artifacts:
        try:
            run_id = artifact['workflow_run']['id']
            if (artifact.get('name') != name or artifact.get('expired') is not False
                    or type(run_id) is not int or run_id == current_run
                    or type(artifact['id']) is not int):
                continue
            run = api.get(f'/actions/runs/{run_id}')
            if run.get('id') != run_id or not trusted_run(run, repository_id, trusted):
                continue
            attempt = run['run_attempt']
            if type(attempt) is not int or attempt < 1:
                continue
            receipt = api.receipt(artifact['id'], artifact['digest'])
            coverage = receipt['coverage_percent']
            tested = receipt['tested_commit']
            if (receipt.get('identity') != identity or receipt.get('run_id') != run_id
                    or receipt.get('run_attempt') != attempt or receipt.get('fresh') is not True
                    or type(coverage) not in (int, float) or not identity['min_coverage'] <= coverage <= 100
                    or not isinstance(tested, str) or not SHA.fullmatch(tested)):
                continue
            # For pull_request, API head_sha may be the contributor tip rather than the merge checkout.
            commit = api.get(f'/git/commits/{tested}')
            if (commit.get('sha') != tested or commit['tree']['sha'] != identity['tree']
                    or not (tested == run.get('head_sha') or any(
                        parent['sha'] == run.get('head_sha') for parent in commit['parents']))):
                continue
            jobs = api.get(f'/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100')['jobs']
            for job in jobs:
                if (job.get('name') == LEGS[identity['leg']][1] and job.get('conclusion') == 'success'
                        and type(job.get('id')) is int and any(
                            step.get('name') == STEP and step.get('conclusion') == 'success'
                            for step in job['steps'])):
                    return run_id, attempt, job['id'], coverage
        except (OSError, ValueError, KeyError, TypeError, AttributeError, zipfile.BadZipFile, RuntimeError):
            # A stale, unavailable or malformed artifact is a cache miss, never a test pass.
            continue
    return None


def actions_line(env_key, line):
    """Append metadata to an Actions output or summary file."""
    with Path(os.environ[env_key]).open('a', encoding='utf-8', newline='\n') as stream:
        print(line, file=stream)


def probe(leg):
    """Emit the artifact key and, only when authorized by policy, reuse=true."""
    identity, commit = fingerprint(leg)
    actions_line('GITHUB_OUTPUT', f'artifact={artifact_name(identity)}')
    actions_line('GITHUB_OUTPUT', f'tree={identity["tree"]}')
    if os.environ['GITHUB_EVENT_NAME'] != 'push' or os.environ['GITHUB_REF'] != 'refs/heads/main':
        return
    trusted = set(os.environ.get('PSAWAKE_CI_TRUSTED_ACTORS', '').lower().replace(',', ' ').split())
    match = None
    if trusted:
        api = GitHub(os.environ['GITHUB_REPOSITORY'], os.environ.get('EVIDENCE_TOKEN'))
        match = find_evidence(api, identity, int(os.environ['GITHUB_REPOSITORY_ID']), trusted,
                              int(os.environ['GITHUB_RUN_ID']))
    if not match:
        reason = 'no verified exact match' if trusted else 'no trusted producer configured'
        actions_line('GITHUB_STEP_SUMMARY', f'- `{leg}`: retest `{commit}` (tree `{identity["tree"]}`): {reason}.')
        return
    run, attempt, job, coverage = match
    url = f'https://github.com/{os.environ["GITHUB_REPOSITORY"]}/actions/runs/{run}/job/{job}'
    apply = os.environ.get('PSAWAKE_CI_REUSE') == 'true'
    phrase = 'Reused Pester evidence; tests not rerun' if apply else 'Would reuse; Pester still runs (report-only)'
    actions_line('GITHUB_STEP_SUMMARY',
                 f'- `{leg}`: {phrase}. Tree `{identity["tree"]}`; '
                 f'[original job, attempt {attempt}]({url}); coverage {coverage}%.')
    # Write this output last: exceptions earlier must leave Pester enabled.
    if apply:
        actions_line('GITHUB_OUTPUT', 'reuse=true')


def record(leg):
    """Record this job's successful Pester output for a future probe."""
    identity, commit = fingerprint(leg)
    if artifact_name(identity) != os.environ['EVIDENCE_ARTIFACT']:
        raise ValueError('Test identity changed since the pre-test probe.')
    coverage = float(os.environ['COVERAGE_PERCENT'])
    if not identity['min_coverage'] <= coverage <= 100:
        raise ValueError('Invalid coverage reported by the test gate.')
    data = dict(identity=identity, tested_commit=commit, fresh=True, coverage_percent=coverage,
                run_id=int(os.environ['GITHUB_RUN_ID']), run_attempt=int(os.environ['GITHUB_RUN_ATTEMPT']))
    receipt = Path(os.environ['RUNNER_TEMP']) / 'test-evidence.json'
    receipt.write_text(json.dumps(data, sort_keys=True) + '\n', encoding='utf-8')
    actions_line('GITHUB_OUTPUT', 'ready=true')


def main(argv=None):
    """Run an optional evidence action without failing the actual test gate."""
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('action', choices=['probe', 'record'])
    parser.add_argument('leg', choices=LEGS)
    args = parser.parse_args(argv)
    try:
        (probe if args.action == 'probe' else record)(args.leg)
    except Exception as error:  # Optional evidence must never disrupt a real test gate.
        print(f'Optional CI evidence unavailable ({type(error).__name__}); no evidence accepted.')


if __name__ == '__main__':
    main()
