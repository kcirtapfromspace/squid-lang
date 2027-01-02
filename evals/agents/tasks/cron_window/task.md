# Timezone-aware recurring schedule evaluator

Read a UTF-8 request from stdin with lines separated by LF (optional final LF). Reject invalid UTF-8, CR characters, blank lines, leading or trailing spaces, and multiple spaces between tokens.

Directives appear in any order, one per line:
* `TZ <zone>` (required, once): `UTC`, a fixed offset `[+-]HH:MM` (`00:00` through `14:00`; `-00:00` is invalid), or an IANA zone name (components of ASCII letters, digits, `_`, `+`, `-` separated by `/`, no `..`) present in the system tzdata.
* `START <timestamp>` (required, once): RFC 3339 timestamp `YYYY-MM-DDTHH:MM:SS(Z|[+-]HH:MM)` with a valid Gregorian date in years `1970` through `2200`, time `00:00:00` through `23:59:59`, and offset within `±14:00` (`-00:00` is invalid).
* `END <timestamp>` (required, once): same format as `START`, representing an instant at or after `START`.
* `LIMIT <N>` (required, once): unsigned ASCII decimal integer from `0` through `1000` with no sign and no redundant leading zeros (`0` is valid, `01` is invalid).
* `CRON <min> <hour> <dom> <month> <dow>` (required, once): five-field cron schedule.
* `EXCLUDE <YYYY-MM-DD>` (optional, zero or more): valid Gregorian date in years `1970` through `2200` (duplicates allowed). Any occurrence whose local date in `TZ` matches an excluded date is skipped.

Cron fields:
* Ranges: `min` `0-59`, `hour` `0-23`, `dom` `1-31`, `month` `1-12` (or case-insensitive `JAN`..`DEC`), `dow` `0-7` (both `0` and `7` mean Sunday; or case-insensitive `SUN`..`SAT` where `SUN=0`..`SAT=6`).
* Each field is a comma-separated list of one or more non-empty items: `*`, `*/S`, `V`, `A-B`, or `A-B/S`.
* Numeric tokens are unsigned ASCII digits (no `+` or `-`). Ranges must satisfy `A <= B` within the field's bounds (no wrapping ranges such as `22-2` or `FRI-MON`). Step `S` must be a positive integer (`1` through `2147483647`). `V/S` without `-` is invalid.
* Day matching: if neither `dom` nor `dow` starts with `*`, a local date matches when either `dom` or `dow` matches. If either starts with `*`, both must match.
* Impossible calendar dates (such as February 31) are valid schedules with no matching dates.

Time zone and DST rules:
* Cron matches local wall-clock times `(year, month, day, hour, minute, 00)` in `TZ`.
* Spring-forward gap (a local time that does not exist in `TZ`): skipped.
* Fall-back overlap (a local time that occurs twice in `TZ`): fires once, at the earlier instant.
* Include occurrences whose instant satisfies `START <= t <= END`.

Print up to `LIMIT` matching occurrences in strictly increasing instant order, formatted in `TZ` as `YYYY-MM-DDTHH:MM:00±HH:MM` (use `+00:00` for zero offset, never `Z`), one per line, followed by `COUNT K` where `K` is the number of occurrences printed.

On any invalid input print only `ERR` followed by LF. Write UTF-8 to stdout ending in LF, leave stderr empty, and exit `0`.

## Example 1

Input
```
TZ America/New_York
START 2026-03-08T06:00:00Z
END 2026-03-09T09:00:00Z
LIMIT 5
CRON 30 2 * * *
```
Output
```
2026-03-09T02:30:00-04:00
COUNT 1
```

## Example 2

Input
```
TZ +05:30
START 2026-01-01T00:00:00+05:30
END 2026-01-03T23:59:00+05:30
LIMIT 5
CRON 0 9 * * *
EXCLUDE 2026-01-02
```
Output
```
2026-01-01T09:00:00+05:30
2026-01-03T09:00:00+05:30
COUNT 2
```
