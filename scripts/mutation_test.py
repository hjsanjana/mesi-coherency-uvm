#!/usr/bin/env python3
"""
Mutation testing for the MESI verification environment.

Each entry in bugs/mutations.json is a realistic RTL bug. For every mutant
the RTL is copied, the bug is injected, the testbench is rebuilt and the
bug-hunt test list is run until some checker fails. A mutant that survives
the whole list means the testbench has a blind spot.

    scripts/mutation_test.py [--only ID[,ID...]] [--jobs N]

Writes build/mutants/report.md and report.json.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "mutants"

# Cheapest / broadest first. Each entry: (test, seed, extra plusargs)
HUNT_LIST = [
    ("mesi_random_test", 1, ""),
    ("mesi_upgrade_race_test", 1, ""),
    ("mesi_true_sharing_test", 1, ""),
    ("mesi_eviction_test", 1, ""),
    ("mesi_false_sharing_test", 1, ""),
    ("mesi_pingpong_test", 1, ""),
    ("mesi_read_mostly_test", 1, ""),
    ("mesi_producer_consumer_test", 1, ""),
    ("mesi_random_test", 2, ""),
    ("mesi_eviction_test", 2, ""),
]
PERF_LIST = []

CHECKER_RE = re.compile(r"UVM_(ERROR|FATAL)[^\[]*\[([A-Z_]+)\]\s*(.*)")


def sh(cmd, log, cwd=ROOT, timeout=3600):
    with open(log, "w") as f:
        return subprocess.run(cmd, cwd=cwd, stdout=f, stderr=subprocess.STDOUT,
                              shell=True, timeout=timeout).returncode


def first_failure(log_text):
    for line in log_text.splitlines():
        m = CHECKER_RE.search(line)
        if m:
            return m.group(2), m.group(3).strip()[:140]
    if "%Error" in log_text:
        return "SIM", "simulator error"
    return "TEST", "test did not pass"


def run_tests(sim, work, jobs, items):
    """Run (name, cmd) items, `jobs` at a time; return the first failure."""
    from concurrent.futures import ThreadPoolExecutor, as_completed
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        futs = {}
        it = iter(items)
        def submit_next():
            try:
                name, cmd = next(it)
            except StopIteration:
                return
            log = work / f"{name.replace(' ', '_').replace(':', '')}.log"
            futs[pool.submit(sh, cmd, log)] = (name, log)
        for _ in range(jobs):
            submit_next()
        while futs:
            done = next(as_completed(futs))
            name, log = futs.pop(done)
            text = log.read_text(errors="replace")
            if "TEST PASSED" not in text:
                for f in futs:
                    f.cancel()
                return name, text
            submit_next()
    return None, None


def run_mutant(mut, perf_budget, jobs):
    """Build the mutant incrementally in a shared work area, then hunt."""
    mid = mut["id"]
    shared = OUT / "_work"
    logs = OUT / mid
    shutil.rmtree(logs, ignore_errors=True)
    logs.mkdir(parents=True)
    (shared / "rtl").mkdir(parents=True, exist_ok=True)
    for f in (ROOT / "rtl").glob("*.sv"):
        shutil.copy(f, shared / "rtl" / f.name)
    target = shared / "rtl" / mut["file"]
    src = target.read_text()
    if mut["find"] not in src:
        return {**mut, "status": "ERROR", "detail": "mutation pattern not found in RTL"}
    target.write_text(src.replace(mut["find"], mut["replace"], 1))

    t0 = time.time()
    rc = sh(f"make sim BUILD={shared} RTL_DIR={shared}/rtl", logs / "build.out")
    if rc != 0:
        return {**mut, "status": "COMPILE_FAIL", "detail": "mutant did not compile"}
    sim = shared / "obj" / "Vtb_top"

    items = [(f"{t} (seed {s})", f"{sim} +UVM_TESTNAME={t} +verilator+seed+{s} {x}")
             for t, s, x in HUNT_LIST]
    for prog in PERF_LIST:
        elf = ROOT / "build" / "sw" / prog
        if elf.exists():
            items.append((f"perf gate: {prog}",
                          f"{sim} +UVM_TESTNAME=rv_elf_test +elf={elf} +max_cpi={perf_budget[prog]}"))
    name, text = run_tests(sim, logs, jobs, items)
    secs = round(time.time() - t0)
    if name is None:
        return {**mut, "status": "SURVIVED", "detail": "no checker fired", "secs": secs}
    checker, msg = first_failure(text)
    return {**mut, "status": "KILLED", "test": name, "checker": checker, "detail": msg, "secs": secs}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    args = ap.parse_args()

    muts = json.loads((ROOT / "bugs" / "mutations.json").read_text())
    if args.only:
        keep = set(args.only.split(","))
        muts = [m for m in muts if m["id"] in keep]
    budget = {}
    OUT.mkdir(parents=True, exist_ok=True)

    results = []
    for m in muts:
        r = run_mutant(m, budget, args.jobs)
        print(f"[{r['status']:>8}] {m['id']:<28} {r.get('test', '')}  {r.get('checker', '')}", flush=True)
        results.append(r)

    killed = sum(r["status"] == "KILLED" for r in results)
    lines = [f"# Mutation testing: {killed}/{len(results)} injected bugs detected\n",
             "| Bug | What was broken | Caught by | Checker | First message |",
             "|---|---|---|---|---|"]
    for r in results:
        lines.append("| `{}` | {} | {} | {} | {} |".format(
            r["id"], r["desc"], r.get("test", "-") if r["status"] == "KILLED" else f"**{r['status']}**",
            r.get("checker", "-"), r.get("detail", "").replace("|", "/")))
    (OUT / "report.md").write_text("\n".join(lines) + "\n")
    (OUT / "report.json").write_text(json.dumps(results, indent=2))
    print("\n".join(lines))
    sys.exit(0 if killed == len(results) else 1)


if __name__ == "__main__":
    main()
