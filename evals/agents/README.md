# Can a model work in this language?

A first small round has been run, on 31 December 2026: 60 runs of one small model. The large one, below, has not.

## The first round

Claude Haiku 5.5, four tasks, Squid, Go and Python, five runs of each. The model has never seen Squid, which had been public for a day. It starts in a folder with a program that prints `hello`, has a shell without a network, and finds out about the language from the
compiler alone (`squidc guide`, `squidc doc`).

| Language | Runs | All hidden tests pass | 95 % | Wrong, but handed in as finished | Given up | Minutes | Compiled | Lines | Cost of a run |
|---|---|---|---|---|---|---|---|---|---|
| Squid | 20 | **20** | 84% to 100% | 0 | 0 | 1.7 | 3 times | 236 | $0.027 |
| Go | 20 | **19** | 76% to 99% | 1 | 0 | 0.8 | once | 283 | $0.012 |
| Python 3 | 20 | **19** | 76% to 99% | 1 | 0 | 0.75 | twice | 176 | $0.010 |

(Minutes, compilations and lines are the middle of the 20, the cost is the average.)

**What it says.** A model that has never seen the language gets by with its manual. We had named a result that would count against Squid: more than ten points behind the better of the two. That did not happen.

**What it does not say.**

- *Not that Squid is better.* 20 of 20 and 19 of 20 are the same within what chance does. The second half of our claim, fewer wrong programs handed in as finished, is open: 0, 1 and 1 show nothing.
- *The tasks were too easy.* Where nearly everybody passes, a difference has no room. The next round needs harder ones.
- *Squid takes twice the time and more than twice the money.* Its runs write twice as many tokens; the model looks things up two or three times, which it does not do for Go and Python, and compiles more often.
- Nothing about programs larger than some hundred lines, about changing a program that is there, or about other models.

The two misses: a program in Go that takes `"a,""b"""` for a mistake, and one in Python that ends with a traceback for an ID in other digits than ASCII, where the text asks for a line that says so.

**What you should know about it.**

- Codex wrote the tasks, the hidden tests (87) and five wrong programs for each task, which the tests catch, before anything had run. It was not told which languages would be tried. It has worked on Squid before, and nobody from outside has read them, so rule 5 below is not met. Neither is rule 2: five runs, not ten.
- The task `queue` needs a store that survives a crash. Squid and Python have SQLite in their library and Go has not. All 15 pass.
- There was a round before this one that does not count. By a mistake in our settings, no model could run what it had written, in any language. We stopped it after 12 runs and began again, without a change to the tasks.
- One of the runs in Squid left 300 loops running that it had started to try its program under load. They slowed down the runs after it, in all three languages, by how much we cannot say. `run.py` now ends with each run all that it has started. Two runs, one in Go and one in Squid, took 14 and 15 minutes because
  they waited for something that they had left running; they count like the others.
- The compiler was `squidc 0.0.3-dev` as in pull request 1, next to Go 1.27.5, Python 3.15.3 and Claude Code 2.1.358. What the reference solutions had shown to be missing or unclear was changed only after the round.
- SHA-256 over the tasks and their hidden tests, from before the first run: `1c8411bef1c935fdf40c5ebff2b5b2b13e11d6fc99273ad75021a0b737b3d90c`. `run.py check` prints it.

Every run with its program is in [results/2026-12-31](results/2026-12-31), none left out. What the models said on the way is not, because it names the account. To look for yourself, on a Mac with `claude`, Go and Python:

    python3 evals/agents/run.py check                         # the reference solutions pass, the wrong programs do not
    python3 evals/agents/run.py table evals/agents/results/2026-12-31
    python3 evals/agents/run.py trial OUT --runs 5            # 60 runs, about a dollar

## The question

Terminal-Bench asks how good a *model* is at work in a terminal. This asks the other question: with the model, the tasks and the tests held
still, what does the *language* change? We found no public benchmark that has the same tasks, many languages and hidden tests. The nearest:

- [ai-coding-lang-bench](https://github.com/mame/ai-coding-lang-bench): 13 languages, one task (a small Git), 20 runs each, with visible tests.
- [SWE-bench Multilingual](https://www.swebench.com/multilingual) and [Multi-SWE-bench](https://arxiv.org/pdf/2504.02605): many languages, but different tasks in each.
- [Terminal-Bench](https://www.tbench.ai/): tasks in a terminal, no comparison by language.

## Claim, and what would refute it

*A model that has never seen Squid, with only `squidc guide` to read, finishes ordinary programs about as often as in Go or Python, and hands in fewer
programs that are wrong without knowing it.* Refuted when the share of finished tasks is more than ten points below the better of the two, or the share
of wrong programs handed in as finished is not lower.

## Tasks

Twelve, each a page of text and a set of examples, none of them a known exercise: a log analyser, a rate limiter behind HTTP, a job queue that
survives a crash, an importer for broken CSV, a small language with an interpreter, a cache with expiry and threads, a diff of two directory trees, a
schedule with time zones, a client that tries again, a text search with an index, a ledger that must not lose cents, and a repair of a program with
three planted faults. What counts is what the program prints, writes and answers, so that the same hidden tests serve every language.

Each task has examples that the model sees, and hidden tests, which look for what the text says and the examples do not show: empty input, 64-bit
borders, input that is not UTF-8, two clients at once, a full disk. A reference solution in Python and one in Squid have to pass before a task counts.

## Rules

1. Squid, Rust, Zig, Go, Python and Blood. The same model, prompt, tools, time and number of tokens. The prompt differs in the name of the language and
   how to call its compiler and its manual. No network.
2. At least ten runs for each task and language, in mixed order. Rates with 95 % intervals. A difference inside of them is "the same".
3. Counted for each run: finished (all hidden tests), *wrong but handed in as finished*, given up, tokens, minutes, compilations, lines.
4. The model had years of Python to learn from and none of Squid. That is part of the question, so results stand next to how long each
   language has been public, and there is a second round in which every language's manual is in the prompt.
5. The tasks are fixed, with a hash in this file, before the first run. Someone who did not make Squid reads them first.
6. Every run is kept. No run is left out for its result.

## Cost

Twelve tasks, six languages and ten runs are 720 runs. At the prices of the first round that is about 12 dollars for a small model; harder tasks and larger models cost more. Before that come harder tasks: when a round of 60 runs has two misses, 720 have too few to tell languages apart.
