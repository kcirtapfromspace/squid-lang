"""The claim `input`: what comes from outside cannot stop a program that uses the library, or make it work or remember without end.

Runs the adversarial pure-Squid decoder harness (evals/security/decoders.py) across
Squid's stdlib decoders (text, structured formats, archives, compression, media, fonts,
Parquet) under explicit per-input wall-time and peak-RSS bounds, both optimised and
under `--sanitize` (AddressSanitizer, UndefinedBehaviorSanitizer, LeakSanitizer).

Prints one line of JSON for each case in the claims/claims.py protocol."""
import json, os, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
if os.path.dirname(SQUIDC):
    SQUIDC = os.path.abspath(SQUIDC)
os.environ["SQUIDC"] = SQUIDC

sys.path.insert(0, str(ROOT / "evals/security"))
import decoders


def main():
    decoders.SQUIDC = SQUIDC
    jobs = int(os.environ.get("SQUID_TEST_JOBS", 4))
    with_sanitize = "--no-sanitize" not in sys.argv[1:]
    try:
        rc = decoders.run_suite(with_sanitize=with_sanitize, jobs=jobs, jsonl=True)
    except Exception as exc:
        print(json.dumps({"case": "decoder harness setup", "outcome": "unclear", "said": str(exc)[:300]}), flush=True)
        sys.exit(2)
    sys.exit(rc)


if __name__ == "__main__":
    main()
