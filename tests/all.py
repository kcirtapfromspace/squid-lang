#!/usr/bin/env python3
"""Every check, side by side. Says what failed. Options go to the random programs: all.py [COUNT] [FIRST_SEED]

SQUID_SKIP names suites to leave out, for machines that cannot measure time."""
import os, sys, time
from suites import suites

start = time.time()
names = ["cache", "run", "kept", "std", "cli", "confine", "docs", "lsp", "regex", "libs", "libs_numbers", "libs_services", "term", "libs_media", "libs_packing", "fuzz", "flow", "views", "shapes", "lengths", "alias", "threads", "output", "steady",
         "audit", "cfuzz", "prove", "prove_fuzz", "http_stress", "https", "http2", "http3", "ws", "tls", "profile", "wasm", "postgres", "debug"]
# Not about the compiler: the Python around it.
names += ["scripts"]
good = suites(names, random_args=sys.argv[1:])
left = len(names) - len(good)
print(f"{sum(good)} of {len(good)}{f' ({left} left out)' if left else ''} in {time.time() - start:.0f} s")
sys.exit(not all(good))
