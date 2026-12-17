#!/usr/bin/env python3
# @trace OUT-001, DEC-001, ADR-001, SCN-001, RQ-001, CMP-001, INT-001, WP-001, IMP-000, TC-001
"""Non-destructive starter workspace initializer from templates/project/ (CMP-001 / INT-001)."""

from __future__ import annotations

import argparse
import sys
from datetime import date
from pathlib import Path
from typing import List, Optional, Sequence

PLACEHOLDER_NAME = "<Project Name>"
PLACEHOLDER_DATE = "2026-12-16"


# @trace-region SEC:workspace-initializer RQ-001, INT-001, ADR-001, CMP-001, WP-001
def initialize_workspace(
    target_root: Path,
    project_name: str = "New Project",
    force: bool = False,
    templates_dir: Optional[Path] = None,
    stamp_date: Optional[str] = None,
) -> List[Path]:
    """Stamp starter templates into <target_root>/project/ with --force protection."""
    src_dir = (
        templates_dir or (Path(__file__).resolve().parent.parent.parent / "templates" / "project")
    ).resolve()
    if not src_dir.is_dir():
        raise FileNotFoundError(f"Templates directory not found: {src_dir}")
    if target_root.exists() and not target_root.is_dir():
        raise NotADirectoryError(f"Target path is not a directory: {target_root}")

    dest_dir = target_root.resolve() / "project"
    if dest_dir == src_dir:
        raise ValueError("Target project directory cannot be templates/project itself")

    tfiles = sorted(p for p in src_dir.iterdir() if p.is_file())
    conflicts = [dest_dir / f.name for f in tfiles if (dest_dir / f.name).exists()]
    if conflicts and not force:
        names = ", ".join(p.name for p in conflicts)
        raise FileExistsError(f"Refusing to overwrite existing files without --force: {names}")

    dest_dir.mkdir(parents=True, exist_ok=True)
    eff_date = stamp_date or date.today().isoformat()
    written: List[Path] = []
    for f in tfiles:
        rendered = (
            f.read_text(encoding="utf-8")
            .replace(PLACEHOLDER_NAME, project_name)
            .replace(PLACEHOLDER_DATE, eff_date)
        )
        out = dest_dir / f.name
        out.write_text(rendered, encoding="utf-8")
        written.append(out)
    return written
# @end-trace-region SEC:workspace-initializer


# @trace RQ-001, CMP-001, INT-001, WP-001, TC-001
def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Initialize a clean projectOS workspace.")
    parser.add_argument("--target", required=True, help="Target workspace root directory.")
    parser.add_argument("--project-name", default="New Project", help="Project name.")
    parser.add_argument("--force", action="store_true", help="Overwrite existing target files.")
    args = parser.parse_args(argv)

    clean_name = args.project_name.strip()
    if not clean_name:
        print("ERROR: --project-name must not be empty.", file=sys.stderr)
        return 2

    target = Path(args.target)
    try:
        written = initialize_workspace(target, project_name=clean_name, force=args.force)
    except FileExistsError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    except (NotADirectoryError, FileNotFoundError, ValueError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    print(f"Initialized {len(written)} starter files in {(target / 'project').as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
