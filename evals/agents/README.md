# Can a model work in this language?

A design. Nothing here has been run, and running it costs model usage.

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

Twelve tasks, six languages and ten runs are 720 runs. A pilot of two tasks, three languages and three runs is 18, and says whether the tasks are too easy.
