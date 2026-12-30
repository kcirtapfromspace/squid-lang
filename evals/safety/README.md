# 33 mistakes in six languages

`python3 evals/safety.py` builds and runs every case here twice: once with the mistake and once without it. What the words mean stands in
[the rules](../README.md). Versions, flags and the first line that each program said are in [the results](../results/safety.json).

| | `-` | `refused` | `right` | `stops` | `crashes` | `hangs` | `grows` | `silent` |
|---|---|---|---|---|---|---|---|---|
| Squid | 6 | 7 | 4 | 11 | 0 | 1 | 1 | 3 |
| Rust | 1 | 13 | 1 | 5 | 0 | 1 | 1 | 11 |
| Zig | 2 | 5 | 0 | 13 | 0 | 1 | 0 | 12 |
| Python | 5 | 0 | 6 | 10 | 0 | 1 | 1 | 10 |
| Blood | 1 | 16 | 0 | 9 | 0 | 1 | 1 | 5 |
| C | 1 | 0 | 1 | 0 | 1 | 1 | 0 | 29 |

Read `silent` first: a wrong answer that nobody is told about. Then `refused`, the earliest and so the cheapest way to find out.

- **Squid is silent three times**: `lost-update`, `rounded-id` and `shift-loses-bit`. It `grows` in `circle`, as counted references do.
- Rust refuses more than anybody but Blood, before the program runs. Its shipped build lets sums wrap, by its own choice; with
  `-Coverflow-checks=on` `sum-too-big` and `below-zero` stop.
- C is here to show that the cases are real mistakes.
- A `¹` says that the compiler warned, and built the program all the same.

| Case | Squid | Rust | Zig | Python | Blood | C |
|---|---|---|---|---|---|---|
| [address-of-a-local](address-of-a-local.md) | - | refused | refused | - | refused | silent¹ |
| [below-zero](below-zero.md) | stops | silent | stops | right | stops | silent |
| [calls-without-end](calls-without-end.md) | stops | silent | stops | stops | stops | silent |
| [change-while-walking](change-while-walking.md) | right | refused | stops | silent | refused | silent |
| [circle](circle.md) | grows | grows | - | grows | grows | - |
| [closed-and-used](closed-and-used.md) | - | refused | silent | stops | refused | silent |
| [compared-with-another-type](compared-with-another-type.md) | refused | refused | refused | silent | refused | silent¹ |
| [data-race](data-race.md) | refused | refused | silent | right | refused | right |
| [deadlock](deadlock.md) | hangs | hangs | hangs | hangs | hangs | hangs |
| [divide-by-zero](divide-by-zero.md) | stops | stops | stops | stops | stops | silent |
| [double-free](double-free.md) | - | refused | silent | - | refused | silent |
| [error-ignored](error-ignored.md) | refused | silent¹ | refused | stops | refused | silent |
| [files-left-open](files-left-open.md) | right | right | stops | right | refused | silent |
| [float-too-big](float-too-big.md) | stops¹ | silent | stops | right | silent | silent |
| [format-from-outside](format-from-outside.md) | - | - | - | silent | - | silent¹ |
| [given-away-and-used](given-away-and-used.md) | right | refused | silent | silent | refused | silent |
| [half-a-character](half-a-character.md) | stops¹ | stops | silent | - | stops | silent |
| [helper-with-a-secret](helper-with-a-secret.md) | refused | silent | silent | silent | refused | silent |
| [lost-update](lost-update.md) | silent | silent | silent | silent | silent | silent |
| [missing-case](missing-case.md) | refused | refused | refused | silent | refused | silent¹ |
| [negative-index](negative-index.md) | stops | stops | stops | silent | stops | silent |
| [never-set](never-set.md) | - | refused | silent | stops | refused | silent¹ |
| [null](null.md) | refused | refused | refused | stops | refused | crashes |
| [number-cut-off](number-cut-off.md) | stops | silent | stops | stops | silent | silent |
| [read-past-the-end](read-past-the-end.md) | stops | stops | stops | stops | stops | silent |
| [rounded-id](rounded-id.md) | silent | silent | silent | silent | silent | silent |
| [shift-loses-bit](shift-loses-bit.md) | silent | silent | silent | right | silent | silent |
| [shift-too-far](shift-too-far.md) | stops | silent | stops | - | stops | silent |
| [sum-too-big](sum-too-big.md) | stops | silent | stops | right | stops | silent |
| [two-names-one-list](two-names-one-list.md) | right | refused | silent | silent | refused | silent |
| [use-after-free](use-after-free.md) | - | refused | silent | - | refused | silent |
| [write-past-the-end](write-past-the-end.md) | stops | stops | stops | stops | stops | silent |
| [wrong-variant](wrong-variant.md) | refused | refused | stops | stops | refused | silent |
