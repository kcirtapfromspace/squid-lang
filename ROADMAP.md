# Where this is going

## Why Squid

**A Squid program cannot do what its signature does not say.** The compiler checks it in the code, `squid.toml` holds each package to it, and the kernel [holds the finished program to it](docs/confinement.md), C
code included. You can run something that a model or a stranger wrote and know from one line what it is able to do.

It counts only as long as it is measured: [a package that turns hostile](evals/supply/README.md) and [a library that tries everything](docs/confinement.md). Speed, memory safety and
libraries are what it takes to be considered at all. They are not the reason.

## How grown up is it?

Nobody outside has used it. That is the largest gap, and no line of code closes it. What can be checked:

| | Has to hold | Now |
|---|---|---|
| **Somebody else can use it** | one command installs it on macOS and Linux | there since 0.2.0, a release to try |
| | a program that compiled with one version compiles with the next, or `squidc fix` repairs it | [promised](docs/book/15-packages.md) from 0.2.0 on, and tested |
| | manual, language server, formatter, tests, profiler | there |
| | a debugger that stops at a line of Squid | there from 0.0.3 on, also in editors |
| **It is fast enough** | 1.10 times Rust's time or less on programs nobody tuned for, new ones each time | [1.08](evals/heldout2/README.md), before that [1.19](evals/heldout/README.md) |
| | no such program takes more than 1.5 times | one of twelve: 2.7. It was written before there were arrays of fixed size, and has not been measured again |
| | a change can be tried at once: one line within 0.02 s, the whole compiler within 0.25 s | there from 0.0.3 on, with machine code of our own |
| **It can be trusted** | what it promises is attacked with every change, and losses are published | [there](evals/README.md) |
| | two compilers agree on every program | there, byte for byte |
| | a service runs on it for months | squid-lang.org, itself written in Squid, is to be the first |
| | somebody from outside has reviewed the compiler and the runtime | missing |
| **It has a crowd** | packages by others, answers by others, years | missing, and takes what it takes |

Rust has nearly all of this, the last row above all. Where that matters, take Rust.

## The way there

Releases are counted from here on: 0.0.3, 0.0.4 and so on, one step each, [whatever is in them](docs/book/15-packages.md#moving-to-the-next-release). The first two were called 0.2.0 and 0.2.1.

Squid was built in days. What it says about itself now has to stand for months, in the open, with its [age and its proof](claims/README.md) next to it. So the next steps are not features. A step ends when its last column is true, and not on a date.

| Step | What happens | Done when |
|---|---|---|
| **1. A clean barrel** | The changes that our [first large program](#who-decides-what-gets-built) needed come back into this repository. A change reaches `v1` only after GitHub's machines have passed it, and one command runs here what they run there. | ten changes in a row go in without a red run |
| **2. Laid down** | `closed` and `kept` are tried with every change, on every system that we release for. The tests of each released library are saved too, and run in the next one. 0.0.3 goes out with its `GUARANTEE.json`, signed, and with `api-diff.txt`, the public functions, types and constants that came, went or changed. The front page of the repository says what there is. | a stranger can take the release and check its label, with nothing from us but the files |
| **3. More on the label** | One claim after the other gets a verdict and a proof. `loud` has both: mistakes do not go on in silence. Next: `held`, cut into sentences for each system; then `memory`, `input`, `twins`. `fast` gets twelve new programs, and both limits decide. | nothing in the readme is missing from the label |
| **4. Tasted by others** | The whole book is in the compiler, one topic at a time (`squidc guide threads`), so that nobody who starts needs a network. A first small round of the [trial with models](evals/agents/README.md) is done: Squid 20 of 20, Go and Python 19 of 20, and so the tasks were too easy to tell them apart. Next: harder tasks, then the full round. Three to five people who have not made Squid build something of their own, and we write down where they get stuck. Somebody who knows compilers is asked to read ours. | the results are published, whatever they say |
| **5. Aged** | A year in which somebody looked. The label for programs that people build themselves. | the claims in the headline have a year, and faults by strangers are found. Only then is 1.0 a question |

**What would make us stop.** If models finish more than ten points fewer tasks in Squid than in the better of Go and Python, or hand in as many wrong programs as finished, the reason for Squid does not hold. Then it stays what it is good for, the language of our own
programs, and this page says so.

## Who decides what gets built

A feature comes when a real program needs it, and not because another language has it. There are two such programs: one of more than 50,000 lines that is not public yet, and squid-lang.org. What people from outside get stuck on counts like a third.
Until step 4 is done, there are no new modules without such a need.

Known and waiting for it:

- Checking only what has changed. `squidc check` reads all 29,000 lines of the compiler in 0.06 s, so this waits until a real program takes more than half a second.
- Running only the tests that can come out differently: a signature shows which ones touch nothing outside, and their code whether anything has changed. The same limit.
- HTTP/3 has one thread for all connections. With a hundred of them, nghttpx answers thirteen times as many requests.
- WebSockets over HTTP/2.
- The debugger cannot change values and does not stop in tests.

Not planned: Windows, graphics cards, a registry before there are packages.
