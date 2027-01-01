#!/usr/bin/env python3
"""The project's own Python scripts read no name that nothing binds.

A missing import shows only when its line is reached, and that may be the line for the day something goes wrong:
`evals/heldout2/run.py` ended in a NameError exactly when the speed it measures passed its limit."""
import ast, builtins, os, pathlib, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LEFT_OUT = {"zig-out", "tmp", "out", "node_modules", "__pycache__"}


def unbound(tree):
    """Names that are read somewhere and bound nowhere in the file. Scopes are not told apart: it finds the import
    that is missing, and does not claim more."""
    bound = set(dir(builtins)) | {"__file__", "__name__", "__doc__"}
    for n in ast.walk(tree):
        if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)): bound.add(n.name)
        elif isinstance(n, ast.arg): bound.add(n.arg)
        elif isinstance(n, (ast.Import, ast.ImportFrom)):
            if any(a.name == "*" for a in n.names): return []
            bound.update((a.asname or a.name).split(".")[0] for a in n.names)
        elif isinstance(n, ast.Name) and not isinstance(n.ctx, ast.Load): bound.add(n.id)
        elif isinstance(n, ast.ExceptHandler) and n.name: bound.add(n.name)
        elif isinstance(n, (ast.Global, ast.Nonlocal)): bound.update(n.names)
        else: bound.update(x for x in (getattr(n, "name", None), getattr(n, "rest", None)) if isinstance(x, str))
    return [(n.lineno, n.id) for n in ast.walk(tree) if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Load) and n.id not in bound]


def main():
    files = []
    for folder, below, names in os.walk(ROOT):
        below[:] = [d for d in below if not d.startswith(".") and d not in LEFT_OUT]
        files += [pathlib.Path(folder) / n for n in names if n.endswith(".py")]
    bad = 0
    for f in sorted(files):
        try:
            found = unbound(ast.parse(f.read_text()))
        except SyntaxError as e:
            found = [(e.lineno, f"does not read: {e.msg}")]
        for line, name in found:
            bad += 1
            print(f"FAIL {f.relative_to(ROOT)}:{line}: {name}")
    print(f"{len(files)} scripts, {bad} name{'' if bad == 1 else 's'} that nothing binds")
    sys.exit(bad > 0 or not files)


main()
