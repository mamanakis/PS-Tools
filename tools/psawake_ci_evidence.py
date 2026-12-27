"""Publish and consume optional signed PSAwake Pester evidence.

CI invokes ``python tools/psawake_ci_evidence.py {probe,record} {pwsh7,winps51}``
with the Actions checkout, runner metadata and output paths. Record also needs
EVIDENCE_ARTIFACT and COVERAGE_PERCENT from this job. Probe can write reuse=true
only for a verified match on a main push with reuse enabled. The separate
``publish`` command runs on main after successful PR CI. Missing/malformed
inputs or unavailable evidence leave the real Pester gate enabled. For local
verification, run the offline fixtures instead of invoking these Actions commands.
"""

import argparse
from datetime import datetime, timezone
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile
import time
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
import zipfile


WORKFLOW = '.github/workflows/ci.yml'
RECORDER = '.github/workflows/pester-evidence.yml'
PREDICATE = 'https://github.com/mamanakis/PS-Tools/attestations/pester-receipt/v1'
BASE = 'refs/heads/main'
REPORT = 'Upload Test & Coverage Artifacts'
RECEIPT = 'Upload fresh Pester evidence'
CAPTURE = 'Verify open PR and capture receipts'
SIGN = {'pwsh7': 'Attest Core receipt ZIP', 'winps51': 'Attest Desktop receipt ZIP'}
DIGEST = re.compile(r'sha256:[0-9a-f]{64}')
LOGIN = re.compile(r'[a-z0-9-]{1,39}')
STEP = 'Run Pester Suite & Enforce Coverage'
LEGS = {
    'pwsh7': ('pwsh', 'Pester & Coverage (PowerShell 7 (Core))'),
    'winps51': ('powershell', 'Pester & Coverage (Windows PowerShell 5.1 (Desktop))'),
}
SHA = re.compile(r'[0-9a-f]{40}')
REPO = re.compile(r'[A-Za-z0-9-]+/[A-Za-z0-9_.-]+')
LIMIT = 64 * 1024
ARTIFACT_PREFIX = 'psawake-pester-evidence-'


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class GitHub:
    def __init__(self, repo, token, budget=45):
        if not REPO.fullmatch(repo) or not token:
            raise ValueError('Repository or Actions token unavailable.')
        self.root = 'https://api.github.com/repos/' + repo
        self.token = token
        self.opener = build_opener(NoRedirect())
        self.deadline = time.monotonic() + budget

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

    def zip_bytes(self, artifact_id, digest):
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
        check_zip_digest(data, digest)
        return data


def check_zip_digest(data, digest):
    if len(data) > LIMIT or digest != 'sha256:' + hashlib.sha256(data).hexdigest():
        raise ValueError('Artifact archive size or digest mismatch.')


def decode_receipt(data, digest):
    """Read a size-limited receipt whose archive digest and layout match."""
    check_zip_digest(data, digest)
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
    return ARTIFACT_PREFIX + hashlib.sha256(payload).hexdigest()


class Miss(ValueError):
    pass


def require(ok, reason):
    if not ok:
        raise Miss(reason)


def number(value):
    require(type(value) is int and value > 0, 'invalid GitHub numeric ID or attempt')
    return value


def sha(value):
    require(isinstance(value, str) and SHA.fullmatch(value), 'invalid Git SHA')
    return value


def stamp(value):
    t = datetime.fromisoformat(value.replace('Z', '+00:00'))
    require(t.utcoffset() is not None, 'invalid timestamp')
    return t


def strict_equal(a, b):
    # JSON booleans and integers must not compare equal through Python coercion.
    return json.dumps(a, sort_keys=True, allow_nan=False) == json.dumps(b, sort_keys=True, allow_nan=False)


def rid(obj):
    return number(obj['id'])


def repo_id(obj, key):
    return rid(obj[key])


def trusted_actors():
    actors = set(os.environ.get('PSAWAKE_CI_TRUSTED_ACTORS', '').lower().replace(',', ' ').split())
    require(all(LOGIN.fullmatch(actor) for actor in actors), 'invalid trusted actor configuration')
    return actors


def event_payload():
    return json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_bytes())


def workflow_id(api, path):
    workflow = api.get('/actions/workflows/' + path.rsplit('/', 1)[1])
    require(workflow['path'] == path, 'wrong workflow registration')
    return rid(workflow)


def exact_run(api, run_id, attempt, wid, path, event, repo):
    run_id, attempt = number(run_id), number(attempt)
    root = f'/actions/runs/{run_id}'
    latest = api.get(root)
    run = api.get(f'{root}/attempts/{attempt}')
    for row in (latest, run):
        require(rid(row) == run_id and number(row['run_attempt']) == attempt
                and row['workflow_id'] == wid and row['path'].split('@')[0] == path
                and row['event'] == event and row['status'] == 'completed'
                and row['conclusion'] == 'success' and repo_id(row, 'repository') == repo
                and repo_id(row, 'head_repository') == repo, 'wrong run, attempt, workflow, repository or outcome')
    require(latest['head_sha'] == run['head_sha'], 'source SHA changed')
    return latest, run


def source_actors(run, trusted):
    actors = {key: run[key]['login'].lower() for key in ('actor', 'triggering_actor')}
    require(all(x in trusted for x in actors.values()), 'untrusted source actor')
    return actors


def associated_pr(api, latest, run, repo, reviewed):
    pulls = latest['pull_requests']
    require(isinstance(pulls, list) and len(pulls) == 1,
            'missed pre-merge window or missing/ambiguous run association')
    pr = pulls[0]
    number_ = number(pr['number'])
    require(pr['base']['ref'] == 'main' and repo_id(pr['base'], 'repo') == repo
            and repo_id(pr['head'], 'repo') == repo, 'wrong associated PR repositories or target')
    # Independently read the latest association; the exact-attempt association
    # must agree when it is available.
    if run.get('pull_requests'):
        require(run['pull_requests'] == pulls, 'run/attempt associations disagree')
    live = get_pr(api, number_, repo)
    require(live['state'] == 'open' and live['merged'] is False,
            'missed pre-merge window: source PR is no longer open')
    require(live['base']['sha'] == reviewed, 'PR base differs from recorder checkout')
    require(pr['head']['sha'] == live['head']['sha'] and pr['base']['sha'] == reviewed,
            'associated PR head or base moved')
    return live


def get_pr(api, pr, repo):
    pull = api.get(f'/pulls/{number(pr)}')
    require(number(pull['number']) == pr and pull['base']['ref'] == 'main'
            and repo_id(pull['base'], 'repo') == repo and repo_id(pull['head'], 'repo') == repo,
            'wrong PR, target or repository')
    sha(pull['head']['sha'])
    return pull


def steps_ok(job, names):
    return all(sum(x.get('name') == name and x.get('status') == 'completed'
                   and x.get('conclusion') == 'success' for x in job['steps']) == 1 for name in names)


def successful_jobs(api, run, names):
    data = api.get(f"/actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")
    require(data['total_count'] == len(data['jobs']), 'incomplete attempt-scoped job list')
    result = {}
    for key, (name, steps) in names.items():
        found = [j for j in data['jobs'] if j['name'] == name]
        require(len(found) == 1, 'missing or ambiguous original job')
        job = found[0]
        require(job['run_id'] == run['id'] and job['status'] == 'completed'
                and job['conclusion'] == 'success' and steps_ok(job, steps),
                'fresh job or required step did not pass')
        rid(job)
        result[key] = job
    return result


def artifact_list(api, run_id=None, name=None, limit=100):
    route = '/actions/artifacts' if run_id is None else f'/actions/runs/{number(run_id)}/artifacts'
    query = {'per_page': limit}
    if name is not None:
        query['name'] = name
    data = api.get(route + '?' + urlencode(query))
    require(data['total_count'] == len(data['artifacts']), 'incomplete bounded artifact list')
    return data['artifacts']


def artifact_zip(api, row, run, repo):
    # Get the exact artifact ID; verify its parent run explicitly before download.
    aid = rid(row)
    actual = api.get(f'/actions/artifacts/{aid}')
    for item in (row, actual):
        owner = item['workflow_run']
        require(rid(item) == aid and rid(owner) == run['id'] and owner['repository_id'] == repo
                and owner['head_repository_id'] == repo and owner['head_sha'] == run['head_sha']
                and item['expired'] is False and item['name'] == row['name']
                and item['digest'] == row['digest'] and DIGEST.fullmatch(item['digest']),
                'artifact identity, owner or ZIP digest mismatch')
    data = api.zip_bytes(aid, actual['digest'])
    return actual, data


def checked_receipt(actual, data, run, leg=None, identity=None):
    receipt = decode_receipt(data, actual['digest'])
    key = receipt['identity']
    edition = {'pwsh7': ('Core', r'7\.'), 'winps51': ('Desktop', r'5\.1\.')}
    actual_leg = key['leg']
    require(actual_leg in edition and (leg is None or actual_leg == leg)
            and key['edition'] == edition[actual_leg][0] and re.match(edition[actual_leg][1], key['ps'])
            and type(key['schema']) is int and key['schema'] == 1
            and isinstance(key['pester'], str) and key['pester']
            and type(key['min_coverage']) is int and 0 <= key['min_coverage'] <= 100
            and key['os'] == 'Windows' and all(isinstance(key[f], str) and key[f]
                for f in ('tree', 'image', 'image_version', 'windows', 'architecture'))
            and artifact_name(key) == actual['name']
            and (identity is None or strict_equal(key, identity)), 'tree or toolchain fingerprint mismatch')
    sha(key['tree'])
    sha(receipt['tested_commit'])
    coverage = receipt['coverage_percent']
    require(number(receipt['run_id']) == run['id'] and number(receipt['run_attempt']) == run['run_attempt']
            and receipt['fresh'] is True and type(coverage) in (float, int)
            and key['min_coverage'] <= coverage <= 100, 'wrong receipt run, attempt, freshness or coverage')
    return receipt


def resolve_tested(api, receipt):
    tested = sha(receipt['tested_commit'])
    try:
        obj = api.get(f'/git/commits/{tested}')
    except HTTPError as error:
        if error.code in (404, 410, 422):
            raise Miss('original tested commit no longer resolves') from None
        raise
    return obj


def tested_tree(api, receipt, run, base_sha, head, commit=None):
    tested = sha(receipt['tested_commit'])
    obj = resolve_tested(api, receipt) if commit is None else commit
    require(obj['sha'] == tested and obj['tree']['sha'] == receipt['identity']['tree']
            and [p['sha'] for p in obj['parents']] == [base_sha, head]
            and run['head_sha'] in (head, tested), 'tested commit, PR parents or tree mismatch')


def payload(repo, pull, run, actors, actual, receipt, job, publisher, base_sha):
    return dict(schema=1, repository_id=repo, pr_number=pull['number'], target_ref=BASE,
                base_repository_id=pull['base']['repo']['id'], head_repository_id=pull['head']['repo']['id'],
                source_run_id=run['id'], source_attempt=run['run_attempt'], source_workflow=WORKFLOW,
                base_sha=base_sha,
                source_head_sha=pull['head']['sha'], source_actors=actors,
                tested_commit=receipt['tested_commit'], tested_tree=receipt['identity']['tree'],
                identity=receipt['identity'], coverage_percent=receipt['coverage_percent'],
                source_job_id=job['id'], receipt_artifact_id=actual['id'],
                receipt_zip_digest=actual['digest'], recorder=publisher)


def source_jobs(api, run):
    return successful_jobs(api, run, {leg: (name, [STEP, REPORT,
                           'Record fresh Pester evidence', RECEIPT]) for leg, (_, name) in LEGS.items()})


def publish():
    """Capture a successful source attempt while its PR is still open."""
    trusted = trusted_actors()
    require(trusted, 'no trusted source actors configured')
    name, repo = os.environ['GITHUB_REPOSITORY'], number(int(os.environ['GITHUB_REPOSITORY_ID']))
    reviewed = sha(os.environ['GITHUB_SHA'])
    require(os.environ['GITHUB_EVENT_NAME'] == 'workflow_run' and os.environ['GITHUB_REF'] == BASE
            and os.environ['GITHUB_SERVER_URL'] == 'https://github.com', 'not a GitHub.com main recorder')
    checked = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True, timeout=5).strip()
    require(checked == reviewed, 'wrong recorder checkout')
    envelope = event_payload()
    require(envelope['action'] == 'completed' and repo_id(envelope, 'repository') == repo,
            'wrong recorder notification')
    event = envelope['workflow_run']
    api = GitHub(name, os.environ['EVIDENCE_TOKEN'])
    run_id, attempt = rid(event), number(event['run_attempt'])
    print(f'Recorder source notification: run {run_id}, attempt {attempt}', flush=True)
    wid = workflow_id(api, WORKFLOW)
    latest, run = exact_run(api, run_id, attempt, wid, WORKFLOW, 'pull_request', repo)
    require(run['head_sha'] == event['head_sha'], 'notification and source run disagree')
    actors = source_actors(run, trusted)
    require(source_actors(latest, trusted) == actors, 'source actors disagree by endpoint')
    pull = associated_pr(api, latest, run, repo, reviewed)
    jobs = source_jobs(api, run)
    receipts = {}
    for row in artifact_list(api, run_id=run_id):
        if not row['name'].startswith(ARTIFACT_PREFIX):
            continue
        actual, raw = artifact_zip(api, row, run, repo)
        receipt = checked_receipt(actual, raw, run)
        leg = receipt['identity']['leg']
        require(leg not in receipts, 'ambiguous source leg receipts')
        tested_tree(api, receipt, run, reviewed, pull['head']['sha'])
        require(receipt['tested_commit'] == pull['merge_commit_sha'], 'not the open PR merge checkout')
        receipts[leg] = actual, raw, receipt
    require(set(receipts) == set(LEGS), 'both original receipts are required')
    core, desktop = (receipts[leg][2] for leg in LEGS)
    require(core['tested_commit'] == desktop['tested_commit']
            and core['identity']['tree'] == desktop['identity']['tree'], 'legs disagree about the checkout')
    latest, attempt_row = exact_run(api, run_id, attempt, wid, WORKFLOW, 'pull_request', repo)
    live = associated_pr(api, latest, attempt_row, repo, reviewed)
    require(live['head']['sha'] == pull['head']['sha'] and live['merge_commit_sha'] == core['tested_commit']
            and source_actors(latest, trusted) == source_actors(attempt_row, trusted) == actors,
            'open source changed during recording')
    publisher = dict(run_id=number(int(os.environ['GITHUB_RUN_ID'])),
                     attempt=number(int(os.environ['GITHUB_RUN_ATTEMPT'])),
                     reviewed_sha=reviewed, observed_at=datetime.now(timezone.utc).isoformat())
    out = Path(os.environ['RUNNER_TEMP']) / 'psawake-pester-proof'
    out.mkdir(exist_ok=False)
    # Keep the API association separate from the predicate (diagnostic, not a push input).
    print(json.dumps(dict(source_run_id=run_id, source_attempt=attempt,
                          recorder=publisher, pull_requests=latest['pull_requests']), ensure_ascii=True))
    for leg, (actual, raw, receipt) in receipts.items():
        proof = payload(repo, pull, run, actors, actual, receipt, jobs[leg], publisher, reviewed)
        text = json.dumps(proof, sort_keys=True, allow_nan=False)
        (out / leg).mkdir()
        (out / leg / 'proof.json').write_text(text + '\n', encoding='utf-8')
        (out / leg / 'receipt.zip').write_bytes(raw)
        actions_line('GITHUB_STEP_SUMMARY', f'`{leg}`: `{text}`')


def verify_attestation(repo, reviewed, raw, digest, token):
    # The CLI verifies signer identity and subject bytes; it does NOT validate
    # our custom provenance fields. No fallback if verification fails.
    with tempfile.TemporaryDirectory(prefix='psawake-proof-') as d:
        path = Path(d) / 'receipt.zip'
        path.write_bytes(raw)
        cmd = ['gh', 'attestation', 'verify', str(path), '--repo', repo,
               '--predicate-type', PREDICATE, '--signer-workflow', f'{repo}/{RECORDER}',
               '--signer-digest', reviewed, '--source-ref', BASE, '--source-digest', reviewed,
               '--deny-self-hosted-runners', '--limit', '10', '--format', 'json']
        # Pass the job's read-scoped token; do not use a stored CLI login.
        env = dict(os.environ, GH_TOKEN=token, GH_HOST='github.com', GH_PROMPT_DISABLED='1')
        result = subprocess.run(cmd, capture_output=True, timeout=18, check=False, env=env)
    require(result.returncode == 0, 'missing, invalid or untrusted recorder attestation (or gh/API unavailable)')
    require(len(result.stdout) <= 2 * 1024 * 1024, 'verification result too large')
    rows = json.loads(result.stdout)
    require(isinstance(rows, list) and len(rows) == 1, 'missing or ambiguous verified recorder attestation')
    statement = rows[0]['verificationResult']['statement']
    require(statement['predicateType'] == PREDICATE and len(statement['subject']) == 1
            and statement['subject'][0]['digest']['sha256'] == digest.removeprefix('sha256:'),
            'verified statement does not bind the raw receipt ZIP')
    return statement['predicate']


def check_recorder(api, publisher, reviewed, repo, leg, merged_at):
    require(publisher['reviewed_sha'] == reviewed, 'wrong recorder revision')
    run_id, attempt = number(publisher['run_id']), number(publisher['attempt'])
    wid = workflow_id(api, RECORDER)
    _, run = exact_run(api, run_id, attempt, wid, RECORDER, 'workflow_run', repo)
    require(run['head_branch'] == 'main' and run['head_sha'] == reviewed,
            'untrusted recorder branch or revision')
    job = successful_jobs(api, run, {leg: ('Sign recorded evidence', [CAPTURE, SIGN[leg]])})[leg]
    began, finished = (stamp(job[key]) for key in ('started_at', 'completed_at'))
    require(began <= stamp(publisher['observed_at']) <= finished <= merged_at,
            'recorder missed the pre-merge window or finished late')


def validate_claim(api, proof, actual, receipt, run, actors, job, repo, reviewed,
                   push, identity, tested_commit=None):
    require(isinstance(proof, dict) and strict_equal(proof['identity'], identity),
            'signed tree/toolchain mismatch')
    pull = get_pr(api, proof['pr_number'], repo)
    require(push['before'] == reviewed and pull['state'] == 'closed' and pull['merged'] is True
            and pull['merge_commit_sha'] == push['after'], 'not the exact PR merge push')
    # Do not use the closed PR's live base SHA to reconstruct the open snapshot.
    tested_tree(api, receipt, run, reviewed, pull['head']['sha'], tested_commit)
    publisher = proof['recorder']
    expected = payload(repo, pull, run, actors, actual, receipt, job, publisher, reviewed)
    claimed_coverage = proof.get('coverage_percent')
    receipt_coverage = expected['coverage_percent']
    require(type(claimed_coverage) in (int, float) and type(receipt_coverage) in (int, float)
            and identity['min_coverage'] <= claimed_coverage <= 100
            and claimed_coverage == receipt_coverage,
            'verified predicate coverage differs from the actual source receipt')
    # Signing or decoding can render 100.0 as 100. Compare only this already
    # matched number by value; do not coerce IDs or any other predicate fields.
    require(strict_equal(dict(proof, coverage_percent=receipt_coverage), expected),
            'verified predicate differs from the actual source candidate')
    check_recorder(api, publisher, reviewed, repo, identity['leg'], stamp(pull['merged_at']))
    return publisher


def candidate(api, row, identity, push, name, repo, reviewed, trusted, wid, push_id, token):
    run_id = rid(row['workflow_run'])
    require(run_id != push_id and row['expired'] is False, 'not a prior live source receipt')
    current = api.get(f'/actions/runs/{run_id}')
    latest, run = exact_run(api, run_id, number(current['run_attempt']), wid, WORKFLOW, 'pull_request', repo)
    actors = source_actors(run, trusted)
    require(source_actors(latest, trusted) == actors, 'source actors disagree by endpoint')
    actual, raw = artifact_zip(api, row, run, repo)
    receipt = checked_receipt(actual, raw, run, identity['leg'], identity)
    job = source_jobs(api, run)[identity['leg']]
    tested = resolve_tested(api, receipt)  # Distinguish this miss even if publication is absent.
    proof = verify_attestation(name, reviewed, raw, actual['digest'], token)
    publisher = validate_claim(api, proof, actual, receipt, run, actors, job, repo, reviewed,
                               push, identity, tested)
    latest = api.get(f'/actions/runs/{run_id}')
    require(rid(latest) == run_id and number(latest['run_attempt']) == run['run_attempt']
            and latest['status'] == 'completed' and latest['conclusion'] == 'success',
            'source attempt superseded during probe')
    print(json.dumps(dict(proof_channel='attest', recorder=publisher, source_run_id=run_id,
                          source_attempt=run['run_attempt'], source_job_id=job['id'],
                          receipt_artifact_id=actual['id'], receipt_zip_digest=actual['digest'],
                          tested_commit=receipt['tested_commit'], tested_tree=identity['tree'],
                          merge_sha=push['after']),
                     sort_keys=True), flush=True)
    return run_id, run['run_attempt'], job['id'], receipt['coverage_percent']


def push_base(push, commit, repo):
    # For a normal merge push the previous main tip is the recorder revision.
    require(push['ref'] == BASE and sha(push['after']) == commit
            and repo_id(push, 'repository') == repo
            and all(push[key] is False for key in ('forced', 'created', 'deleted')),
            'not a normal push to main')
    base = sha(push['before'])
    require(base != '0' * 40 and base != commit, 'no previous main tip')
    return base


def find_evidence(api, identity, repo, trusted, push_id, name, push, commit, token):
    """Return a verified prior result, or no result on a bounded lookup miss."""
    reviewed = push_base(push, commit, repo)
    wid = workflow_id(api, WORKFLOW)
    key = artifact_name(identity)
    for row in artifact_list(api, name=key, limit=10):
        try:
            require(row['name'] == key, 'incorrect receipt lookup key')
            return candidate(api, row, identity, push, name, repo, reviewed, trusted, wid, push_id, token)
        except Miss as error:
            print(f'Recorder candidate rejected: {error}.')
        except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError,
                zipfile.BadZipFile, subprocess.SubprocessError):
            print('Recorder candidate unavailable or malformed; Pester remains enabled.')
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
    trusted = trusted_actors()
    match = None
    if trusted:
        try:
            name, token = os.environ['GITHUB_REPOSITORY'], os.environ.get('EVIDENCE_TOKEN')
            require(os.environ.get('GITHUB_SERVER_URL') == 'https://github.com', 'not GitHub.com')
            api = GitHub(name, token)
            match = find_evidence(api, identity, int(os.environ['GITHUB_REPOSITORY_ID']), trusted,
                                  int(os.environ['GITHUB_RUN_ID']), name, event_payload(), commit, token)
        except Miss as error:
            print(f'Recorder proof unavailable: {error}.')
        except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
            print('Recorder proof lookup unavailable; Pester remains enabled.')
    if not match:
        reason = 'no eligible recorder attestation proof' if trusted else 'no trusted producer configured'
        actions_line('GITHUB_STEP_SUMMARY', f'- `{leg}`: retest `{commit}` (tree `{identity["tree"]}`): {reason}.')
        return
    run, attempt, job, coverage = match
    url = f'https://github.com/{os.environ["GITHUB_REPOSITORY"]}/actions/runs/{run}/job/{job}'
    apply = os.environ.get('PSAWAKE_CI_REUSE') == 'true'
    phrase = ('Reused Pester evidence (recorder attestation); tests not rerun' if apply
              else 'Would reuse (recorder attestation); Pester still runs (report-only)')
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
    parser.add_argument('action', choices=['probe', 'record', 'publish'])
    parser.add_argument('leg', choices=LEGS, nargs='?')
    args = parser.parse_args(argv)
    if args.action == 'publish':
        if args.leg is not None:
            parser.error('publish processes both editions; do not supply a leg')
        try:
            publish()
        except Miss as error:
            # Ordinary ineligible PRs need not fail the optional recorder.
            print(f'No Pester evidence published: {error}.')
            return
        actions_line('GITHUB_OUTPUT', 'ready=true')
        return
    if args.leg is None:
        parser.error('probe and record require a leg')
    try:
        (probe if args.action == 'probe' else record)(args.leg)
    except Exception as error:  # Optional evidence must never disrupt a real test gate.
        print(f'Optional CI evidence unavailable ({type(error).__name__}); no evidence accepted.')


if __name__ == '__main__':
    main()
