"""Stage the exact tracked blobs and report only an aggregate Trivy finding count."""

from argparse import ArgumentParser
import json
import os
from pathlib import Path
import subprocess
import sys


def stage_tree(destination):
    """Materialize HEAD in a new directory, without archive or checkout filters."""
    if os.name != 'posix':
        raise ValueError('Git tree staging requires a POSIX runner')
    entries = subprocess.check_output(
        ['git', 'ls-tree', '-r', '-z', '--full-tree', 'HEAD'], stderr=subprocess.DEVNULL
    )
    if not entries or not entries.endswith(b'\0'):
        raise ValueError('Empty or incomplete Git tree')
    destination.mkdir()
    for entry in entries[:-1].split(b'\0'):
        metadata, raw_path = entry.split(b'\t', 1)
        mode, kind, oid = metadata.split()
        # Store any link target text as a plain blob; never create or follow a symlink.
        # Gitlinks and other unsupported entries fail instead of being silently omitted.
        if kind != b'blob' or mode not in (b'100644', b'100755', b'120000'):
            raise ValueError('Unsupported Git tree entry')
        parts = os.fsdecode(raw_path).split('/')
        if any(part.lower() in ('', '.', '..', '.git') for part in parts):
            raise ValueError('Unsafe Git tree path')
        staged = destination.joinpath(*parts)
        staged.parent.mkdir(parents=True, exist_ok=True)
        with staged.open('xb') as blob:
            subprocess.run(
                ['git', 'cat-file', 'blob', oid.decode('ascii')],
                check=True, stdout=blob, stderr=subprocess.DEVNULL,
            )


def count_findings(report):
    """Validate the filesystem envelope and count secret records, never their contents."""
    if (not isinstance(report, dict) or type(report.get('SchemaVersion')) is not int
            or report['SchemaVersion'] != 2
            or report.get('ArtifactType') != 'filesystem'
            or not isinstance(report.get('ArtifactName'), str) or not report['ArtifactName']):
        raise ValueError('Invalid Trivy filesystem report')
    # Trivy omits Results and Secrets when empty. A present field must be a list.
    results = report.get('Results', [])
    if not isinstance(results, list):
        raise ValueError('Invalid Trivy results')
    count = 0
    for result in results:
        if not isinstance(result, dict) or not isinstance(result.get('Target'), str) or not result['Target']:
            raise ValueError('Invalid Trivy result')
        secrets = result.get('Secrets', [])
        if not isinstance(secrets, list) or any(not isinstance(secret, dict) for secret in secrets):
            raise ValueError('Invalid Trivy secret findings')
        count += len(secrets)
    return count


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('Duplicate JSON key')
        result[key] = value
    return result


def reject_constant(_ignored):
    raise ValueError('Invalid JSON constant')


def main(argv=None):
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=('stage', 'count'))
    parser.add_argument('path', type=Path)
    args = parser.parse_args(argv)
    try:
        if args.operation == 'stage':
            stage_tree(args.path)
        else:
            with args.path.open(encoding='utf-8') as handle:
                report = json.load(handle, object_pairs_hook=unique_keys, parse_constant=reject_constant)
                print(count_findings(report))
    except (OSError, ValueError, RecursionError, subprocess.CalledProcessError):
        # Exceptions can embed untrusted filenames or raw report fragments.
        message = ('Could not stage committed source for Trivy.' if args.operation == 'stage'
                   else 'Trivy report could not be summarized safely.')
        print(message, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
