# Age and proof

Anybody can write "safe" and "fast". On a bottle of whiskey stand two numbers that nobody can talk up: how long it has lain, and how strong it is. This folder puts the same two on what Squid says about itself.

- **Age**: since when a claim has held, on this system, while somebody was looking.
- **Proof**: how many faults, put into the compiler on purpose, its check finds. Without it, age says little: a check that sees nothing can grow old in peace.

    claims/claims.py label             the label
    claims/claims.py try [NAME...]     try a claim, with the compiler that you have
    claims/claims.py proof [NAME...]   try the check

## Where it stands

1 January 2027, on a Mac, all of it in the first days:

| Claim | Holds | Proof | |
|---|---|---|---|
| `closed`: what was asked for is held, or the program does not start | in 17 cases, on Linux in 16 | 11 of 11 | The faults are by the author of the check, so this is the upper end. |
| `kept`: what was saved from a release compiles, runs and says the same with the next one | in 3,570 cases | **11 of 17** | **Blind: 0 of 8** of the faults by somebody who had not seen the check, and 5 of those 8 today. In its first form, with programs and signatures alone, it found 6 of 17 and none of those 8: it hardly saw what the library does. So the tests that the library had at each release are saved now too, and run in the library of today. The eight were known by then, so they say how much better it has become, and not how good it is. That takes new ones. |
| `loud`: a mistake is refused, stops the program and says where, or does no harm | in 2,297 cases | 35 of 35 | **Blind: 5 of 26.** Two lots of faults by somebody who had not seen the check. Its first form, 22 common mistakes and the limits of the numbers, found 4 of 14. The second, three times as large and with those 14 learned, found **1 of 12**: a longer list of limits hardly sees what goes wrong elsewhere. It knows all of them now, and that proves nothing. Believe the 5 of 26 until new ones say otherwise. |

Eight more things that our documents say are in [`claims.toml`](claims.toml), and not on the label, each with what is missing. One of them, `fast`, does not hold.

## Rules

1. **A claim is a sentence that can be wrong**, with the conditions under which it holds, and with what would refute it, so that a stranger could do it.
2. **The check gives a verdict**: held, broken or unclear. It says how many cases it has to have; fewer are unclear, and so is a tool that is missing. Unclear is not held.
3. **Another sentence is another claim.** With other words, other conditions, another limit or another system it starts at zero, also when it is stricter: a year below 2.0 is not a year below 1.1.
4. **Age counts only days with a look.** `every` says how often. A gap ends the age. A run that was cancelled or repeated is on record like any other.
5. **A break takes the age**, whoever finds it, also in a version that was never released, also if there was a good reason. It stays on the label.
6. **Faults for the proof are written before the check is tried on them**, and by somebody who has not seen it. `blind` on the label is how many of theirs it found at the first meeting, and that number stays when the check learns. Every release gets a new lot for one claim. A fault that a check misses stays in the list. The library has to compile with it: what the compiler finds by itself proves nothing.
7. **Nobody is blind twice.** Programs for speed that we have seen count as a guard against getting slower, and not as proof of being fast.
8. **What we say elsewhere is what is on the label**, with its age and proof next to it. What is not on it is said with what is missing, or not at all.

There are four ways to know: `held` by the kernel of the system while the program runs, `tested` with attacks and random programs, `measured` as a number against a limit, `lived` by something real that runs. "Proved" is said of a single check in a single program that `squidc prove` has
shown, and not of Squid.

## The guarantee

From 0.0.3 on, `GUARANTEE.json` goes out with every release: for the exact files of that release, by their SHA-256, which claims were tried on them, with cases, age, proof, everything that broke, the faults that the checks miss, the files that a claim was not tried on, and what
we say elsewhere without a check. GitHub signs it together with the files ([attestation](https://docs.github.com/en/actions/concepts/security/artifact-attestations)). To look for yourself:

    gh release download v0.0.3 --repo kcirtapfromspace/squid-lang
    gh attestation verify squidc-aarch64-macos.tar.gz --repo kcirtapfromspace/squid-lang     # who made it, from which commit
    gh attestation verify GUARANTEE.json --repo kcirtapfromspace/squid-lang
    shasum -a 256 squidc-aarch64-macos.tar.gz                                                # and look for it in GUARANTEE.json

A tag makes a draft only after every test, both claims on the packed files themselves, and the proofs (`.github/workflows/release.yml`). `claims.py guarantee` refuses to write the file when a claim did not hold, had too few cases or another sentence; when it was tried on a compiler that is not among the files, or a file was not tried and
[`claims.toml`](claims.toml) gives no reason for it; when a record comes from another commit or another run; and when a planted fault is missing from a proof or has no answer. Every change makes the same file without the proofs and the signature, and looks whether every fault can still be planted. The proofs themselves take an hour, so they run
for releases and by hand.

Two things are still done by hand. The day from which a claim counts its age is a line in `claims.toml`; that it goes back when a claim breaks is a rule for us, and nothing counts the days on which nobody looked. And a check that failed and was then repeated leaves both runs on GitHub, but only the last one in the file.

The signature shows where the paper comes from. It does not show that the checks are good, which is what the proof is for, nor that we have told of every break that somebody reported to us. That remains our word.

What we promise is this, and no more:

- **This very file passed these checks under these conditions, and here is everything that failed.**
- No release goes out with a broken claim on its label. It is repaired, or taken off, and the notes say so.
- A break is on the label before it is repaired, and leaves a test behind.

The licence still says "no warranty". This is about being able to look.

## Later: a label for your own program

`squidc build --label` could write the same for what you build: what this program can do, by its effects and limits; which of its checks are proved and which can stop it; what each dependency is allowed; and the hashes of source, compiler and binary. Whoever gets a program from
a model or a stranger then reads one page, and can have it checked. It waits until the label of the compiler is worth something.
