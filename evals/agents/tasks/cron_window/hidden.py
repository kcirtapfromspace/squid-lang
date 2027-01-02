import subprocess
import time


def req(*lines):
    return "\n".join(lines) + "\n"


cases = [
    ("dst spring forward skip", req(
        "TZ America/New_York",
        "START 2026-03-08T06:00:00Z",
        "END 2026-03-09T09:00:00Z",
        "LIMIT 5",
        "CRON 30 2 * * *",
    ), "2026-03-09T02:30:00-04:00\nCOUNT 1\n"),

    ("dst fall back fires once earlier", req(
        "TZ America/New_York",
        "START 2026-11-01T04:00:00Z",
        "END 2026-11-01T08:00:00Z",
        "LIMIT 10",
        "CRON 30 1 * * *",
    ), "2026-11-01T01:30:00-04:00\nCOUNT 1\n"),

    ("dst fall back non-ambiguous boundary", req(
        "TZ America/New_York",
        "START 2026-11-01T05:00:00Z",
        "END 2026-11-01T07:00:00Z",
        "LIMIT 10",
        "CRON 0 1,2 * * *",
    ), "2026-11-01T01:00:00-04:00\n2026-11-01T02:00:00-05:00\nCOUNT 2\n"),

    ("half hour offset and local exclude", req(
        "TZ America/New_York",
        "START 2026-01-02T00:00:00Z",
        "END 2026-01-03T06:00:00Z",
        "LIMIT 10",
        "CRON 30 22 * * *",
        "EXCLUDE 2026-01-01",
    ), "2026-01-02T22:30:00-05:00\nCOUNT 1\n"),

    ("positive offset utc formatting", req(
        "TZ UTC",
        "START 2026-06-01T00:00:00Z",
        "END 2026-06-01T00:02:00Z",
        "LIMIT 5",
        "CRON * 0 1 6 *",
    ), "2026-06-01T00:00:00+00:00\n2026-06-01T00:01:00+00:00\n2026-06-01T00:02:00+00:00\nCOUNT 3\n"),

    ("start seconds exclusive boundary", req(
        "TZ +05:30",
        "START 2026-01-01T09:00:01+05:30",
        "END 2026-01-01T09:02:00+05:30",
        "LIMIT 5",
        "CRON 0-2 9 * * *",
    ), "2026-01-01T09:01:00+05:30\n2026-01-01T09:02:00+05:30\nCOUNT 2\n"),

    ("leap year feb 29 and 2100 century skip", req(
        "TZ UTC",
        "START 2096-01-01T00:00:00Z",
        "END 2108-12-31T23:59:59Z",
        "LIMIT 10",
        "CRON 0 12 29 2 *",
    ), "2096-02-29T12:00:00+00:00\n2104-02-29T12:00:00+00:00\n2108-02-29T12:00:00+00:00\nCOUNT 3\n"),

    ("impossible date feb 31 empty fast", req(
        "TZ UTC",
        "START 2020-01-01T00:00:00Z",
        "END 2050-01-01T00:00:00Z",
        "LIMIT 10",
        "CRON 0 0 31 2 *",
    ), "COUNT 0\n"),

    ("dom and dow union when both restricted", req(
        "TZ UTC",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-07T23:59:00Z",
        "LIMIT 10",
        "CRON 0 9 3 1 MON",
    ), "2026-01-03T09:00:00+00:00\n2026-01-05T09:00:00+00:00\nCOUNT 2\n"),

    ("dom star step intersects with dow", req(
        "TZ UTC",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-14T23:59:00Z",
        "LIMIT 10",
        "CRON 0 9 */2 1 MON",
    ), "2026-01-05T09:00:00+00:00\nCOUNT 1\n"),

    ("sunday as 0 and 7 plus names", req(
        "TZ Europe/Berlin",
        "START 2026-03-28T23:00:00Z",
        "END 2026-03-29T23:00:00Z",
        "LIMIT 5",
        "CRON 30 3 * mar 7",
    ), "2026-03-29T03:30:00+02:00\nCOUNT 1\n"),

    ("limit zero and clamping", req(
        "TZ UTC",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-02T00:00:00Z",
        "LIMIT 0",
        "CRON * * * * *",
    ), "COUNT 0\n"),

    ("offset 1400 allowed", req(
        "TZ +14:00",
        "START 2026-01-01T00:00:00+14:00",
        "END 2026-01-01T00:00:00+14:00",
        "LIMIT 1",
        "CRON 0 0 1 1 *",
    ), "2026-01-01T00:00:00+14:00\nCOUNT 1\n"),

    ("bad negative zero offset", req(
        "TZ -00:00",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-02T00:00:00Z",
        "LIMIT 5",
        "CRON * * * * *",
    ), "ERR\n"),

    ("bad offset over 1400", req(
        "TZ +14:01",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-02T00:00:00Z",
        "LIMIT 5",
        "CRON * * * * *",
    ), "ERR\n"),

    ("bad wrapping cron range", req(
        "TZ UTC",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-02T00:00:00Z",
        "LIMIT 5",
        "CRON 0 22-2 * * *",
    ), "ERR\n"),

    ("bad step zero and bare value slash", req(
        "TZ UTC",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-02T00:00:00Z",
        "LIMIT 5",
        "CRON 5/10 * * * *",
    ), "ERR\n"),

    ("bad exclude non leap date", req(
        "TZ UTC",
        "START 2026-01-01T00:00:00Z",
        "END 2026-03-02T00:00:00Z",
        "LIMIT 5",
        "CRON 0 0 * * *",
        "EXCLUDE 2026-02-29",
    ), "ERR\n"),

    ("bad end before start", req(
        "TZ UTC",
        "START 2026-01-02T00:00:00Z",
        "END 2026-01-01T00:00:00Z",
        "LIMIT 5",
        "CRON 0 0 * * *",
    ), "ERR\n"),

    ("bad limit leading zero and overflow", req(
        "TZ UTC",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-02T00:00:00Z",
        "LIMIT 05",
        "CRON 0 0 * * *",
    ), "ERR\n"),

    ("bad unknown iana zone", req(
        "TZ Mars/Olympus_Mons",
        "START 2026-01-01T00:00:00Z",
        "END 2026-01-02T00:00:00Z",
        "LIMIT 5",
        "CRON 0 0 * * *",
    ), "ERR\n"),

    ("bad utf8", b"TZ UTC\nSTART 2026-01-01T00:00:00Z\nEND 2026-01-02T00:00:00Z\nLIMIT 5\nCRON \xff * * * *\n", "ERR\n"),
]


def tests(run):
    deadline = time.monotonic() + 55
    for name, source, expected in cases:
        data = source if isinstance(source, bytes) else source.encode("utf-8")
        want = (0, expected.encode("utf-8"), b"")
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            yield name, False, "suite timeout"
            continue
        try:
            p = run([], data, timeout=min(3, remaining))
            got = (p.code, p.out, p.err)
            yield name, got == want, "" if got == want else f"expected {want!r}, got {got!r}"[:400]
        except subprocess.TimeoutExpired:
            yield name, False, "timeout"
