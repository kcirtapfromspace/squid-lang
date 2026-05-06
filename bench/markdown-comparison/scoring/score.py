#!/usr/bin/env python3
"""Manual-score skeleton for Phase 26 markdown ports.

This helper gathers source-file facts and emits a JSON envelope with TODO
entries for A1..A7. It intentionally does not auto-score; the rubric requires
human judgment and cross-language context.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Iterable


AXES = {
    "A1": "type_visibility_in_source",
    "A2": "static_enforcement_of_A1",
    "A3": "failure_visibility",
    "A4": "allocation_lifetime_visibility",
    "A5": "io_visibility_at_call_site",
    "A6": "mutability_visibility",
    "A7": "low_documentation_burden",
}

SOURCE_SUFFIXES = {
    ".sq",
    ".c",
    ".cc",
    ".cpp",
    ".h",
    ".hpp",
    ".zig",
    ".rs",
    ".go",
    ".py",
    ".ts",
    ".js",
    ".S",
    ".s",
}


def source_files(root: Path) -> list[Path]:
    if root.is_file():
        return [root]
    files: list[Path] = []
    for path in root.rglob("*"):
        if path.is_file() and path.suffix in SOURCE_SUFFIXES:
            if "node_modules" in path.parts or "target" in path.parts:
                continue
            files.append(path)
    return sorted(files)


def count_lines(paths: Iterable[Path]) -> int:
    total = 0
    for path in paths:
        total += len(path.read_text(errors="ignore").splitlines())
    return total


def count_bytes(paths: Iterable[Path]) -> int:
    return sum(path.stat().st_size for path in paths)


def main() -> int:
    parser = argparse.ArgumentParser(description="Emit manual scoring skeleton JSON for a markdown port.")
    parser.add_argument("port", type=Path, help="Port directory or source file")
    parser.add_argument("--language", default=None, help="Language label to include in output")
    args = parser.parse_args()

    files = source_files(args.port)
    total_bytes = count_bytes(files)
    axes = {
        axis: {
            "label": label,
            "score": None,
            "todo": "Manual score against scoring/rubric.md.",
            "evidence": [],
        }
        for axis, label in AXES.items()
    }

    output = {
        "schema_version": 1,
        "port": str(args.port),
        "language": args.language,
        "source_files": [str(path) for path in files],
        "loc": count_lines(files),
        "bytes": total_bytes,
        "llm_tokens_proxy": total_bytes // 4,
        "axes": axes,
        "total": None,
        "note": "v0 skeleton only; no automatic scoring.",
    }
    print(json.dumps(output, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
