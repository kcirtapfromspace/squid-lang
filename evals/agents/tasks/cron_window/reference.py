import datetime
import re
import sys
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

MONTH_NAMES = {
    "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6,
    "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12,
}
DOW_NAMES = {"SUN": 0, "MON": 1, "TUE": 2, "WED": 3, "THU": 4, "FRI": 5, "SAT": 6}
OFFSET_RE = re.compile(r"^([+-])(\d{2}):(\d{2})$")
DATE_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})$")
TS_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(Z|[+-]\d{2}:\d{2})$")
IANA_RE = re.compile(r"^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$")


def fail():
    sys.stdout.write("ERR\n")
    sys.exit(0)


def is_ascii_digits(s):
    return len(s) > 0 and all("0" <= c <= "9" for c in s)


def parse_offset(s):
    m = OFFSET_RE.match(s)
    if not m:
        return None
    sign = 1 if m.group(1) == "+" else -1
    hh, mm = int(m.group(2)), int(m.group(3))
    if hh > 14 or mm > 59 or (hh == 14 and mm > 0):
        return None
    if sign == -1 and hh == 0 and mm == 0:
        return None
    return sign * (hh * 3600 + mm * 60)


def parse_zone(s):
    if s == "UTC":
        return datetime.timezone.utc
    off = parse_offset(s)
    if off is not None:
        return datetime.timezone(datetime.timedelta(seconds=off))
    if not IANA_RE.match(s) or ".." in s.split("/"):
        return None
    try:
        return ZoneInfo(s)
    except (ZoneInfoNotFoundError, KeyError, ValueError):
        return None


def parse_date(s):
    m = DATE_RE.match(s)
    if not m:
        return None
    y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
    if y < 1970 or y > 2200:
        return None
    try:
        return datetime.date(y, mo, d)
    except ValueError:
        return None


def parse_timestamp(s):
    m = TS_RE.match(s)
    if not m:
        return None
    y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
    hh, mm, ss = int(m.group(4)), int(m.group(5)), int(m.group(6))
    if y < 1970 or y > 2200 or hh > 23 or mm > 59 or ss > 59:
        return None
    tz_part = m.group(7)
    if tz_part == "Z":
        off = 0
    else:
        off = parse_offset(tz_part)
        if off is None:
            return None
    try:
        dt = datetime.datetime(y, mo, d, hh, mm, ss, tzinfo=datetime.timezone(datetime.timedelta(seconds=off)))
    except ValueError:
        return None
    return int(dt.timestamp())


def parse_atom(tok, lo, hi, names):
    up = tok.upper()
    if names and up in names:
        return names[up]
    if not is_ascii_digits(tok):
        return None
    val = int(tok)
    if val < lo or val > hi:
        return None
    return val


def parse_field(expr, lo, hi, names=None, map_seven=False):
    if not expr:
        return None
    vals = set()
    for part in expr.split(","):
        if not part:
            return None
        step = 1
        if "/" in part:
            pieces = part.split("/")
            if len(pieces) != 2:
                return None
            base, step_s = pieces
            if not is_ascii_digits(step_s):
                return None
            step = int(step_s)
            if step < 1 or step > 2147483647:
                return None
            if base == "*":
                start, end = lo, hi
            elif "-" in base:
                ab = base.split("-")
                if len(ab) != 2:
                    return None
                a = parse_atom(ab[0], lo, hi, names)
                b = parse_atom(ab[1], lo, hi, names)
                if a is None or b is None or a > b:
                    return None
                start, end = a, b
            else:
                return None
        elif part == "*":
            start, end = lo, hi
        elif "-" in part:
            ab = part.split("-")
            if len(ab) != 2:
                return None
            a = parse_atom(ab[0], lo, hi, names)
            b = parse_atom(ab[1], lo, hi, names)
            if a is None or b is None or a > b:
                return None
            start, end = a, b
        else:
            v = parse_atom(part, lo, hi, names)
            if v is None:
                return None
            start, end = v, v
        for v in range(start, end + 1, step):
            vals.add(0 if (map_seven and v == 7) else v)
    return sorted(vals)


def resolve_earliest(tz, d, hour, minute):
    # Find earliest UTC unix timestamp whose local wall time in tz is (d, hour, minute, 0)
    naive_u = int(datetime.datetime(d.year, d.month, d.day, hour, minute, 0, tzinfo=datetime.timezone.utc).timestamp())
    candidates = set()
    for delta in (-50400, -28800, 0, 28800, 50400):
        probe = datetime.datetime.fromtimestamp(naive_u + delta, tz=tz)
        off = int(probe.utcoffset().total_seconds())
        u = naive_u - off
        check = datetime.datetime.fromtimestamp(u, tz=tz)
        if (check.year, check.month, check.day, check.hour, check.minute, check.second) == (d.year, d.month, d.day, hour, minute, 0):
            candidates.add((u, check))
    if not candidates:
        return None
    return min(candidates, key=lambda x: x[0])


def format_dt(dt):
    off = int(dt.utcoffset().total_seconds())
    sign = "+" if off >= 0 else "-"
    aoff = abs(off)
    hh, mm = divmod(aoff // 60, 60)
    return f"{dt.year:04d}-{dt.month:02d}-{dt.day:02d}T{dt.hour:02d}:{dt.minute:02d}:00{sign}{hh:02d}:{mm:02d}"


def main():
    raw = sys.stdin.buffer.read()
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        fail()
    if "\r" in text or not text:
        fail()
    if text.endswith("\n"):
        text = text[:-1]
    lines = text.split("\n")
    if not lines:
        fail()

    seen = {}
    excludes = set()
    for line in lines:
        if not line or line.startswith(" ") or line.endswith(" ") or "  " in line:
            fail()
        parts = line.split(" ")
        cmd = parts[0]
        if cmd in ("TZ", "START", "END", "LIMIT", "CRON"):
            if cmd in seen:
                fail()
            seen[cmd] = parts[1:]
        elif cmd == "EXCLUDE":
            if len(parts) != 2:
                fail()
            d = parse_date(parts[1])
            if d is None:
                fail()
            excludes.add(d)
        else:
            fail()

    if set(seen.keys()) != {"TZ", "START", "END", "LIMIT", "CRON"}:
        fail()
    if any(len(seen[k]) != 1 for k in ("TZ", "START", "END", "LIMIT")) or len(seen["CRON"]) != 5:
        fail()

    tz = parse_zone(seen["TZ"][0])
    start_u = parse_timestamp(seen["START"][0])
    end_u = parse_timestamp(seen["END"][0])
    lim_s = seen["LIMIT"][0]
    if tz is None or start_u is None or end_u is None or end_u < start_u:
        fail()
    if not is_ascii_digits(lim_s) or (len(lim_s) > 1 and lim_s[0] == "0"):
        fail()
    limit = int(lim_s)
    if limit > 1000:
        fail()

    f_min, f_hour, f_dom, f_mon, f_dow = seen["CRON"]
    mins = parse_field(f_min, 0, 59)
    hours = parse_field(f_hour, 0, 23)
    doms = parse_field(f_dom, 1, 31)
    mons = parse_field(f_mon, 1, 12, MONTH_NAMES)
    dows = parse_field(f_dow, 0, 7, DOW_NAMES, map_seven=True)
    if any(x is None for x in (mins, hours, doms, mons, dows)):
        fail()
    dom_set, mon_set, dow_set = set(doms), set(mons), set(dows)
    dom_star, dow_star = f_dom.startswith("*"), f_dow.startswith("*")

    if limit == 0:
        sys.stdout.write("COUNT 0\n")
        return

    start_local = datetime.datetime.fromtimestamp(start_u, tz=tz).date() - datetime.timedelta(days=1)
    end_local = datetime.datetime.fromtimestamp(end_u, tz=tz).date() + datetime.timedelta(days=1)
    cur = start_local
    results = []
    while cur <= end_local and len(results) < limit:
        if cur.month not in mon_set:
            # Jump directly to first day of next month
            if cur.month == 12:
                cur = datetime.date(cur.year + 1, 1, 1)
            else:
                cur = datetime.date(cur.year, cur.month + 1, 1)
            continue
        if cur not in excludes:
            py_dow = (cur.weekday() + 1) % 7  # Sun=0..Sat=6
            dom_ok = cur.day in dom_set
            dow_ok = py_dow in dow_set
            day_ok = (dom_ok and dow_ok) if (dom_star or dow_star) else (dom_ok or dow_ok)
            if day_ok:
                for hh in hours:
                    for mm in mins:
                        hit = resolve_earliest(tz, cur, hh, mm)
                        if hit is not None:
                            u, dt = hit
                            if start_u <= u <= end_u:
                                results.append((u, format_dt(dt)))
                                if len(results) >= limit:
                                    break
                    if len(results) >= limit:
                        break
        cur += datetime.timedelta(days=1)

    results.sort(key=lambda x: x[0])
    out = "".join(s + "\n" for _, s in results) + f"COUNT {len(results)}\n"
    sys.stdout.write(out)


if __name__ == "__main__":
    main()
