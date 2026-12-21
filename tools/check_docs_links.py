"""Check local file paths and common GitHub Markdown heading links in tracked docs."""

from argparse import ArgumentParser
from collections import Counter
from pathlib import Path, PurePosixPath
import posixpath
import re
import subprocess
import sys
from urllib.parse import unquote, urlsplit


INLINE = re.compile(r"\[[^\]\n]*\]\(\s*(<[^>\n]+>|(?:[^\s()]+|\([^()\n]*\))+)")
REFERENCE = re.compile(r"^ {0,3}\[[^\]\n]+\]:\s*(<[^>\n]+>|\S+)")
FENCE = re.compile(r"^\s*(`{3,}|~{3,})")
HEADING = re.compile(r"^ {0,3}#{1,6}[ \t]+(.+?)\s*#*\s*$")


def markdown_lines(text):
    """Yield non-fenced content with original line numbers."""
    delimiter = None
    for number, line in enumerate(text.splitlines(), 1):
        marker = FENCE.match(line)
        if marker:
            token = marker[1]
            if delimiter is None:
                delimiter = token
            elif token[0] == delimiter[0] and len(token) >= len(delimiter):
                delimiter = None
            continue
        if delimiter is None:
            yield number, line


def heading_ids(text):
    counts = Counter()
    ids = set()
    for _, line in markdown_lines(text):
        heading = HEADING.match(line)
        if heading:
            label = re.sub(r"!?\[([^\]]+)\]\([^)]*\)", r"\1", heading[1])
            slug = re.sub(r"[^\w -]", "", label.lower()).replace(" ", "-")
            candidate = slug
            while candidate in ids:
                counts[slug] += 1
                candidate = f"{slug}-{counts[slug]}"
            ids.add(candidate)
        ids.update(re.findall(r'<a\b[^>]*(?:id|name)=["\']([^"\']+)', line))
    return ids


def check(root, package=False):
    if package:
        files = {path.relative_to(root).as_posix() for path in root.rglob("*") if path.is_file()}
    else:
        raw = subprocess.check_output(["git", "-C", str(root), "ls-files", "-z"])
        files = {n.decode("utf-8") for n in raw.split(b"\0") if n}
    tracked = files
    directories = {parent.as_posix() for name in tracked for parent in PurePosixPath(name).parents}
    docs = {name: (root / name).read_text(encoding="utf-8-sig") for name in tracked if name.lower().endswith(".md")}
    anchors = {name: heading_ids(text) for name, text in docs.items()}
    errors = []
    for name, text in sorted(docs.items()):
        for line_number, line in markdown_lines(text):
            # An inline code example containing Markdown is not itself a link.
            line = re.sub(r"`[^`]*`", "", line)
            destinations = [m[1] for m in INLINE.finditer(line)]
            reference = REFERENCE.match(line)
            if reference:
                destinations.append(reference[1])
            for destination in destinations:
                link = urlsplit(destination.strip("<>"))
                if link.scheme or link.netloc:
                    continue
                path = unquote(link.path)
                if path.startswith("/"):
                    target = posixpath.normpath(path.lstrip("/"))
                elif path:
                    target = posixpath.normpath(posixpath.join(posixpath.dirname(name), path))
                else:
                    target = name
                if target not in tracked and target not in directories:
                    errors.append(f"{name}:{line_number}: missing local target {destination}")
                elif link.fragment and target in anchors and unquote(link.fragment) not in anchors[target]:
                    errors.append(f"{name}:{line_number}: missing heading {destination}")
    return errors


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--package-root", type=Path, help="check a staged or extracted module directory rather than Git-tracked files")
    args = parser.parse_args()
    if args.package_root is not None:
        root = args.package_root.resolve()
        if not root.is_dir() or not (root / "README.md").is_file():
            parser.error("the package root must contain README.md")
        errors = check(root, package=True)
    else:
        errors = check(Path(__file__).resolve().parents[1])
    if errors:
        print("\n".join(errors), file=sys.stderr)
        sys.exit(1)
    print("Package Markdown links passed." if args.package_root is not None else "Tracked Markdown links passed.")
