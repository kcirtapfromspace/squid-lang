"""Only expected caller lines may disappear when the C compiler inlines."""


def matches(got, want):
    lines = iter(got.splitlines(True))
    line = next(lines, None)
    callers = False
    for expected in want.splitlines(True):
        if callers and expected.startswith("  from "):
            if expected != line:
                continue
        else:
            callers = expected.startswith("  in ")
            if expected != line:
                return False
        line = next(lines, None)
    return line is None
