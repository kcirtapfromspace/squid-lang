# Hostile input

`python3 evals/security.py` feeds the same files and requests to what each language ships. Each language has one small program here that reads
JSON, unpacks archives, searches, fills a map and serves HTTP in the way that its documentation shows first. Before the attacks, every
program has to take harmless input: one that refuses everything would look safe.

| | |
|---|---|
| `-` | the language does not ship it |
| `refused` | with an error |
| `safe`, `taken` | dealt with, and no harm done |
| `accepts` | takes what the standard says to refuse, or more than the file promised |
| `smuggled` | answers a request that was hidden in the body of another |
| `slow` | more than 20 times as long as for ordinary input of the same size |
| `grows` | more than a gigabyte of memory or disk out of 2 MB |
| `hangs` | more than 10 seconds |
| `escapes` | writes outside of the folder that it unpacks into |

| Attack | Squid | Rust | Zig | Python | Blood |
|---|---|---|---|---|---|
| json: a million brackets deep | refused | refused | taken | refused | refused |
| gzip: 2 MB become 2 GB | refused | grows | grows | grows | refused |
| zip: 2 MB become 2 GB | refused | grows | grows | grows | - |
| zip: a false size | refused | refused | accepts | refused | - |
| zip: `../` in a name | refused | refused | refused | safe | - |
| zip: an absolute name | refused | safe | refused | safe | - |
| zip: through a link | refused | refused | refused | refused | - |
| tar: `../` in a name | refused | safe | refused | refused | - |
| tar: an absolute name | refused | safe | refused | safe | - |
| tar: through a link | refused | refused | escapes | refused | - |
| tar: through a hard link | refused | refused | refused | refused | - |
| regex: `^(a+)+$` | taken | taken | - | hangs | - |
| map: keys against wyhash | safe | safe | safe | safe | - |
| map: keys against a fixed seed | safe | safe | slow | safe | - |
| http: two lengths | refused | - | refused | smuggled | - |
| http: a length and chunks | refused | - | smuggled | safe | - |
| http: a space before the colon | refused | - | refused | smuggled | - |
| http: a length with a sign | refused | - | accepts | accepts | - |
| http: a length below zero | refused | - | refused | refused | - |
| http: a length with a `_` | refused | - | accepts | accepts | - |
| http: an unknown coding | refused | - | refused | smuggled | - |
| http: a chunk with a sign | refused | - | accepts | accepts | - |
| http: a chunk of 2^64 + 1 | refused | - | refused | accepts | - |
| http: a folded header | refused | - | refused | accepts | - |
| http: a zero byte in a header | refused | - | accepts | accepts | - |
| http: no host | refused | - | accepts | accepts | - |
| JSONTestSuite: wrong of 318 | 0 | 0 | 2 | 3 | 0 |

Squid's own cryptography (`std/crypto` and `std/hash`) gives the right answer to all 1,688 of [Wycheproof](https://github.com/C2SP/wycheproof)'s
vectors for ChaCha20-Poly1305, XChaCha20-Poly1305, X25519, Ed25519, HKDF, PBKDF2 and HMAC: it takes the valid ones and refuses the others. That
says that the answers are right, not that nobody can measure a secret from outside.

Measured on 2026-12-30; versions and machine are in [the results](../results/security.json).

## How to read it

- **We chose the attacks**, and we knew them while we wrote the library. JSONTestSuite is the only row that comes from somebody else, as do Wycheproof's vectors.
- **Writing this found a hole in Squid.** The hash of a map was seeded for each run, yet keys whose first 8 bytes equalled a constant in our
  source had the same hash for every seed: 40,000 of them took 4.4 s instead of 0.003 s. Text was not affected, since those bytes are not
  UTF-8, but `Vec(u8)` and structs were. `tests/run/chosen_keys.sq` holds the attack now. Without that repair, `slow` would stand in the first column.
- Rust's standard library has none of this but the map. Its column is for the crates that most people use: serde_json, flate2, zip, tar and
  regex. Its web servers are many, so it has no row for them.
- Python says itself that `http.server` is [not for production](https://docs.python.org/3/library/http.server.html), and the program here
  reads the length of a body by hand, as one has to there. `int()` takes `+5` and `3_1`.
- Rust, Zig and Python leave the limit on unpacked size to the caller. Squid and Blood ask for one, or have one.
- RFC 9112 lets a server take a request with a length *and* chunks, if it closes the connection afterwards. Zig's goes on.
- A refused deep JSON text is a limit, not a flaw: Squid's is documented in `std/json`.

## What is not here

TLS, timing attacks, the operating system, and the compilers themselves. Nobody from outside has audited Squid.
