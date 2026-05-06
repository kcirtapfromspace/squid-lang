import os
import sys
from pathlib import Path

from render import convert


FIXTURE_INPUTS: list[Path] = [
    Path("examples/markdown/fixtures/hello.md"),
    Path("examples/markdown/fixtures/full.md"),
    Path("examples/markdown/fixtures/edge.md"),
]

BIG_INPUT = Path("examples/markdown/fixtures/big.md")


def actual_path(input_path: Path) -> Path:
    return input_path.with_suffix(".actual.html")


def repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def resolve_fixture_path(path: Path) -> Path:
    if path.exists():
        return path
    rooted = repo_root() / path
    if rooted.exists() or rooted.parent.exists():
        return rooted
    return path


def convert_file(input_path: Path, output_path: Path) -> int:
    try:
        with open(resolve_fixture_path(input_path), "rb") as src_file:
            src = src_file.read()
    except OSError:
        return 1

    html = convert(src)

    try:
        with open(resolve_fixture_path(output_path), "wb") as output_file:
            output_file.write(html)
    except OSError:
        return 2

    return 0


def run_fixtures() -> int:
    for input_path in FIXTURE_INPUTS:
        code = convert_file(input_path, actual_path(input_path))
        if code != 0:
            return code
    return 0


def run_big() -> int:
    return convert_file(BIG_INPUT, actual_path(BIG_INPUT))


def main() -> int:
    if os.environ.get("MARKDOWN_BIG") == "1":
        return run_big()
    return run_fixtures()


if __name__ == "__main__":
    sys.exit(main())
