#!/usr/bin/env python3
# @trace OUT-001, DEC-001, ADR-001, SCN-001, RQ-001, IC-001, CMP-001, INT-001, WP-001, IMP-000, TC-001, CHK-001
"""Zero-dependency validator CLI for projectOS workspaces (CMP-001 / INT-001)."""

from __future__ import annotations

import argparse
import ast
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Set, Tuple

CANONICAL_ARTIFACTS: Dict[str, str] = {
    "GOV-001": "project/00-project-governance.md",
    "STD-001": "project/01-handoff-standard.md",
    "REG-001": "project/02-artifact-register.md",
    "DRL-001": "project/03-decision-risk-log.md",
    "REQ-001": "project/04-requirements-traceability.md",
    "ARC-001": "project/05-architecture-contracts.md",
    "PLN-001": "project/06-backlog-and-increment-plan.md",
    "VER-001": "project/07-verification-evidence.md",
    "HND-001": "project/08-handoff-packages.md",
}

REQUIRED_HEADER_KEYS: Tuple[str, ...] = (
    "Artifact ID",
    "Version",
    "Date",
    "Primary Owner",
    "Status",
)

EXPECTED_SKILLS: Tuple[str, ...] = (
    "project-manager",
    "systems-engineer",
    "software-architect",
    "security-operations-engineer",
    "project-planner",
    "software-engineer",
    "software-test-engineer",
    "quality-reviewer",
    "ui-ux-designer",
)

REQUIRED_SKILL_H1: Tuple[str, ...] = (
    "# Purpose",
    "# Use This Skill When",
    "# Do Not Use This Skill When",
    "# Inputs",
    "# Workflow",
    "# Required Outputs",
    "# Mandatory Handoff Behavior",
    "# Guardrails",
    "# Quality Checks",
)

ROLE_TO_PREFIX: Dict[str, str] = {
    "project-manager": "PM-",
    "systems-engineer": "SE-",
    "software-architect": "ARCH-",
    "security-operations-engineer": "SEC-",
    "project-planner": "PLAN-",
    "software-engineer": "ENG-",
    "software-test-engineer": "TEST-",
    "quality-reviewer": "QR-",
    "ui-ux-designer": "UX-",
}

INSTRUCTION_WARN_LIMIT = 8000
INSTRUCTION_HARD_LIMIT = 10000
REGISTER_ROW_HARD_LIMIT = 100

HEADER_RE = re.compile(
    r"^\*\*(Artifact ID|Version|Date|Primary Owners?|Status):\*\*\s*(.+?)\s*$",
    re.MULTILINE,
)
ID_PREFIX_GROUP = (
    r"(?:OUT|DEC|ASM|RSK|SCN|RQ|IC|ACN|CMP|INT|ADR|DEP|WP|IMP|TC|FND|CHK"
    r"|GOV|STD|REG|DRL|REQ|ARC|PLN|VER|HND|PM|SE|ARCH|SEC|PLAN|ENG|TEST|QR|UX)"
)
TYPED_ID_RE = re.compile(rf"\b({ID_PREFIX_GROUP}-\d{{3}})\b")
ID_RANGE_RE = re.compile(
    rf"\b({ID_PREFIX_GROUP})-(\d{{3}})\s*(?:\.\.|–|-)\s*\1-(\d{{3}})\b"
)
HANDOFF_ID_RE = re.compile(r"^(?:PM|SE|ARCH|SEC|PLAN|ENG|TEST|QR|UX)-\d{3}$")

FORBIDDEN_SUFFIXES: Tuple[str, ...] = (
    ".dpapi",
    ".exe",
    ".dll",
    ".zip",
    ".bundle",
    ".pfx",
    ".p12",
)
FORBIDDEN_DIRS: Set[str] = {"venv", ".venv", "node_modules"}

SECRET_PATTERNS: Tuple[Tuple[str, re.Pattern[str]], ...] = (
    ("AWS access key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("GitHub token", re.compile(r"\bgh[pousr]_[A-Za-z0-9_]{20,}\b")),
    ("API secret token", re.compile(r"\bsk-(?:proj-)?[A-Za-z0-9]{20,}\b")),
    (
        "PEM private key",
        re.compile("-----BEGIN " + r"(?:RSA |EC |DSA |OPENSSH )?PRIVATE KEY-----"),
    ),
    (
        "Hardcoded credential",
        re.compile(
            r"(?i)\b(?:api_key|secret_key|access_token|password)\s*[:=]\s*[\"'][A-Za-z0-9_\-./+=]{12,}[\"']"
        ),
    ),
)

TRACE_LINE_RE = re.compile(r"^\s*#\s*@trace\s+(.+?)\s*$")
TRACE_START_RE = re.compile(
    r"^\s*#\s*@trace-region\s+(SEC:[A-Za-z0-9_.:-]+)\s*(.*?)\s*$"
)
TRACE_END_RE = re.compile(r"^\s*#\s*@end-trace-region\s+(SEC:[A-Za-z0-9_.:-]+)\s*$")


# @trace-region SEC:gfm-parser RQ-001, RQ-003, INT-001, ADR-003
def split_gfm_row(line: str) -> List[str]:
    """Split a GFM table row on unescaped pipes and unescape cell text."""
    s = line.strip()
    parts = re.split(r"(?<!\\)\|", s)
    if s.startswith("|"):
        parts = parts[1:]
    if s.endswith("|") and not s.endswith(r"\|"):
        parts = parts[:-1]
    return [c.strip().replace(r"\|", "|") for c in parts]


def is_sep_row(cells: Sequence[str]) -> bool:
    return bool(cells) and all(re.match(r"^:?-{3,}:?$", c) for c in cells)


def parse_markdown_tables(text: str) -> List[Tuple[List[str], List[Dict[str, str]]]]:
    """Extract GFM tables as (headers, row_dicts)."""
    lines = text.splitlines()
    tables: List[Tuple[List[str], List[Dict[str, str]]]] = []
    i = 0
    while i + 1 < len(lines):
        if "|" in lines[i] and "|" in lines[i + 1]:
            headers = split_gfm_row(lines[i])
            sep = split_gfm_row(lines[i + 1])
            if headers and len(headers) == len(sep) and is_sep_row(sep):
                rows: List[Dict[str, str]] = []
                i += 2
                while i < len(lines) and "|" in lines[i] and lines[i].strip():
                    cells = split_gfm_row(lines[i])
                    if not is_sep_row(cells):
                        padded = list(cells) + [""] * max(0, len(headers) - len(cells))
                        rows.append({headers[c]: padded[c] for c in range(len(headers))})
                    i += 1
                tables.append((headers, rows))
                continue
        i += 1
    return tables
# @end-trace-region SEC:gfm-parser


# @trace RQ-001, INT-001, CMP-001
def extract_typed_ids(text: str) -> Set[str]:
    """Extract typed IDs and expand ranges such as RQ-001..RQ-008 or WP-001–WP-006."""
    found: Set[str] = set(TYPED_ID_RE.findall(text))
    for m in ID_RANGE_RE.finditer(text):
        pfx, lo, hi = m.group(1), int(m.group(2)), int(m.group(3))
        if lo <= hi and (hi - lo) <= 200:
            found.update(f"{pfx}-{n:03d}" for n in range(lo, hi + 1))
    return found


# @trace RQ-001, INT-001, ADR-001
def parse_headers(text: str) -> Dict[str, str]:
    top = "\n".join(text.splitlines()[:20])
    out: Dict[str, str] = {}
    for k, v in HEADER_RE.findall(top):
        out["Primary Owner" if k == "Primary Owners" else k] = v.strip()
    return out


# @trace-region SEC:header-register-check RQ-001, INT-001, ADR-001, ADR-002
def validate_artifact_dir(
    project_dir: Path, label: str, errors: List[str]
) -> Dict[str, str]:
    """Validate 5-field headers and REG-001 Section 1 version/path sync."""
    texts: Dict[str, str] = {}
    versions: Dict[str, str] = {}
    for aid, rel_path in CANONICAL_ARTIFACTS.items():
        fname = Path(rel_path).name
        fpath = project_dir / fname
        if not fpath.is_file():
            errors.append(f"[{label}] Missing canonical artifact: {rel_path}")
            continue
        content = fpath.read_text(encoding="utf-8")
        texts[aid] = content
        hdrs = parse_headers(content)
        for req_k in REQUIRED_HEADER_KEYS:
            if not hdrs.get(req_k):
                errors.append(f"[{label}] {fname}: missing header field '{req_k}'")
        if hdrs.get("Artifact ID") and hdrs["Artifact ID"] != aid:
            errors.append(
                f"[{label}] {fname}: Artifact ID '{hdrs['Artifact ID']}' != '{aid}'"
            )
        if hdrs.get("Version"):
            versions[aid] = hdrs["Version"]

        tables = parse_markdown_tables(content)
        has_trace_col = False
        for thdrs, trows in tables:
            if len(trows) > REGISTER_ROW_HARD_LIMIT:
                errors.append(
                    f"[{label}] {fname}: table exceeds {REGISTER_ROW_HARD_LIMIT}-row cap ({len(trows)} rows)"
                )
            if "Trace Tags" in thdrs:
                has_trace_col = True
                for trow in trows:
                    row_id = trow.get(thdrs[0], "<row>").strip("` ")
                    if not extract_typed_ids(trow.get("Trace Tags", "")):
                        errors.append(
                            f"[{label}] {fname} ({row_id}): empty or invalid 'Trace Tags' cell"
                        )
        if not has_trace_col:
            errors.append(f"[{label}] {fname}: missing required 'Trace Tags' column (INT-006)")

    if "REG-001" in texts:
        reg_rows: Dict[str, Dict[str, str]] = {}
        for headers, rows in parse_markdown_tables(texts["REG-001"]):
            if "Artifact ID" in headers and "Current Version" in headers:
                for row in rows:
                    rid = row.get("Artifact ID", "").strip("` ")
                    if rid:
                        reg_rows[rid] = row
                break
        for aid, rel_path in CANONICAL_ARTIFACTS.items():
            if aid not in reg_rows:
                errors.append(f"[{label}] REG-001 Section 1 missing {aid}")
                continue
            rpath = reg_rows[aid].get("File Path", "").strip("` ")
            if rpath != rel_path:
                errors.append(
                    f"[{label}] REG-001 path mismatch for {aid}: '{rpath}' != '{rel_path}'"
                )
            rver = reg_rows[aid].get("Current Version", "").strip("` ")
            if aid in versions and rver != versions[aid]:
                errors.append(
                    f"[{label}] Version mismatch for {aid}: REG-001='{rver}' vs file='{versions[aid]}'"
                )
    return texts
# @end-trace-region SEC:header-register-check


# @trace-region SEC:handoff-check RQ-002, INT-002, ADR-001
def validate_handoffs(texts: Dict[str, str], errors: List[str]) -> Set[str]:
    """Validate REG-001 Section 2 ledger and 11-section STD-001 packages in HND-001."""
    reg_text, hnd_text = texts.get("REG-001", ""), texts.get("HND-001", "")
    if not reg_text or not hnd_text:
        return set()

    if "next responsible role" not in reg_text.lower():
        errors.append("REG-001 Section 2 missing 'Next Responsible Role' callout")

    ledger_ids: List[str] = []
    has_active = False
    for headers, rows in parse_markdown_tables(reg_text):
        if "Handoff ID" in headers and "Status" in headers:
            for row in rows:
                hid = row.get("Handoff ID", "").strip("` ")
                st = row.get("Status", "").lower()
                if not HANDOFF_ID_RE.match(hid):
                    errors.append(f"REG-001 invalid Handoff ID '{hid}'")
                    continue
                ledger_ids.append(hid)
                if any(k in st for k in ("in progress", "current", "staged", "action required")):
                    has_active = True
            break

    if not ledger_ids:
        errors.append("REG-001 Section 2 Active Handoff Ledger is empty")
    elif not has_active:
        errors.append("REG-001 Section 2 has no active/staged handoff")

    meta_keys = (
        "Handoff ID",
        "Title",
        "From role",
        "To role",
        "Date / artifact baseline",
    )
    archived: Set[str] = set()
    for block in re.split(r"(?m)^## Handoff Package\b.*$", hnd_text)[1:]:
        meta: Dict[str, str] = {}
        for mk in meta_keys:
            m = re.search(rf"^\*\*{re.escape(mk)}:\*\*\s*(.+?)\s*$", block, re.MULTILINE)
            if not m:
                errors.append(f"HND-001 handoff missing metadata '{mk}'")
            else:
                meta[mk] = m.group(1).strip()
        hid = meta.get("Handoff ID", "").strip("` ")
        if hid:
            if not HANDOFF_ID_RE.match(hid):
                errors.append(f"HND-001 invalid Handoff ID '{hid}'")
            if hid in archived:
                errors.append(f"HND-001 duplicate Handoff ID '{hid}'")
            archived.add(hid)
            to_role = meta.get("To role", "")
            for rname, pfx in ROLE_TO_PREFIX.items():
                if re.match(rf"^`?{re.escape(rname)}`?\b", to_role) and not hid.startswith(pfx):
                    errors.append(f"HND-001 {hid}: prefix mismatch for role '{rname}'")
        label = hid or "<unknown>"
        for sec in range(1, 12):
            if not re.search(rf"(?m)^### {sec}\.\s+.+$", block):
                errors.append(f"HND-001 {label}: missing STD-001 Section {sec}")
        sec5 = re.search(r"(?ms)^### 5\.\s+Scope\b(.*?)(?=^### 6\.|\Z)", block)
        if sec5 and ("Included" not in sec5.group(1) or "Excluded" not in sec5.group(1)):
            errors.append(f"HND-001 {label}: Section 5 Scope must include Included and Excluded")

    for hid in ledger_ids:
        if hid not in archived:
            errors.append(f"Handoff '{hid}' in REG-001 missing from HND-001")
    for hid in sorted(archived):
        if hid not in set(ledger_ids):
            errors.append(f"Handoff '{hid}' in HND-001 missing from REG-001 Section 2")
    return archived
# @end-trace-region SEC:handoff-check


# @trace-region SEC:traceability-check RQ-003, RQ-008, INT-001, ADR-003
def validate_traceability(
    texts: Dict[str, str], handoff_ids: Set[str], errors: List[str]
) -> Set[str]:
    """Validate bidirectional RTM links, bounded WPs, ADR options/trade-offs, and IDs."""
    defined: Set[str] = set(CANONICAL_ARTIFACTS.keys()) | set(handoff_ids)
    if len(texts) < len(CANONICAL_ARTIFACTS):
        return defined

    defined_rqs: Set[str] = set()
    for aid in ("GOV-001", "DRL-001", "REQ-001", "ARC-001", "PLN-001", "VER-001"):
        for headers, rows in parse_markdown_tables(texts[aid]):
            if headers and "ID" in headers[0] and "Owning Component" not in (headers[1] if len(headers) > 1 else ""):
                for row in rows:
                    rid = row.get(headers[0], "").strip("` ")
                    if TYPED_ID_RE.fullmatch(rid):
                        defined.add(rid)
                        if aid == "REQ-001" and rid.startswith("RQ-"):
                            defined_rqs.add(rid)

    arc_text = texts["ARC-001"]
    adrs = list(re.finditer(r"(?m)^### (ADR-\d{3})\b.*$", arc_text))
    if not adrs:
        errors.append("ARC-001 Section 4 has no ADR-### entries")
    for i, m in enumerate(adrs):
        adr_id = m.group(1)
        defined.add(adr_id)
        body = arc_text[m.start() : (adrs[i + 1].start() if i + 1 < len(adrs) else len(arc_text))]
        opts = re.findall(r"(?m)^\s*(?:[1-9]\.|-\s*\*\*Option\s+[A-Z])", body)
        if len(opts) < 2 and not ("Option A" in body and "Option B" in body):
            errors.append(f"ARC-001 {adr_id}: requires >= 2 options")
        if not (("Pros:" in body and "Cons:" in body) or "trade-off" in body.lower()):
            errors.append(f"ARC-001 {adr_id}: requires explicit trade-offs (Pros/Cons)")

    cmp_rqs: Set[str] = set()
    for headers, rows in parse_markdown_tables(arc_text):
        if "Component ID" in headers and "Covered Requirements" in headers:
            for row in rows:
                cid = row.get("Component ID", "").strip("` ")
                refs = extract_typed_ids(row.get("Covered Requirements", ""))
                rqs = {r for r in refs if r.startswith("RQ-")}
                if not rqs:
                    errors.append(f"ARC-001 {cid}: covers 0 RQ-### requirements")
                for ref in refs:
                    if ref not in defined:
                        errors.append(f"ARC-001 {cid}: undefined ID '{ref}'")
                cmp_rqs.update(rqs)

    for rq in sorted(defined_rqs - cmp_rqs):
        errors.append(f"REQ-001 {rq}: unowned in ARC-001 Component Ownership table")

    rtm_rqs: Set[str] = set()
    for headers, rows in parse_markdown_tables(texts["REQ-001"]):
        if len(headers) >= 5 and headers[0] == "Req ID" and "Owning Component" in headers[1]:
            for row in rows:
                rq = row.get("Req ID", "").strip("` ")
                rtm_rqs.add(rq)
                if rq not in defined_rqs:
                    errors.append(f"REQ-001 RTM cites undefined '{rq}'")
                for col, pfx in ((headers[1], "CMP-"), (headers[2], "ADR-"), (headers[3], "WP-"), (headers[4], "TC-")):
                    refs = extract_typed_ids(row.get(col, ""))
                    if not any(r.startswith(pfx) for r in refs):
                        errors.append(f"REQ-001 RTM {rq}: missing {pfx}### in '{col}'")
                    for ref in refs:
                        if ref not in defined:
                            errors.append(f"REQ-001 RTM {rq}: undefined ID '{ref}' in '{col}'")

    for rq in sorted(defined_rqs - rtm_rqs):
        errors.append(f"REQ-001 {rq}: missing from Section 4 RTM")

    for headers, rows in parse_markdown_tables(texts["PLN-001"]):
        if "Work Package ID" in headers and "Traceability" in headers:
            sc_col = next((h for h in headers if "Scope" in h), "")
            ac_col = next((h for h in headers if "Acceptance Criteria" in h), "")
            for row in rows:
                wp = row.get("Work Package ID", "").strip("` ")
                refs = extract_typed_ids(row.get("Traceability", ""))
                if not any(r.startswith(("RQ-", "ADR-", "RSK-", "FND-")) for r in refs):
                    errors.append(f"PLN-001 {wp}: orphan work package lacks RQ/ADR/RSK/FND trace")
                for ref in refs:
                    if ref not in defined:
                        errors.append(f"PLN-001 {wp}: undefined ID '{ref}'")
                sc = row.get(sc_col, "")
                if not (("In:" in sc or "Included" in sc) and ("Out:" in sc or "Excluded" in sc)):
                    errors.append(f"PLN-001 {wp}: Bounded Scope must include both In and Out")
                if not row.get(ac_col, "").strip():
                    errors.append(f"PLN-001 {wp}: missing Testable Acceptance Criteria")

    link_cols = (
        ("DRL-001", "Linked Artifacts"),
        ("REQ-001", "Source / Scenario"),
        ("REQ-001", "Affected Requirements"),
        ("PLN-001", "Upstream Blocker (`DEC-###` / `WP-###` / External)"),
        ("PLN-001", "Blocked Work Package(s)"),
        ("PLN-001", "Work Package"),
        ("PLN-001", "Handoff ID"),
        ("VER-001", "Linked Req / Contract"),
    )
    for aid, col in link_cols:
        for headers, rows in parse_markdown_tables(texts[aid]):
            if col in headers:
                for row in rows:
                    rid = row.get(headers[0], "<row>").strip("` ")
                    for ref in extract_typed_ids(row.get(col, "")):
                        if ref not in defined:
                            errors.append(f"{aid} {rid}: undefined ID '{ref}' in '{col}'")

    for aid, content in texts.items():
        for headers, rows in parse_markdown_tables(content):
            if "Trace Tags" in headers:
                for row in rows:
                    rid = row.get(headers[0], "<row>").strip("` ")
                    for ref in extract_typed_ids(row.get("Trace Tags", "")):
                        if ref not in defined:
                            errors.append(f"{aid} {rid}: undefined ID '{ref}' in 'Trace Tags'")
    return defined
# @end-trace-region SEC:traceability-check


# @trace-region SEC:budget-skills-hygiene RQ-001, IC-001, INT-001, ADR-001, CMP-001
def validate_budget_and_skills(
    root: Path, errors: List[str], warnings: List[str]
) -> None:
    instr = root / "project" / "PROJECT_INSTRUCTIONS.md"
    if not instr.is_file():
        errors.append("Missing required file: project/PROJECT_INSTRUCTIONS.md")
    else:
        n = len(instr.read_text(encoding="utf-8"))
        if n >= INSTRUCTION_HARD_LIMIT:
            errors.append(
                f"project/PROJECT_INSTRUCTIONS.md ({n} chars) exceeds {INSTRUCTION_HARD_LIMIT}-char cap"
            )
        elif n > INSTRUCTION_WARN_LIMIT:
            warnings.append(
                f"project/PROJECT_INSTRUCTIONS.md ({n} chars) exceeds {INSTRUCTION_WARN_LIMIT}-char warning limit"
            )

    bfile = root / "bootstrap.md"
    if bfile.is_file():
        top = "\n".join(bfile.read_text(encoding="utf-8").splitlines()[:25])
        if "Normative Precedence Notice" not in top or "STD-001" not in top:
            errors.append("bootstrap.md missing Normative Precedence Notice citing STD-001")

    skills_dir = root / "skills"
    if skills_dir.is_dir():
        for role in EXPECTED_SKILLS:
            sfile = skills_dir / role / "SKILL.md"
            if not sfile.is_file():
                errors.append(f"Missing skill file: skills/{role}/SKILL.md")
                continue
            txt = sfile.read_text(encoding="utf-8")
            fm = re.match(r"^---\r?\n(.*?)\r?\n---\r?\n", txt, re.DOTALL)
            if not fm:
                errors.append(f"skills/{role}/SKILL.md: missing YAML frontmatter")
            else:
                nm = re.search(r"(?m)^name:\s*(\S+)\s*$", fm.group(1))
                if not nm or nm.group(1) != role:
                    errors.append(f"skills/{role}/SKILL.md: invalid frontmatter name")
                if not re.search(r"(?m)^description:\s*.+", fm.group(1)):
                    errors.append(f"skills/{role}/SKILL.md: missing description")
            h1s = tuple(re.findall(r"(?m)^# [^\r\n]+", txt))
            if h1s != REQUIRED_SKILL_H1:
                errors.append(f"skills/{role}/SKILL.md: 9-heading contract mismatch")
            if "STD-001" not in txt:
                errors.append(f"skills/{role}/SKILL.md: missing STD-001 reference")
            if "REG-001" not in txt or "02-artifact-register.md" not in txt:
                errors.append(f"skills/{role}/SKILL.md: missing explicit REG-001 reference")
            if "HND-001" not in txt or "08-handoff-packages.md" not in txt:
                errors.append(f"skills/{role}/SKILL.md: missing explicit HND-001 reference")


def list_workspace_files(root: Path) -> List[Path]:
    if (root / ".git").exists():
        try:
            proc = subprocess.run(
                ["git", "-C", str(root), "ls-files", "--cached", "--others", "--exclude-standard"],
                capture_output=True,
                text=True,
                check=True,
                timeout=5,
            )
            return [
                root / r.strip()
                for r in proc.stdout.splitlines()
                if r.strip() and (root / r.strip()).is_file()
            ]
        except (OSError, subprocess.SubprocessError):
            pass
    return [
        p
        for p in root.rglob("*")
        if p.is_file()
        and ".git" not in p.parts
        and "__pycache__" not in p.parts
        and ".obsidian" not in p.parts
    ]


def validate_hygiene_and_traces(
    root: Path, defined_ids: Set[str], check_traces: bool, errors: List[str]
) -> None:
    for fpath in sorted(list_workspace_files(root)):
        rel_parts = fpath.relative_to(root).parts
        if ".obsidian" in rel_parts[:-1]:
            continue
        rel = fpath.relative_to(root).as_posix()
        if set(rel_parts[:-1]) & FORBIDDEN_DIRS:
            errors.append(f"Forbidden directory in workspace: {rel}")
            continue
        if fpath.name.startswith(".aider"):
            errors.append(f"Forbidden .aider scratch file: {rel}")
            continue
        if any(fpath.name.lower().endswith(sfx) for sfx in FORBIDDEN_SUFFIXES):
            errors.append(f"Forbidden binary/DPAPI/archive file: {rel}")
            continue

        try:
            txt = fpath.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue

        for label, pat in SECRET_PATTERNS:
            if pat.search(txt):
                errors.append(f"Potential secret ({label}) in {rel}")

        if check_traces and fpath.suffix == ".py":
            lines = txt.splitlines()
            open_reg: Dict[str, Tuple[int, Set[str]]] = {}
            closed_spans: List[Tuple[int, int]] = []
            trace_lines: Set[int] = set()
            for lineno, line in enumerate(lines, 1):
                ms = TRACE_START_RE.match(line)
                if ms:
                    rid, tail = ms.group(1), ms.group(2)
                    if rid in open_reg:
                        errors.append(f"{rel}:{lineno}: duplicate @trace-region '{rid}'")
                    r_refs = extract_typed_ids(tail)
                    if not r_refs:
                        errors.append(f"{rel}:{lineno}: @trace-region '{rid}' missing trace IDs")
                    open_reg[rid] = (lineno, r_refs)
                    for ref in r_refs:
                        if ref not in defined_ids:
                            errors.append(f"{rel}:{lineno}: undefined trace ID '{ref}'")
                    continue
                me = TRACE_END_RE.match(line)
                if me:
                    rid = me.group(1)
                    if rid not in open_reg:
                        errors.append(f"{rel}:{lineno}: unmatched @end-trace-region '{rid}'")
                    else:
                        sl, r_refs = open_reg.pop(rid)
                        if any(ref in defined_ids for ref in r_refs):
                            closed_spans.append((sl, lineno))
                    continue
                mt = TRACE_LINE_RE.match(line)
                if mt:
                    refs = extract_typed_ids(mt.group(1))
                    if not refs:
                        errors.append(f"{rel}:{lineno}: empty @trace tag")
                    elif any(ref in defined_ids for ref in refs):
                        trace_lines.add(lineno)
                    for ref in refs:
                        if ref not in defined_ids:
                            errors.append(f"{rel}:{lineno}: undefined trace ID '{ref}'")
            for rid, (sl, _) in open_reg.items():
                errors.append(f"{rel}:{sl}: unclosed @trace-region '{rid}'")

            try:
                tree = ast.parse(txt, filename=rel)
            except SyntaxError as exc:
                errors.append(f"{rel}:{exc.lineno or 1}: Python syntax error: {exc.msg}")
                continue

            first_code = next(
                (
                    s.lineno
                    for s in tree.body
                    if not (
                        isinstance(s, ast.Expr)
                        and isinstance(getattr(s, "value", None), ast.Constant)
                        and isinstance(s.value.value, str)
                    )
                ),
                len(lines) + 1,
            )
            if not any(ln < first_code for ln in trace_lines):
                errors.append(f"{rel}:1: untagged module (missing module-level # @trace)")

            def _has_direct_trace(node: ast.AST) -> bool:
                decs = getattr(node, "decorator_list", [])
                start = min([node.lineno] + [d.lineno for d in decs])
                k = start - 1
                while k >= 1 and lines[k - 1].strip().startswith("#"):
                    if k in trace_lines:
                        return True
                    k -= 1
                return False

            def _in_region(lineno: int) -> bool:
                return any(lo <= lineno <= hi for lo, hi in closed_spans)

            for node in tree.body:
                if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    if not node.name.startswith("_") and not (
                        _in_region(node.lineno) or _has_direct_trace(node)
                    ):
                        errors.append(
                            f"{rel}:{node.lineno}: untagged public symbol '{node.name}'"
                        )
                elif isinstance(node, ast.ClassDef) and not node.name.startswith("_"):
                    cls_tagged = _in_region(node.lineno) or _has_direct_trace(node)
                    if not cls_tagged:
                        errors.append(
                            f"{rel}:{node.lineno}: untagged public symbol '{node.name}'"
                        )
                    for sub in node.body:
                        if isinstance(
                            sub, (ast.FunctionDef, ast.AsyncFunctionDef)
                        ) and not sub.name.startswith("_"):
                            if not (
                                cls_tagged or _in_region(sub.lineno) or _has_direct_trace(sub)
                            ):
                                errors.append(
                                    f"{rel}:{sub.lineno}: untagged public symbol '{node.name}.{sub.name}'"
                                )
# @end-trace-region SEC:budget-skills-hygiene


# @trace RQ-001, CMP-001, INT-001, WP-001, TC-001
def validate_workspace(root: Path, check_code_traces: bool = False) -> Dict[str, object]:
    errors: List[str] = []
    warnings: List[str] = []
    checks = 5

    texts = validate_artifact_dir(root / "project", "project", errors)
    tmpl_dir = root / "templates" / "project"
    if tmpl_dir.is_dir():
        checks += 1
        tmpl_texts = validate_artifact_dir(tmpl_dir, "templates/project", errors)
        tmpl_h_ids = validate_handoffs(tmpl_texts, errors)
        validate_traceability(tmpl_texts, tmpl_h_ids, errors)
        if not (tmpl_dir / "PROJECT_INSTRUCTIONS.md").is_file():
            errors.append("[templates/project] Missing PROJECT_INSTRUCTIONS.md")

    h_ids = validate_handoffs(texts, errors)
    defined = validate_traceability(texts, h_ids, errors)
    validate_budget_and_skills(root, errors, warnings)
    if check_code_traces:
        checks += 1
    validate_hygiene_and_traces(root, defined, check_code_traces, errors)

    return {
        "status": "ok" if not errors else "error",
        "checks_run": checks,
        "errors": errors,
        "warnings": warnings,
    }


# @trace RQ-001, CMP-001, INT-001, WP-001, TC-001
def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Validate a projectOS workspace.")
    parser.add_argument("--root", default=".", help="Workspace root directory.")
    parser.add_argument("--json", action="store_true", dest="as_json", help="Emit JSON.")
    parser.add_argument("--check-code-traces", action="store_true", help="Check @trace tags.")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    if not root.is_dir():
        msg = f"Invalid workspace root: {args.root}"
        if args.as_json:
            print(json.dumps({"status": "error", "checks_run": 0, "errors": [msg], "warnings": []}))
        else:
            print(f"ERROR: {msg}", file=sys.stderr)
        return 2

    report = validate_workspace(root, check_code_traces=args.check_code_traces)
    if args.as_json:
        print(json.dumps(report, indent=2))
    else:
        print(
            f"projectOS validation: {str(report['status']).upper()} "
            f"(checks={report['checks_run']}, errors={len(report['errors'])}, warnings={len(report['warnings'])})"
        )
        for w in report["warnings"]:
            print(f"  WARN: {w}")
        for e in report["errors"]:
            print(f"  FAIL: {e}")
    return 0 if report["status"] == "ok" else 1


if __name__ == "__main__":
    sys.exit(main())
