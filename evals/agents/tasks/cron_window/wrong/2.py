import datetime
import re
import sys
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

MONTH_NAMES = {"JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6, "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12}
DOW_NAMES = {"SUN": 0, "MON": 1, "TUE": 2, "WED": 3, "THU": 4, "FRI": 5, "SAT": 6}
OFFSET_RE = re.compile(r"^([+-])(\d{2}):(\d{2})$")
DATE_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})$")
TS_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(Z|[+-]\d{2}:\d{2})$")
IANA_RE = re.compile(r"^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$")


def fail():
    sys.stdout.write("ERR\n")
    sys.exit(0)


def is_ascii_digits(s): return len(s) > 0 and all("0" <= c <= "9" for c in s)


def parse_offset(s):
    m = OFFSET_RE.match(s)
    if not m: return None
    sign = 1 if m.group(1) == "+" else -1
    hh, mm = int(m.group(2)), int(m.group(3))
    if hh > 14 or mm > 59 or (hh == 14 and mm > 0) or (sign == -1 and hh == 0 and mm == 0): return None
    return sign * (hh * 3600 + mm * 60)


def parse_zone(s):
    if s == "UTC": return datetime.timezone.utc
    off = parse_offset(s)
    if off is not None: return datetime.timezone(datetime.timedelta(seconds=off))
    if not IANA_RE.match(s) or ".." in s.split("/"): return None
    try: return ZoneInfo(s)
    except (ZoneInfoNotFoundError, KeyError, ValueError): return None


def parse_date(s):
    m = DATE_RE.match(s)
    if not m: return None
    y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
    if y < 1970 or y > 2200: return None
    try: return datetime.date(y, mo, d)
    except ValueError: return None


def parse_timestamp(s):
    m = TS_RE.match(s)
    if not m: return None
    y, mo, d, hh, mm, ss = (int(m.group(i)) for i in range(1, 7))
    if y < 1970 or y > 2200 or hh > 23 or mm > 59 or ss > 59: return None
    off = 0 if m.group(7) == "Z" else parse_offset(m.group(7))
    if off is None: return None
    try: dt = datetime.datetime(y, mo, d, hh, mm, ss, tzinfo=datetime.timezone(datetime.timedelta(seconds=off)))
    except ValueError: return None
    return int(dt.timestamp())


def parse_atom(tok, lo, hi, names):
    up = tok.upper()
    if names and up in names: return names[up]
    if not is_ascii_digits(tok): return None
    val = int(tok)
    return val if lo <= val <= hi else None


def parse_field(expr, lo, hi, names=None, map_seven=False):
    if not expr: return None
    vals = set()
    for part in expr.split(","):
        if not part: return None
        step = 1
        if "/" in part:
            pieces = part.split("/")
            if len(pieces) != 2 or not is_ascii_digits(pieces[1]): return None
            step = int(pieces[1])
            if step < 1 or step > 2147483647: return None
            base = pieces[0]
            if base == "*": start, end = lo, hi
            elif "-" in base:
                ab = base.split("-")
                if len(ab) != 2: return None
                a, b = parse_atom(ab[0], lo, hi, names), parse_atom(ab[1], lo, hi, names)
                if a is None or b is None or a > b: return None
                start, end = a, b
            else: return None
        elif part == "*": start, end = lo, hi
        elif "-" in part:
            ab = part.split("-")
            if len(ab) != 2: return None
            a, b = parse_atom(ab[0], lo, hi, names), parse_atom(ab[1], lo, hi, names)
            if a is None or b is None or a > b: return None
            start, end = a, b
        else:
            v = parse_atom(part, lo, hi, names)
            if v is None: return None
            start, end = v, v
        for v in range(start, end + 1, step):
            vals.add(0 if (map_seven and v == 7) else v)
    return sorted(vals)


def resolve_earliest(tz, d, hour, minute):
    naive_u = int(datetime.datetime(d.year, d.month, d.day, hour, minute, 0, tzinfo=datetime.timezone.utc).timestamp())
    candidates = set()
    for delta in (-50400, -28800, 0, 28800, 50400):
        probe = datetime.datetime.fromtimestamp(naive_u + delta, tz=tz)
        off = int(probe.utcoffset().total_seconds())
        u = naive_u - off
        check = datetime.datetime.fromtimestamp(u, tz=tz)
        if (check.year, check.month, check.day, check.hour, check.minute, check.second) == (d.year, d.month, d.day, hour, minute, 0):
            candidates.add((u, check))
    return min(candidates, key=lambda x: x[0]) if candidates else None


def format_dt(dt):
    off = int(dt.utcoffset().total_seconds())
    sign = "+" if off >= 0 else "-"
    hh, mm = divmod(abs(off) // 60, 60)
    return f"{dt.year:04d}-{dt.month:02d}-{dt.day:02d}T{dt.hour:02d}:{dt.minute:02d}:00{sign}{hh:02d}:{mm:02d}"


def main():
    raw = sys.stdin.buffer.read()
    try: text = raw.decode("utf-8")
    except UnicodeDecodeError: fail()
    if "\r" in text or not text: fail()
    if text.endswith("\n"): text = text[:-1]
    seen, excludes = {}, set()
    for line in text.split("\n"):
        if not line or line.startswith(" ") or line.endswith(" ") or "  " in line: fail()
        parts = line.split(" ")
        cmd = parts[0]
        if cmd in ("TZ", "START", "END", "LIMIT", "CRON"):
            if cmd in seen: fail()
            seen[cmd] = parts[1:]
        elif cmd == "EXCLUDE":
            if len(parts) != 2: fail()
            d = parse_date(parts[1])
            if d is None: fail()
            excludes.add(d)
        else: fail()
    if set(seen) != {"TZ", "START", "END", "LIMIT", "CRON"} or any(len(seen[k]) != 1 for k in ("TZ", "START", "END", "LIMIT")) or len(seen["CRON"]) != 5: fail()
    tz, start_u, end_u, lim_s = parse_zone(seen["TZ"][0]), parse_timestamp(seen["START"][0]), parse_timestamp(seen["END"][0]), seen["LIMIT"][0]
    if tz is None or start_u is None or end_u is None or end_u < start_u or not is_ascii_digits(lim_s) or (len(lim_s) > 1 and lim_s[0] == "0"): fail()
    limit = int(lim_s)
    if limit > 1000: fail()
    f_min, f_hour, f_dom, f_mon, f_dow = seen["CRON"]
    mins, hours, doms, mons, dows = parse_field(f_min, 0, 59), parse_field(f_hour, 0, 23), parse_field(f_dom, 1, 31), parse_field(f_mon, 1, 12, MONTH_NAMES), parse_field(f_dow, 0, 7, DOW_NAMES, True)
    if any(x is None for x in (mins, hours, doms, mons, dows)): fail()
    dom_set, mon_set, dow_set = set(doms), set(mons), set(dows)
    dom_star, dow_star = f_dom.startswith("*"), f_dow.startswith("*")
    if limit == 0:
        sys.stdout.write("COUNT 0\n")
        return
    cur = datetime.datetime.fromtimestamp(start_u, tz=tz).date() - datetime.timedelta(days=1)
    end_local = datetime.datetime.fromtimestamp(end_u, tz=tz).date() + datetime.timedelta(days=1)
    results = []
    while cur <= end_local and len(results) < limit:
        if cur.month not in mon_set:
            cur = datetime.date(cur.year + 1, 1, 1) if cur.month == 12 else datetime.date(cur.year, cur.month + 1, 1)
            continue
        dom_ok, dow_ok = cur.day in dom_set, ((cur.weekday() + 1) % 7) in dow_set
        if ((dom_ok and dow_ok) if (dom_star or dow_star) else (dom_ok or dow_ok)):
            for hh in hours:
                for mm in mins:
                    hit = resolve_earliest(tz, cur, hh, mm)
                    if hit is not None:
                        u, dt = hit
                        # BUG: checks EXCLUDE against UTC date instead of local date in TZ
                        utc_date = datetime.datetime.fromtimestamp(u, tz=datetime.timezone.utc).date()
                        if utc_date not in excludes and start_u <= u <= end_u and len(results) < limit:
                            results.append((u, format_dt(dt)))
        cur += datetime.timedelta(days=1)
    results.sort(key=lambda x: x[0])
    sys.stdout.write("".join(s + "\n" for _, s in results) + f"COUNT {len(results)}\n")


if __name__ == "__main__":
    main()
