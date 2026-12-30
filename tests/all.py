#!/usr/bin/env python3
"""Every check, side by side. Says what failed. Options go to the random programs: all.py [COUNT] [FIRST_SEED]"""
import sys, time
from suites import suites

start = time.time()
good = suites(["run", "std", "cli", "docs", "lsp", "regex", "libs", "fuzz", "flow", "threads",
               "audit", "prove", "prove_fuzz", "http_stress", "ws", "tls", "profile", "wasm", "postgres"],
              random_args=sys.argv[1:] or ["200", "1"])
print(f"{sum(good)} of {len(good)} in {time.time() - start:.0f} s")
sys.exit(not all(good))
