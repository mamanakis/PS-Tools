#!/usr/bin/env python3
"""Check common GitHub Actions expression context names (not full YAML or Actions lint).

Run ``python tools/psawake_check_workflows.py [PATH ...]``. With no paths, scan
.github/workflows/*.yml and *.yaml in this checkout. The default is read-only.
Use ``--fix`` to rewrite close context-name typos, then review the diff.
Exit status: 0 on pass, 1 for findings/read failure, 2 for invalid arguments.
"""

import argparse
from codecs import BOM_UTF8
import difflib
from pathlib import Path
import re
import sys

VALID_CONTEXTS = (
    'github',
    'env',
    'vars',
    'job',
    'jobs',
    'steps',
    'runner',
    'secrets',
    'strategy',
    'matrix',
    'needs',
    'inputs',
)
LITERALS = frozenset({'true', 'false', 'null'})
TOKEN_RE = re.compile(r'(?P<number>0[xX][0-9A-Fa-f]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)'
                      r'|(?P<identifier>[A-Za-z_][A-Za-z0-9_-]*)')
KEY_RE = re.compile(r'^([A-Za-z0-9_.-]+)\s*:(?:\s+(.*))?$')
IF_LINE_RE = re.compile(r'^(?:\s*-\s*|\s*)(?P<key>if)\s*:\s*(?P<value>.*)$')
BLOCK_SCALAR_RE = re.compile(r'^(?:&[^\s]+\s+)?[|>](?:[+-][1-9]?|[1-9][+-]?)?$')

ALL_CONTEXTS = frozenset(VALID_CONTEXTS)
WORKFLOW_ENV_CONTEXTS = frozenset({'github', 'secrets', 'vars', 'inputs'})
WORKFLOW_BASIC_CONTEXTS = frozenset({'github', 'vars', 'inputs'})
JOB_IF_CONTEXTS = frozenset({'github', 'needs', 'vars', 'inputs'})
JOB_BASIC_CONTEXTS = frozenset({'github', 'needs', 'strategy', 'matrix', 'vars', 'inputs'})
JOB_ENV_CONTEXTS = frozenset({'github', 'needs', 'strategy', 'matrix', 'secrets', 'vars', 'inputs'})
JOB_OUTPUTS_CONTEXTS = frozenset({'github', 'needs', 'strategy', 'matrix', 'job', 'runner', 'steps', 'vars', 'inputs'})
STEP_SHELL_CONTEXTS = frozenset({'github', 'needs', 'vars', 'inputs'})
STEP_IF_CONTEXTS = frozenset({'github', 'needs', 'strategy', 'matrix', 'job', 'runner', 'steps', 'env', 'vars', 'inputs'})


def _context_for_stack(stack):
    """Return (location_label, allowed_contexts) for the current YAML key stack."""
    keys = [key for _, key in stack]
    if not keys:
        return 'workflow', ALL_CONTEXTS

    if len(keys) >= 5 and keys[0] == 'jobs' and keys[2] == 'steps' and keys[3] == '[]':
        step_key = keys[4]
        if step_key == 'if':
            return 'steps.if', STEP_IF_CONTEXTS
        if step_key == 'shell':
            return 'steps.shell', STEP_SHELL_CONTEXTS
        if step_key == 'uses':
            return 'steps.uses', frozenset()
        if step_key in ('with', 'env', 'run'):
            return f'steps.{step_key}', ALL_CONTEXTS
        if step_key in ('name', 'working-directory', 'continue-on-error', 'timeout-minutes'):
            return f'steps.{step_key}', STEP_IF_CONTEXTS
        return f'steps.{step_key}', ALL_CONTEXTS

    if len(keys) >= 3 and keys[0] == 'jobs':
        job_key = keys[2]
        if job_key == 'if':
            return 'jobs.<id>.if', JOB_IF_CONTEXTS
        if job_key == 'strategy':
            return 'jobs.<id>.strategy', JOB_IF_CONTEXTS
        if job_key == 'outputs':
            return 'jobs.<id>.outputs', JOB_OUTPUTS_CONTEXTS
        if job_key in ('env', 'secrets'):
            return f'jobs.<id>.{job_key}', JOB_ENV_CONTEXTS
        if job_key == 'uses':
            return 'jobs.<id>.uses', frozenset()
        if keys[2:5] == ['defaults', 'run', 'shell']:
            return 'jobs.<id>.defaults.run.shell', STEP_SHELL_CONTEXTS
        if job_key in (
            'name', 'runs-on', 'concurrency', 'timeout-minutes',
            'continue-on-error', 'environment', 'with', 'container', 'services', 'defaults',
        ):
            return f'jobs.<id>.{job_key}', JOB_BASIC_CONTEXTS
        return f'jobs.<id>.{job_key}', ALL_CONTEXTS

    top_key = keys[0]
    if top_key == 'env':
        return 'workflow.env', WORKFLOW_ENV_CONTEXTS
    if keys[:3] == ['defaults', 'run', 'shell']:
        return 'defaults.run.shell', WORKFLOW_BASIC_CONTEXTS
    if top_key in ('name', 'run-name', 'concurrency'):
        return f'workflow.{top_key}', WORKFLOW_BASIC_CONTEXTS
    return 'workflow', ALL_CONTEXTS


def _yaml_comment_column(line):
    """Find a YAML comment outside single/double quoted scalars on this line."""
    quote = None
    index = 0
    while index < len(line):
        char = line[index]
        if quote == '"' and char == '\\':
            index += 2
            continue
        if quote:
            if char == quote:
                if quote == "'" and line[index:index + 2] == "''":
                    index += 2
                    continue
                quote = None
        elif char == '#' and (index == 0 or line[index - 1].isspace()):
            return index
        elif char in "'\"" and (index == 0 or line[index - 1].isspace() or line[index - 1] in ':[{,'):
            quote = char
        index += 1
    return None


def build_line_contexts(text):
    """Map line numbers to contexts and YAML comment columns outside block scalars."""
    line_contexts = {}
    comments = {}
    stack = []
    block_indent = None

    for line_no, line in enumerate(text.splitlines(), 1):
        stripped = line.lstrip(' ')
        indent = len(line) - len(stripped)

        if block_indent is not None:
            if not stripped or indent > block_indent:
                line_contexts[line_no] = _context_for_stack(stack)
                continue
            block_indent = None

        comment = _yaml_comment_column(line)
        if comment is not None:
            comments[line_no] = comment
            stripped = line[indent:comment].rstrip()
        if not stripped:
            line_contexts[line_no] = ('workflow', ALL_CONTEXTS)
            continue

        if stripped in ('---', '...'):
            stack.clear()
            line_contexts[line_no] = ('workflow', ALL_CONTEXTS)
            continue

        if stripped == '-' or stripped.startswith('- '):
            while stack and stack[-1][0] > indent:
                stack.pop()
            if stack and stack[-1][0] == indent and stack[-1][1] == '[]':
                stack.pop()
            stack.append((indent, '[]'))
            if stripped.startswith('- '):
                rest = stripped[2:].lstrip(' ')
                rest_indent = indent + (len(stripped) - len(rest))
                match = KEY_RE.match(rest)
                if match:
                    key = match.group(1)
                    val = (match.group(2) or '').strip()
                    stack.append((rest_indent, key))
                    if BLOCK_SCALAR_RE.match(val):
                        block_indent = rest_indent
            line_contexts[line_no] = _context_for_stack(stack)
            continue

        match = KEY_RE.match(stripped)
        if match:
            while stack and stack[-1][0] >= indent:
                stack.pop()
            key = match.group(1)
            val = (match.group(2) or '').strip()
            stack.append((indent, key))
            if BLOCK_SCALAR_RE.match(val):
                block_indent = indent

        line_contexts[line_no] = _context_for_stack(stack)

    return line_contexts, comments


def iter_expressions(text):
    """Yield expression spans; use None for an unterminated explicit expression."""
    pos = 0
    length = len(text)
    while pos < length:
        start = text.find('${{', pos)
        if start == -1:
            break
        i = start + 3
        chars = []
        in_string = False
        closed = False
        while i < length:
            ch = text[i]
            if in_string:
                if ch == "'":
                    if i + 1 < length and text[i + 1] == "'":
                        chars.extend((' ', ' '))
                        i += 2
                        continue
                    in_string = False
                chars.append(' ')
                i += 1
                continue

            if ch == "'":
                in_string = True
                chars.append(' ')
                i += 1
                continue

            if text.startswith('${{', i):
                # Report the incomplete span and resume at the next opener.
                yield start + 3, i, None
                closed = True
                pos = i
                break

            if ch == '}' and i + 1 < length and text[i + 1] == '}':
                closed = True
                yield start + 3, i, ''.join(chars)
                pos = i + 2
                break

            chars.append(ch)
            i += 1

        if not closed:
            yield start + 3, length, None
            break


def _mask_implicit_expr(expr, *, strip_comment=True):
    """Mask single-quoted string literals and optionally strip a YAML comment."""
    chars = []
    in_string = False
    i = 0
    length = len(expr)
    while i < length:
        ch = expr[i]
        if in_string:
            if ch == "'":
                if i + 1 < length and expr[i + 1] == "'":
                    chars.extend((' ', ' '))
                    i += 2
                    continue
                in_string = False
            chars.append(' ')
            i += 1
            continue
        if ch == "'":
            in_string = True
            chars.append(' ')
            i += 1
            continue
        if strip_comment and ch == '#' and (i == 0 or expr[i - 1].isspace()):
            break
        chars.append(ch)
        i += 1
    return ''.join(chars)


def iter_implicit_if_expressions(text, line_contexts):
    """Yield implicit `if:` expressions, retaining offsets for diagnostics and fixes."""
    lines = text.splitlines(keepends=True)
    offset = 0
    scalar_end = 0
    for index, raw_line in enumerate(lines):
        line_offset = offset
        offset += len(raw_line)
        if line_offset < scalar_end:
            continue
        location, _ = line_contexts.get(index + 1, ('workflow', ALL_CONTEXTS))
        if location not in ('jobs.<id>.if', 'steps.if'):
            continue
        match = IF_LINE_RE.match(raw_line.rstrip('\r\n'))
        if not match or not match['value'].strip():
            continue
        value = match['value']
        is_block = bool(BLOCK_SCALAR_RE.fullmatch(value.strip()))
        start = offset if is_block else line_offset + match.start('value')
        # A plain scalar can continue on deeper-indented lines without a > or | indicator.
        # Leave quoted/flow scalars, tags, anchors and aliases to the single-line heuristic.
        plain = value[0] not in "'\"[{!&*|>"
        if is_block or plain:
            end = offset
            for following in range(index + 1, len(lines)):
                candidate = lines[following]
                if candidate.strip() and len(candidate) - len(candidate.lstrip(' ')) <= match.start('key'):
                    break
                end += len(candidate)
            # Keep source offsets so diagnostics and --fix target the original lines.
            scalar_end = end
            value = text[start:end]
        if '${{' not in value:
            masked = _mask_implicit_expr(value, strip_comment=not is_block)
            yield start, start + len(masked), masked


def find_issues(text):
    """Return a list of dicts describing unrecognized named-values in text."""
    issues = []
    line_contexts, comments = build_line_contexts(text)
    # Mask YAML comments without moving source offsets. Indented run-block
    # content still contains Actions substitutions even on shell comment lines.
    expression_text = ''.join(
        raw[:comments[line]] + re.sub(r'[^\r\n]', ' ', raw[comments[line]:]) if line in comments else raw
        for line, raw in enumerate(text.splitlines(keepends=True), 1)
    )
    spans = sorted(
        list(iter_expressions(expression_text)) + list(iter_implicit_if_expressions(expression_text, line_contexts)),
        key=lambda item: item[0],
    )
    for expr_start, _expr_end, masked in spans:
        origin_line = text.count('\n', 0, expr_start) + 1
        location, allowed = line_contexts.get(origin_line, ('workflow', ALL_CONTEXTS))
        if masked is None:
            issues.append({'line': origin_line, 'message': 'unterminated Actions expression',
                           'suggestion': None})
            continue
        for match in TOKEN_RE.finditer(masked):
            ident = match['identifier']
            if ident is None:
                continue
            ident_lower = ident.lower()
            if ident_lower in LITERALS:
                continue

            before = masked[:match.start()].rstrip()
            if before.endswith('.'):
                continue

            after = masked[match.end():].lstrip()
            if after.startswith('('):
                continue

            abs_start = expr_start + match.start()
            abs_end = expr_start + match.end()
            line = text.count('\n', 0, abs_start) + 1

            if ident_lower in allowed:
                continue

            if ident_lower in ALL_CONTEXTS:
                issues.append({
                    'name': ident,
                    'line': line,
                    'start': abs_start,
                    'end': abs_end,
                    'suggestion': None,
                    'location': location,
                    'allowed': sorted(allowed),
                })
                continue

            candidates = sorted(allowed) if allowed else VALID_CONTEXTS
            suggestions = difflib.get_close_matches(ident_lower, candidates, n=1, cutoff=0.75)
            issues.append({
                'name': ident,
                'line': line,
                'start': abs_start,
                'end': abs_end,
                'suggestion': suggestions[0] if suggestions else None,
                'location': location,
                'allowed': None,
            })
    return issues


def apply_fixes(text, issues):
    """Replace unrecognized named-values that have an unambiguous suggestion."""
    fixable = [issue for issue in issues if issue['suggestion']]
    if not fixable:
        return text, 0
    updated = text
    for issue in sorted(fixable, key=lambda item: item['start'], reverse=True):
        updated = updated[:issue['start']] + issue['suggestion'] + updated[issue['end']:]
    return updated, len(fixable)


def collect_workflows(paths):
    """Return workflow file paths from CLI arguments or .github/workflows."""
    if paths:
        return [Path(p) for p in paths]
    wf_dir = Path(__file__).resolve().parents[1] / '.github' / 'workflows'
    if not wf_dir.is_dir():
        return []
    return sorted(list(wf_dir.glob('*.yml')) + list(wf_dir.glob('*.yaml')))


def main(argv=None):
    """Check requested workflows and return the aggregate status."""
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('paths', nargs='*', help='Workflow YAML files to check.')
    parser.add_argument('--fix', action='store_true', help='Auto-fix close named-value typos.')
    args = parser.parse_args(argv)

    workflows = collect_workflows(args.paths)
    if not workflows:
        print('No workflow files found.', file=sys.stderr)
        return 1

    remaining_issues = 0
    for wf in workflows:
        try:
            original = wf.read_bytes()
            text = original.decode('utf-8-sig')
            issues = find_issues(text)
            if args.fix and issues and not any('message' in issue for issue in issues):
                updated, fixed_count = apply_fixes(text, issues)
                if fixed_count:
                    encoding = 'utf-8-sig' if original.startswith(BOM_UTF8) else 'utf-8'
                    wf.write_bytes(updated.encode(encoding))
                    print(f'Fixed {fixed_count} issue(s) in {wf}')
                    issues = find_issues(updated)
        except (OSError, UnicodeError) as error:
            remaining_issues += 1
            print(f'{wf}: {error}', file=sys.stderr)
            continue

        for issue in issues:
            remaining_issues += 1
            if 'message' in issue:
                print(f"{wf}:{issue['line']}: {issue['message']}", file=sys.stderr)
                continue
            if issue.get('allowed') is not None:
                allowed_list = ', '.join(issue['allowed']) if issue['allowed'] else 'none'
                detail = f" not available in '{issue['location']}' (allowed: {allowed_list})"
            elif issue['suggestion']:
                detail = f" (did you mean '{issue['suggestion']}'?)"
            else:
                detail = ''
            print(f"{wf}:{issue['line']}: unrecognized named-value '{issue['name']}'{detail}", file=sys.stderr)

    if remaining_issues:
        return 1
    print('Workflow expressions passed.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
