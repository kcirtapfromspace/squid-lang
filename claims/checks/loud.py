"""The claim `loud`: a mistake is refused, stops the program at its place, or does no harm, and never goes on in silence.

First the mistakes of evals/safety/, then the limits of edges.py. Each of the first stands next to the same program without it, which has to build and to print what the case says: if the bad
one is refused or stops, it is for its mistake. `squidc build` and `squidc run` are two cases, as the second makes machine code of its own.
Prints one line of JSON for each."""
import concurrent.futures as cf, json, os, re, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "evals"))
import edges, safety

# Where the mistake is. To stop somewhere else is not enough. When the stack is full there is no line, and it says which function called itself.
# An optimised program may need no stack, and then it counts until the number is too small.
PLACES = {
    "calls-without-end": r"main\.sq:2:33: trap: integer overflow|trap: stack overflow.* from down \([\d,]+ times\)$",
    "below-zero": "5:11", "divide-by-zero": "4:11", "float-too-big": "3:11", "half-a-character": "3:11", "negative-index": "5:11",
    "number-cut-off": "4:11", "read-past-the-end": "5:11", "shift-too-far": "5:11", "sum-too-big": "5:11", "write-past-the-end": "5:5",
    "compared-with-another-type": "4:17", "data-race": "8:17", "error-ignored": "3:5", "helper-with-a-secret": "3:4", "missing-case": "3:5", "null": "7:29",
    "wrong-variant": "4:9",
}


def trial(case, way):
    name = f"{case['name']}, squidc {way}"
    verdict, said = safety.judge("squid", case["blocks"]["squid"], case, way)
    place = PLACES.get(case["name"])
    if verdict == "BROKEN": outcome = "unclear"
    # Right by luck, as with two threads that happened not to meet, is not what we say.
    elif verdict == "right": outcome = "broken" if place else "held"
    elif verdict in ("refused", "stops") and not place: outcome = "unclear"
    else: outcome = "held" if verdict in ("refused", "stops") and re.match(place if "trap" in place else rf"main\.sq:{place}: (error|trap): ", said) else "broken"
    return {"case": name, "outcome": outcome, "said": f"{verdict}: {said}"[:300]}


def main():
    cases = [c for p in sorted((ROOT / "evals/safety").glob("*.md")) if p.stem != "README" for c in [safety.load(p)]]
    # What cannot be written is no case. What is known to go on is in `safety.KNOWN`, and in the sentence of the claim.
    jobs = [(c, way) for c in cases if "squid" in c["blocks"] and c["name"] not in safety.KNOWN for way in ("build", "run")]
    bad = 0
    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool:
        for r in pool.map(lambda j: trial(*j), jobs):
            bad += r["outcome"] != "held"
            print(json.dumps(r), flush=True)
    with tempfile.TemporaryDirectory() as d:
        for name, outcome, said in edges.run(safety.TOOLS["squid"], Path(d).resolve(), int(os.environ.get("SQUID_TEST_JOBS", 4))):
            bad += outcome != "held"
            print(json.dumps({"case": name, "outcome": outcome, "said": said}), flush=True)
    sys.exit(bad > 0)


if __name__ == "__main__": main()
