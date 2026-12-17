#!/usr/bin/env python3
# @trace OUT-001, DEC-001, ADR-001, SCN-001, RQ-001, CMP-001, INT-001, WP-001, IMP-000, TC-001, CHK-001
"""Zero-dependency cross-register and AST source traceability graph CLI (CMP-001 / INT-001)."""

from __future__ import annotations

import argparse
import ast
import json
import re
import sys
from collections import deque
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Set, Tuple

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools import validate_projectos

PREFIX_KIND: Dict[str, str] = {
    "GOV": "artifact",
    "STD": "artifact",
    "REG": "artifact",
    "DRL": "artifact",
    "REQ": "artifact",
    "ARC": "artifact",
    "PLN": "artifact",
    "VER": "artifact",
    "HND": "artifact",
    "OUT": "outcome",
    "DEC": "decision",
    "ASM": "assumption",
    "RSK": "risk",
    "SCN": "scenario",
    "RQ": "requirement",
    "IC": "constraint",
    "ACN": "concern",
    "CMP": "component",
    "INT": "contract",
    "ADR": "adr",
    "DEP": "dependency",
    "WP": "work_package",
    "IMP": "implementation",
    "TC": "test_case",
    "FND": "finding",
    "CHK": "check",
    "PM": "handoff",
    "SE": "handoff",
    "ARCH": "handoff",
    "SEC": "handoff",
    "PLAN": "handoff",
    "ENG": "handoff",
    "TEST": "handoff",
    "QR": "handoff",
    "UX": "handoff",
}

KIND_RANK: Dict[str, int] = {
    "outcome": 0,
    "decision": 1,
    "assumption": 1,
    "risk": 1,
    "adr": 2,
    "concern": 2,
    "scenario": 2,
    "constraint": 2,
    "requirement": 3,
    "component": 4,
    "contract": 4,
    "dependency": 4,
    "work_package": 5,
    "handoff": 5,
    "implementation": 5,
    "module": 6,
    "section": 6,
    "class": 7,
    "function": 7,
    "method": 7,
    "test_case": 8,
    "finding": 8,
    "check": 8,
}

STRICT_REF_COLUMNS: Set[str] = {
    "Trace Tags",
    "Covered Requirements",
    "Owning Component (`ARC-001`)",
    "Governing ADR (`ARC-001`)",
    "Planned Work Package (`PLN-001`)",
    "Verification Case (`VER-001`)",
    "Traceability",
    "Linked Artifacts",
    "Source / Scenario",
    "Affected Requirements",
    "Upstream Blocker (`DEC-###` / `WP-###` / External)",
    "Blocked Work Package(s)",
    "Work Package",
    "Handoff ID",
    "Linked Req / Contract",
}


# @trace-region SEC:graph-indexer RQ-001, CMP-001, INT-001, ADR-001, WP-001
def _id_kind(typed_id: str) -> str:
    return PREFIX_KIND.get(typed_id.split("-", 1)[0], "record")


def _add_node(
    nodes: Dict[str, Dict[str, object]],
    node_id: str,
    kind: str,
    label: str,
    **extra: object,
) -> None:
    if node_id not in nodes:
        entry: Dict[str, object] = {"id": node_id, "kind": kind, "label": label}
        entry.update(extra)
        nodes[node_id] = entry


def _add_edge(edges: Set[Tuple[str, str, str]], src: str, dst: str, rel: str) -> None:
    if src and dst and src != dst:
        edges.add((src, dst, rel))


def _index_registers(
    root: Path,
    nodes: Dict[str, Dict[str, object]],
    edges: Set[Tuple[str, str, str]],
    errors: List[str],
) -> Set[str]:
    texts: Dict[str, str] = {}
    project_dir = root / "project"
    for aid, rel_path in validate_projectos.CANONICAL_ARTIFACTS.items():
        fpath = project_dir / Path(rel_path).name
        if not fpath.is_file():
            errors.append(f"Missing canonical artifact: {rel_path}")
            continue
        txt = fpath.read_text(encoding="utf-8")
        texts[aid] = txt
        hdrs = validate_projectos.parse_headers(txt)
        _add_node(nodes, aid, "artifact", f"{aid} ({hdrs.get('Version', 'v?')})", file=rel_path)

    defined: Set[str] = set(texts.keys())
    for aid, txt in texts.items():
        rel_path = validate_projectos.CANONICAL_ARTIFACTS[aid]
        for headers, rows in validate_projectos.parse_markdown_tables(txt):
            if not headers:
                continue
            is_rtm = headers[0] == "Req ID" and len(headers) > 1 and "Owning Component" in headers[1]
            for row in rows:
                raw_id = row.get(headers[0], "").strip("` ")
                if validate_projectos.TYPED_ID_RE.fullmatch(raw_id) and not is_rtm:
                    defined.add(raw_id)
                    lbl = (
                        row.get("Title")
                        or row.get("Outcome")
                        or row.get("Topic / Conflict")
                        or row.get("Component Name")
                        or row.get("Interface Name")
                        or row.get("Canonical Artifact")
                        or raw_id
                    )
                    _add_node(nodes, raw_id, _id_kind(raw_id), str(lbl)[:80], artifact=aid, file=rel_path)
                    _add_edge(edges, aid, raw_id, "defines")

        if aid == "ARC-001":
            adrs = list(re.finditer(r"(?m)^### (ADR-\d{3}):?\s*(.*)$", txt))
            for idx, m in enumerate(adrs):
                adr_id, adr_title = m.group(1), m.group(2).strip()
                defined.add(adr_id)
                _add_node(nodes, adr_id, "adr", adr_title[:80] or adr_id, artifact=aid, file=rel_path)
                _add_edge(edges, aid, adr_id, "defines")
                end_pos = adrs[idx + 1].start() if idx + 1 < len(adrs) else len(txt)
                for ref in validate_projectos.extract_typed_ids(txt[m.start() : end_pos]):
                    _add_edge(edges, adr_id, ref, "references")

        if aid == "HND-001":
            for blk in re.split(r"(?m)^## Handoff Package\b.*$", txt)[1:]:
                m_id = re.search(r"^\*\*Handoff ID:\*\*\s*(.+?)\s*$", blk, re.MULTILINE)
                m_title = re.search(r"^\*\*Title:\*\*\s*(.+?)\s*$", blk, re.MULTILINE)
                if m_id:
                    hid = m_id.group(1).strip("` ")
                    if validate_projectos.HANDOFF_ID_RE.match(hid):
                        defined.add(hid)
                        _add_node(
                            nodes,
                            hid,
                            "handoff",
                            (m_title.group(1).strip()[:80] if m_title else hid),
                            artifact=aid,
                            file=rel_path,
                        )
                        _add_edge(edges, aid, hid, "defines")

    for aid, txt in texts.items():
        for headers, rows in validate_projectos.parse_markdown_tables(txt):
            if not headers:
                continue
            for row in rows:
                raw_id = row.get(headers[0], "").strip("` ")
                src_id = raw_id if raw_id in defined else aid
                for col in headers[1:]:
                    rel_kind = "trace_tag" if col == "Trace Tags" else "references"
                    for ref in validate_projectos.extract_typed_ids(row.get(col, "")):
                        if ref in defined:
                            _add_edge(edges, src_id, ref, rel_kind)
                        elif col in STRICT_REF_COLUMNS:
                            errors.append(f"{aid} {src_id}: undefined ID '{ref}' in '{col}'")
    return defined


def _collect_calls(body: Sequence[ast.stmt]) -> List[Tuple[Optional[str], str]]:
    calls: List[Tuple[Optional[str], str]] = []
    for stmt in body:
        for sub in ast.walk(stmt):
            if isinstance(sub, ast.Call):
                fn = sub.func
                if isinstance(fn, ast.Name):
                    calls.append((None, fn.id))
                elif isinstance(fn, ast.Attribute) and isinstance(fn.value, ast.Name):
                    calls.append((fn.value.id, fn.attr))
    return calls


def _index_python_sources(
    root: Path,
    defined_ids: Set[str],
    nodes: Dict[str, Dict[str, object]],
    edges: Set[Tuple[str, str, str]],
    orphans: List[str],
    errors: List[str],
) -> None:
    py_files = [
        p for p in sorted(validate_projectos.list_workspace_files(root)) if p.suffix == ".py"
    ]
    mod_by_dotted: Dict[str, str] = {}
    mod_rel_by_dotted: Dict[str, str] = {}
    sym_lookup: Dict[Tuple[str, str], str] = {}
    deferred_calls: List[
        Tuple[str, str, Optional[str], Dict[str, Tuple[str, Optional[str]]], List[Tuple[Optional[str], str]]]
    ] = []
    deferred_imports: List[Tuple[str, str]] = []

    for fpath in py_files:
        rel = fpath.relative_to(root).as_posix()
        dotted = rel[:-3].replace("/", ".")
        if dotted.endswith(".__init__"):
            dotted = dotted[: -len(".__init__")]
        mod_id = f"MOD:{rel}"
        mod_by_dotted[dotted] = mod_id
        mod_rel_by_dotted[dotted] = rel
        _add_node(nodes, mod_id, "module", rel, file=rel)

        txt = fpath.read_text(encoding="utf-8")
        lines = txt.splitlines()
        line_traces: Dict[int, Set[str]] = {}
        open_reg: Dict[str, Tuple[int, Set[str]]] = {}
        regions: List[Tuple[str, int, int, Set[str]]] = []

        for lineno, line in enumerate(lines, 1):
            ms = validate_projectos.TRACE_START_RE.match(line)
            if ms:
                raw_sec, tail = ms.group(1), ms.group(2)
                if raw_sec in open_reg:
                    errors.append(f"{rel}:{lineno}: duplicate @trace-region '{raw_sec}'")
                refs = validate_projectos.extract_typed_ids(tail)
                if not refs:
                    errors.append(f"{rel}:{lineno}: @trace-region '{raw_sec}' missing trace IDs")
                for r in refs:
                    if r not in defined_ids:
                        errors.append(f"{rel}:{lineno}: undefined trace ID '{r}'")
                open_reg[raw_sec] = (lineno, refs)
                continue
            me = validate_projectos.TRACE_END_RE.match(line)
            if me:
                raw_sec = me.group(1)
                if raw_sec not in open_reg:
                    errors.append(f"{rel}:{lineno}: unmatched @end-trace-region '{raw_sec}'")
                else:
                    sl, refs = open_reg.pop(raw_sec)
                    cname = raw_sec[4:] if raw_sec.startswith("SEC:") else raw_sec
                    sec_id = f"SEC:{rel}:{cname}"
                    regions.append((sec_id, sl, lineno, refs))
                    _add_node(
                        nodes, sec_id, "section", f"{rel}#{cname}", file=rel, start_line=sl, end_line=lineno
                    )
                    _add_edge(edges, mod_id, sec_id, "contains")
                    for r in refs:
                        if r in defined_ids:
                            _add_edge(edges, sec_id, r, "traces")
                continue
            mt = validate_projectos.TRACE_LINE_RE.match(line)
            if mt:
                refs = validate_projectos.extract_typed_ids(mt.group(1))
                if not refs:
                    errors.append(f"{rel}:{lineno}: empty @trace tag")
                else:
                    line_traces[lineno] = refs
                for r in refs:
                    if r not in defined_ids:
                        errors.append(f"{rel}:{lineno}: undefined trace ID '{r}'")

        for raw_sec, (sl, _) in open_reg.items():
            errors.append(f"{rel}:{sl}: unclosed @trace-region '{raw_sec}'")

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
        mod_refs: Set[str] = set()
        for ln, refs in line_traces.items():
            if ln < first_code:
                mod_refs.update(r for r in refs if r in defined_ids)
        if not mod_refs:
            orphans.append(f"{mod_id} (untagged module)")
        for r in mod_refs:
            _add_edge(edges, mod_id, r, "traces")

        imports: Dict[str, Tuple[str, Optional[str]]] = {}
        for stmt in tree.body:
            if isinstance(stmt, ast.Import):
                for alias in stmt.names:
                    as_key = alias.asname or alias.name.split(".")[0]
                    imports[as_key] = (alias.name, None)
                    deferred_imports.append((mod_id, alias.name))
            elif isinstance(stmt, ast.ImportFrom) and stmt.module:
                for alias in stmt.names:
                    as_key = alias.asname or alias.name
                    full_mod = f"{stmt.module}.{alias.name}"
                    imports[as_key] = (stmt.module, alias.name)
                    deferred_imports.append((mod_id, full_mod))
                    deferred_imports.append((mod_id, stmt.module))

        def _direct_refs(node: ast.AST) -> Set[str]:
            decs = getattr(node, "decorator_list", [])
            start = min([node.lineno] + [d.lineno for d in decs])
            acc: Set[str] = set()
            k = start - 1
            while k >= 1 and lines[k - 1].strip().startswith("#"):
                if k in line_traces:
                    acc.update(r for r in line_traces[k] if r in defined_ids)
                k -= 1
            return acc

        def _enclosing_regions(lineno: int) -> List[Tuple[str, Set[str]]]:
            return [(sid, rfs) for sid, lo, hi, rfs in regions if lo <= lineno <= hi]

        for node in tree.body:
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                sym_id = f"SYM:{rel}:{node.name}"
                sym_lookup[(rel, node.name)] = sym_id
                _add_node(nodes, sym_id, "function", f"{rel}:{node.name}", file=rel, line=node.lineno)
                _add_edge(edges, mod_id, sym_id, "contains")
                s_refs = _direct_refs(node)
                for sec_id, rfs in _enclosing_regions(node.lineno):
                    _add_edge(edges, sec_id, sym_id, "contains")
                    s_refs.update(r for r in rfs if r in defined_ids)
                if not s_refs and not node.name.startswith("_"):
                    orphans.append(f"{sym_id} (untagged public function)")
                for r in s_refs:
                    _add_edge(edges, sym_id, r, "traces")
                deferred_calls.append((sym_id, rel, None, imports, _collect_calls(node.body)))

            elif isinstance(node, ast.ClassDef):
                cls_id = f"SYM:{rel}:{node.name}"
                sym_lookup[(rel, node.name)] = cls_id
                _add_node(nodes, cls_id, "class", f"{rel}:{node.name}", file=rel, line=node.lineno)
                _add_edge(edges, mod_id, cls_id, "contains")
                c_refs = _direct_refs(node)
                for sec_id, rfs in _enclosing_regions(node.lineno):
                    _add_edge(edges, sec_id, cls_id, "contains")
                    c_refs.update(r for r in rfs if r in defined_ids)
                if not c_refs and not node.name.startswith("_"):
                    orphans.append(f"{cls_id} (untagged public class)")
                for r in c_refs:
                    _add_edge(edges, cls_id, r, "traces")

                for sub in node.body:
                    if isinstance(sub, (ast.FunctionDef, ast.AsyncFunctionDef)):
                        qname = f"{node.name}.{sub.name}"
                        m_id = f"SYM:{rel}:{qname}"
                        sym_lookup[(rel, qname)] = m_id
                        _add_node(nodes, m_id, "method", f"{rel}:{qname}", file=rel, line=sub.lineno)
                        _add_edge(edges, cls_id, m_id, "contains")
                        m_refs = _direct_refs(sub) | set(c_refs)
                        for sec_id, rfs in _enclosing_regions(sub.lineno):
                            _add_edge(edges, sec_id, m_id, "contains")
                            m_refs.update(r for r in rfs if r in defined_ids)
                        if not m_refs and not node.name.startswith("_") and not sub.name.startswith("_"):
                            orphans.append(f"{m_id} (untagged public method)")
                        for r in m_refs:
                            _add_edge(edges, m_id, r, "traces")
                        deferred_calls.append((m_id, rel, node.name, imports, _collect_calls(sub.body)))

    for src_mod, target_dotted in deferred_imports:
        if target_dotted in mod_by_dotted:
            _add_edge(edges, src_mod, mod_by_dotted[target_dotted], "imports")

    for caller_id, rel, cls_name, imports, call_list in deferred_calls:
        for obj_name, func_name in call_list:
            target_sym: Optional[str] = None
            if obj_name is None:
                target_sym = sym_lookup.get((rel, func_name))
                if not target_sym and func_name in imports:
                    imp_mod, imp_sym = imports[func_name]
                    t_rel = mod_rel_by_dotted.get(imp_mod)
                    if t_rel and imp_sym:
                        target_sym = sym_lookup.get((t_rel, imp_sym))
            elif obj_name == "self" and cls_name:
                target_sym = sym_lookup.get((rel, f"{cls_name}.{func_name}"))
            elif obj_name in imports:
                imp_mod, imp_sym = imports[obj_name]
                cand_dotted = f"{imp_mod}.{imp_sym}" if imp_sym else imp_mod
                t_rel = mod_rel_by_dotted.get(cand_dotted) or mod_rel_by_dotted.get(imp_mod)
                if t_rel:
                    target_sym = sym_lookup.get((t_rel, func_name)) or (
                        sym_lookup.get((t_rel, f"{imp_sym}.{func_name}")) if imp_sym else None
                    )
            if target_sym:
                _add_edge(edges, caller_id, target_sym, "calls")


def build_trace_graph(root: Path) -> Dict[str, object]:
    """Build unified cross-register and AST dependency graph (INT-006)."""
    nodes: Dict[str, Dict[str, object]] = {}
    edges: Set[Tuple[str, str, str]] = set()
    orphans: List[str] = []
    errors: List[str] = []

    defined_ids = _index_registers(root, nodes, edges, errors)
    _index_python_sources(root, defined_ids, nodes, edges, orphans, errors)

    code_traced_rqs = {
        dst
        for src, dst, rel in edges
        if rel == "traces" and dst.startswith("RQ-") and src.startswith(("MOD:", "SEC:", "SYM:"))
    }
    for nid, ndata in sorted(nodes.items()):
        if ndata.get("kind") == "requirement" and nid in ("RQ-001",):
            if nid not in code_traced_rqs:
                orphans.append(f"{nid} (CLI requirement has 0 @trace code links)")

    sorted_nodes = [nodes[k] for k in sorted(nodes)]
    sorted_edges = [
        {"source": s, "target": t, "relation": r} for s, t, r in sorted(edges)
    ]
    return {
        "schema_version": "1.0",
        "contract": "INT-006",
        "summary": {
            "node_count": len(sorted_nodes),
            "edge_count": len(sorted_edges),
            "orphan_count": len(orphans),
            "error_count": len(errors),
        },
        "nodes": sorted_nodes,
        "edges": sorted_edges,
        "orphans": sorted(orphans),
        "errors": sorted(errors),
    }
# @end-trace-region SEC:graph-indexer


# @trace-region SEC:graph-queries-exporters RQ-001, CMP-001, INT-001, ADR-001, WP-001
def _safe_id(raw: str) -> str:
    return re.sub(r"[^A-Za-z0-9_]", "_", raw)


def query_subgraph(
    graph: Dict[str, object], root_query: str, by_symbol: bool = False
) -> Dict[str, object]:
    """Extract stratified upstream/downstream impact lineage for an ID or symbol."""
    node_map: Dict[str, Dict[str, object]] = {
        str(n["id"]): n for n in graph["nodes"]  # type: ignore[index]
    }
    seed_ids: List[str] = []
    if not by_symbol:
        if root_query in node_map:
            seed_ids.append(root_query)
    else:
        for nid, nd in node_map.items():
            if nd["kind"] in ("module", "section", "class", "function", "method"):
                if (
                    nid == root_query
                    or nid.endswith(f":{root_query}")
                    or nid.endswith(f".{root_query}")
                    or nid.endswith(f"#{root_query}")
                ):
                    seed_ids.append(nid)

    if not seed_ids:
        raise KeyError(f"Unknown {'symbol' if by_symbol else 'trace ID'}: {root_query}")

    adj: Dict[str, List[Tuple[str, str, str]]] = {nid: [] for nid in node_map}
    for e in graph["edges"]:  # type: ignore[assignment]
        s, t, r = str(e["source"]), str(e["target"]), str(e["relation"])
        if s in adj and t in adj:
            adj[s].append((t, r, "out"))
            adj[t].append((s, r, "in"))

    visited: Set[str] = set(seed_ids)

    def _walk(direction: int) -> None:
        q: deque[str] = deque(seed_ids)
        seen_dir: Set[str] = set(seed_ids)
        while q:
            cur = q.popleft()
            cur_kind = str(node_map[cur]["kind"])
            if cur_kind == "artifact" and cur not in seed_ids:
                continue
            cur_rank = KIND_RANK.get(cur_kind, 5)
            for nb, rel, orient in adj.get(cur, []):
                nb_kind = str(node_map[nb]["kind"])
                if nb_kind == "artifact":
                    continue
                nb_rank = KIND_RANK.get(nb_kind, 5)
                allow = False
                if rel in ("contains", "calls", "imports"):
                    allow = (direction >= 0 and orient == "out") or (
                        direction <= 0 and orient == "in"
                    )
                elif direction > 0 and nb_rank > cur_rank:
                    allow = True
                elif direction < 0 and nb_rank < cur_rank:
                    allow = True
                elif cur in seed_ids and nb_rank != cur_rank:
                    allow = (direction > 0 and nb_rank > cur_rank) or (
                        direction < 0 and nb_rank < cur_rank
                    )
                if allow and nb not in seen_dir:
                    seen_dir.add(nb)
                    visited.add(nb)
                    q.append(nb)

    _walk(1)
    _walk(-1)

    sub_nodes = [node_map[nid] for nid in sorted(visited)]
    sub_edges = [
        e
        for e in graph["edges"]  # type: ignore[attr-defined]
        if e["source"] in visited and e["target"] in visited and e["relation"] != "defines"
    ]
    return {
        "query": root_query,
        "seeds": seed_ids,
        "node_count": len(sub_nodes),
        "edge_count": len(sub_edges),
        "nodes": sub_nodes,
        "edges": sub_edges,
    }


MERMAID_MAX_EDGES = 350

GOVERNANCE_ARCH_KINDS: Set[str] = {
    "outcome",
    "decision",
    "assumption",
    "risk",
    "adr",
    "concern",
    "scenario",
    "constraint",
    "requirement",
    "component",
    "contract",
}

VERIFICATION_KINDS: Set[str] = {"test_case", "finding", "check"}


def _render_mermaid_diagram(
    node_ids: Sequence[str],
    node_map: Dict[str, Dict[str, object]],
    block_edges: Sequence[Dict[str, str]],
) -> List[str]:
    out = ["```mermaid", "graph TD"]
    for nid in node_ids:
        n = node_map[nid]
        lbl = f"{nid}: {n['label']}".replace('"', "'")
        out.append(f'  {_safe_id(nid)}["{lbl}"]')
    for e in block_edges:
        out.append(
            f"  {_safe_id(e['source'])} -->|{e['relation']}| {_safe_id(e['target'])}"
        )
    out.append("```")
    return out


def render_mermaid(
    graph: Dict[str, object],
    title: str = "projectOS Traceability Graph",
    max_edges: int = MERMAID_MAX_EDGES,
) -> str:
    """Render Markdown document with Mermaid flowcharts capped below VS Code's 500-edge limit."""
    nodes: List[Dict[str, object]] = list(graph["nodes"])  # type: ignore[arg-type]
    edges: List[Dict[str, str]] = [
        e
        for e in graph["edges"]  # type: ignore[attr-defined]
        if e["relation"] != "defines"
    ]
    hide_artifacts = len(nodes) > 25
    shown_order: List[str] = []
    node_map: Dict[str, Dict[str, object]] = {}
    for n in nodes:
        if hide_artifacts and n.get("kind") == "artifact":
            continue
        nid = str(n["id"])
        shown_order.append(nid)
        node_map[nid] = n

    shown_edges = [
        e for e in edges if e["source"] in node_map and e["target"] in node_map
    ]
    lines = [f"# 09 — Generated Traceability Dependency Graph ({title})"]

    if len(shown_edges) <= max_edges:
        lines.append("")
        lines.extend(_render_mermaid_diagram(shown_order, node_map, shown_edges))
        return "\n".join(lines) + "\n"

    lines.extend(
        [
            "",
            f"> Partitioned into `<= {max_edges}`-edge Mermaid views so VS Code and offline "
            "Markdown renderers stay below Mermaid's secure `maxEdges: 500` per-diagram cap.",
        ]
    )

    gov_edges: List[Dict[str, str]] = []
    plan_edges: List[Dict[str, str]] = []
    ver_edges: List[Dict[str, str]] = []
    ast_edges: List[Dict[str, str]] = []
    tool_trace_edges: List[Dict[str, str]] = []
    test_trace_edges: List[Dict[str, str]] = []

    for e in shown_edges:
        rel = e["relation"]
        src, dst = e["source"], e["target"]
        skind = str(node_map[src].get("kind", ""))
        dkind = str(node_map[dst].get("kind", ""))
        if rel in ("contains", "calls", "imports"):
            ast_edges.append(e)
        elif rel == "traces":
            if src.startswith(("MOD:tests/", "SEC:tests/", "SYM:tests/")):
                test_trace_edges.append(e)
            else:
                tool_trace_edges.append(e)
        elif skind in GOVERNANCE_ARCH_KINDS and dkind in GOVERNANCE_ARCH_KINDS:
            gov_edges.append(e)
        elif skind in VERIFICATION_KINDS or dkind in VERIFICATION_KINDS:
            ver_edges.append(e)
        else:
            plan_edges.append(e)

    sections = [
        ("Governance, Decisions, ADRs & Architecture", gov_edges),
        ("Backlog, Dependencies, Handoffs & Implementation", plan_edges),
        ("Verification, Findings & Gate Readiness", ver_edges),
        ("Source AST Structure & Call Graph", ast_edges),
        ("Production Code @trace Lineage", tool_trace_edges),
        ("Test Suite @trace Lineage", test_trace_edges),
    ]
    referenced = {e["source"] for e in shown_edges} | {e["target"] for e in shown_edges}
    isolated = [nid for nid in shown_order if nid not in referenced]
    attached_isolated = False

    for sec_title, sec_edges in sections:
        if not sec_edges:
            continue
        chunks = [
            sec_edges[i : i + max_edges] for i in range(0, len(sec_edges), max_edges)
        ]
        for idx, chunk in enumerate(chunks, 1):
            suffix = f" (Part {idx}/{len(chunks)})" if len(chunks) > 1 else ""
            lines.extend(["", f"## {sec_title}{suffix}", ""])
            used_set = {e["source"] for e in chunk} | {e["target"] for e in chunk}
            if not attached_isolated and isolated:
                used_set.update(isolated)
                attached_isolated = True
            chunk_nodes = [nid for nid in shown_order if nid in used_set]
            lines.extend(_render_mermaid_diagram(chunk_nodes, node_map, chunk))

    return "\n".join(lines) + "\n"


def render_dot(graph: Dict[str, object]) -> str:
    """Render Graphviz DOT digraph (INT-006)."""
    nodes: List[Dict[str, object]] = list(graph["nodes"])  # type: ignore[arg-type]
    edges: List[Dict[str, str]] = [
        e
        for e in graph["edges"]  # type: ignore[attr-defined]
        if e["relation"] != "defines"
    ]
    lines = ["digraph ProjectOSTrace {", '  rankdir="LR";']
    shown: Set[str] = set()
    for n in nodes:
        nid = str(n["id"])
        if n.get("kind") == "artifact" and len(nodes) > 25:
            continue
        shown.add(nid)
        lbl = f"{nid}\\n{n['label']}".replace('"', "'")
        lines.append(f'  "{nid}" [label="{lbl}", shape="box"];')
    for e in edges:
        if e["source"] in shown and e["target"] in shown:
            lines.append(
                f'  "{e["source"]}" -> "{e["target"]}" [label="{e["relation"]}"];'
            )
    lines.append("}")
    return "\n".join(lines) + "\n"
# @end-trace-region SEC:graph-queries-exporters


# @trace-region SEC:obsidian-exporter OUT-001, DEC-001, ADR-001, RQ-001, CMP-001, INT-001, WP-001, TC-001
def _obsidian_note_name(node_id: str) -> str:
    if validate_projectos.TYPED_ID_RE.fullmatch(node_id):
        return node_id
    return re.sub(r"[^A-Za-z0-9_.-]+", "__", node_id).strip("_")


def _obsidian_wikilink(node_id: str) -> str:
    note = _obsidian_note_name(node_id)
    return f"[[{note}]]" if note == node_id else f"[[{note}|{node_id}]]"


def export_obsidian_vault(graph: Dict[str, object], out_dir: Path) -> List[Path]:
    """Export an Obsidian-ready Project Owner Dashboard and linked per-entity trace notes (INT-007)."""
    vault_dir = out_dir / "obsidian"
    nodes_dir = vault_dir / "nodes"
    nodes_dir.mkdir(parents=True, exist_ok=True)

    nodes: List[Dict[str, object]] = list(graph["nodes"])  # type: ignore[arg-type]
    edges: List[Dict[str, str]] = [
        e
        for e in graph["edges"]  # type: ignore[attr-defined]
        if e["relation"] != "defines"
    ]
    node_map: Dict[str, Dict[str, object]] = {str(n["id"]): n for n in nodes}

    outgoing: Dict[str, List[Tuple[str, str]]] = {nid: [] for nid in node_map}
    incoming: Dict[str, List[Tuple[str, str]]] = {nid: [] for nid in node_map}
    for e in edges:
        s, t, r = e["source"], e["target"], e["relation"]
        if s in node_map and t in node_map:
            outgoing[s].append((t, r))
            incoming[t].append((s, r))

    by_kind: Dict[str, List[Dict[str, object]]] = {}
    for n in nodes:
        by_kind.setdefault(str(n["kind"]), []).append(n)

    summary = graph["summary"]  # type: ignore[assignment]
    orphans: List[str] = list(graph["orphans"])  # type: ignore[arg-type]
    dash_lines = [
        "---",
        "tags: [projectos, dashboard, obsidian]",
        "contract: INT-007",
        "---",
        "",
        "# 00 — Project Owner Dashboard",
        "",
        "## Executive KPI Summary",
        "",
        "| Metric | Count |",
        "|---|---|",
        f"| Total Traceable Nodes | {summary['node_count']} |",  # type: ignore[index]
        f"| Total Trace Edges | {summary['edge_count']} |",  # type: ignore[index]
        f"| Orphan Nodes | {summary['orphan_count']} |",  # type: ignore[index]
        f"| Outcomes (`OUT`) | {len(by_kind.get('outcome', []))} |",
        f"| Human Decisions (`DEC`) | {len(by_kind.get('decision', []))} |",
        f"| Architecture Decisions (`ADR`) | {len(by_kind.get('adr', []))} |",
        f"| Requirements (`RQ`) | {len(by_kind.get('requirement', []))} |",
        f"| Components (`CMP`) | {len(by_kind.get('component', []))} |",
        f"| Work Packages (`WP`) | {len(by_kind.get('work_package', []))} |",
        f"| Verification Cases (`TC`) | {len(by_kind.get('test_case', []))} |",
        f"| Source Modules (`MOD`) | {len(by_kind.get('module', []))} |",
        "",
        "## Canonical Registers",
        "",
        "| Artifact ID | Register File |",
        "|---|---|",
    ]
    for aid, rel_path in validate_projectos.CANONICAL_ARTIFACTS.items():
        fname = Path(rel_path).name
        dash_lines.append(f"| `{aid}` | [{fname}](../{fname}) |")

    dash_sections = [
        ("Outcomes", "outcome"),
        ("Human Decisions", "decision"),
        ("Architecture Decisions (ADRs)", "adr"),
        ("Requirements", "requirement"),
        ("Components", "component"),
        ("Work Packages", "work_package"),
        ("Verification Cases", "test_case"),
        ("Handoffs", "handoff"),
        ("Source Modules", "module"),
    ]
    for title, kind in dash_sections:
        items = by_kind.get(kind, [])
        if not items:
            continue
        dash_lines.extend(["", f"## {title}", "", "| ID | Summary |", "|---|---|"])
        for n in items:
            nid = str(n["id"])
            lbl = str(n["label"]).replace("|", r"\|")
            dash_lines.append(f"| {_obsidian_wikilink(nid)} | {lbl} |")

    dash_lines.extend(["", "## Orphan & Integrity Status", ""])
    if orphans:
        for item in orphans:
            dash_lines.append(f"- `{item}`")
    else:
        dash_lines.append("All registers, requirements, modules, and public symbols have `0` orphans.")

    written: List[Path] = []
    dash_path = vault_dir / "00-Project-Dashboard.md"
    dash_path.write_text("\n".join(dash_lines) + "\n", encoding="utf-8")
    written.append(dash_path)

    for n in nodes:
        nid = str(n["id"])
        kind = str(n["kind"])
        if kind == "artifact":
            continue
        note_name = _obsidian_note_name(nid)
        npath = nodes_dir / f"{note_name}.md"
        nlines = [
            "---",
            f"id: {nid}",
            f"kind: {kind}",
            f"tags: [projectos, {kind}]",
            "---",
            "",
            f"# {nid} — {n['label']}",
            "",
            "Back to [[00-Project-Dashboard|Project Owner Dashboard]]",
            "",
            "| Field | Value |",
            "|---|---|",
            f"| ID | `{nid}` |",
            f"| Kind | `{kind}` |",
        ]
        if n.get("artifact"):
            nlines.append(f"| Register | `{n['artifact']}` |")
        if n.get("file"):
            nlines.append(f"| Source File | `{n['file']}` |")
        if n.get("line"):
            nlines.append(f"| Line | `{n['line']}` |")
        if n.get("start_line") and n.get("end_line"):
            nlines.append(f"| Span | `{n['start_line']}-{n['end_line']}` |")

        outs = [
            (dst, rel)
            for dst, rel in outgoing[nid]
            if node_map[dst].get("kind") != "artifact"
        ]
        ins = [
            (src, rel)
            for src, rel in incoming[nid]
            if node_map[src].get("kind") != "artifact"
        ]

        nlines.extend(["", "## Outgoing Trace Links", ""])
        if outs:
            nlines.extend(["| Relation | Target |", "|---|---|"])
            for dst, rel in outs:
                nlines.append(f"| `{rel}` | {_obsidian_wikilink(dst)} |")
        else:
            nlines.append("None.")

        nlines.extend(["", "## Incoming Trace Links", ""])
        if ins:
            nlines.extend(["| Source | Relation |", "|---|---|"])
            for src, rel in ins:
                nlines.append(f"| {_obsidian_wikilink(src)} | `{rel}` |")
        else:
            nlines.append("None.")

        local_edges = [
            {"source": nid, "target": dst, "relation": rel} for dst, rel in outs
        ] + [{"source": src, "target": nid, "relation": rel} for src, rel in ins]
        local_edges = local_edges[:35]
        if local_edges:
            local_ids = sorted(
                {nid} | {e["source"] for e in local_edges} | {e["target"] for e in local_edges}
            )
            nlines.extend(["", "## Local Neighborhood Graph", ""])
            nlines.extend(_render_mermaid_diagram(local_ids, node_map, local_edges))

        npath.write_text("\n".join(nlines) + "\n", encoding="utf-8")
        written.append(npath)

    return written
# @end-trace-region SEC:obsidian-exporter


# @trace RQ-001, CMP-001, INT-001, WP-001, TC-001
def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Build and query projectOS traceability graphs.")
    parser.add_argument("--root", default=".", help="Workspace root directory.")
    parser.add_argument(
        "--format",
        choices=("json", "mermaid", "dot", "obsidian", "all"),
        default="json",
        help="Output format when writing graph files.",
    )
    parser.add_argument("--out-dir", default=None, help="Output directory (default: <root>/project).")
    parser.add_argument("--stdout", action="store_true", help="Print primary output to stdout.")
    parser.add_argument("--trace-id", default=None, help="Query impact subgraph for a typed ID.")
    parser.add_argument("--trace-symbol", default=None, help="Query impact subgraph for a code symbol.")
    parser.add_argument("--orphans", action="store_true", help="Verify zero orphan symbols or trace errors.")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    if not root.is_dir() or not (root / "project").is_dir():
        print(f"ERROR: Invalid projectOS workspace root: {args.root}", file=sys.stderr)
        return 2

    graph = build_trace_graph(root)

    if args.orphans:
        payload = {
            "status": "ok" if not graph["orphans"] and not graph["errors"] else "error",
            "orphans": graph["orphans"],
            "errors": graph["errors"],
        }
        print(json.dumps(payload, indent=2))
        return 0 if payload["status"] == "ok" else 1

    if graph["errors"]:
        for err in graph["errors"]:  # type: ignore[attr-defined]
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    if args.trace_id or args.trace_symbol:
        q = args.trace_symbol if args.trace_symbol else args.trace_id
        try:
            sub = query_subgraph(graph, str(q), by_symbol=bool(args.trace_symbol))
        except KeyError as exc:
            print(f"ERROR: {exc}", file=sys.stderr)
            return 1
        if args.format == "mermaid":
            print(render_mermaid(sub, title=f"Impact Query: {q}"), end="")
        elif args.format == "dot":
            print(render_dot(sub), end="")
        else:
            print(json.dumps(sub, indent=2))
        return 0

    out_dir = Path(args.out_dir).resolve() if args.out_dir else (root / "project")
    out_dir.mkdir(parents=True, exist_ok=True)

    written: List[str] = []
    json_txt = json.dumps(graph, indent=2) + "\n"
    md_txt = render_mermaid(graph)
    dot_txt = render_dot(graph)

    if args.format in ("json", "all"):
        p = out_dir / "09-trace-graph.json"
        p.write_text(json_txt, encoding="utf-8")
        written.append(p.as_posix())
    if args.format in ("mermaid", "all"):
        p = out_dir / "09-trace-graph.md"
        p.write_text(md_txt, encoding="utf-8")
        written.append(p.as_posix())
    if args.format in ("dot", "all"):
        p = out_dir / "09-trace-graph.dot"
        p.write_text(dot_txt, encoding="utf-8")
        written.append(p.as_posix())
    if args.format == "obsidian":
        written.extend(p.as_posix() for p in export_obsidian_vault(graph, out_dir))

    if args.stdout:
        if args.format == "mermaid":
            print(md_txt, end="")
        elif args.format == "dot":
            print(dot_txt, end="")
        else:
            print(json_txt, end="")
    else:
        s = graph["summary"]  # type: ignore[index]
        print(
            f"trace_graph: OK (nodes={s['node_count']}, edges={s['edge_count']}, "  # type: ignore[index]
            f"orphans={s['orphan_count']}, files={len(written)})"  # type: ignore[index]
        )
    return 0 if not graph["orphans"] else 1


if __name__ == "__main__":
    sys.exit(main())
