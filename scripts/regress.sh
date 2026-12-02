#!/usr/bin/env bash
# Random regression: every test x N seeds in parallel, merged functional coverage.
#   regress.sh <sim> <outdir> <seeds>
# (The full-featured runner with YAML test lists, failure triage and HTML
#  reports lives in the dv-regression-framework repository.)
set -uo pipefail
SIM="$1"; OUT="$2"; SEEDS="${3:-5}"
JOBS="${JOBS:-$(nproc)}"
TESTS="mesi_random_test mesi_upgrade_race_test mesi_false_sharing_test mesi_true_sharing_test
       mesi_eviction_test mesi_pingpong_test mesi_read_mostly_test mesi_producer_consumer_test"
mkdir -p "$OUT"
rm -f "$OUT"/*.log "$OUT"/*.dat

jobs_list() {
  for t in $TESTS; do
    for s in $(seq 1 "$SEEDS"); do
      seed=$(( (s * 7919 + ${#t} * 104729) % 100000 + 1 ))
      echo "$t $seed"
    done
  done
}

run_one() {
  local t=$1 s=$2
  "$SIM" +UVM_TESTNAME="$t" +verilator+seed+"$s" \
         +verilator+coverage+file+"$OUT/${t}_${s}.dat" > "$OUT/${t}_${s}.log" 2>&1
  if grep -q "TEST PASSED" "$OUT/${t}_${s}.log"; then echo "PASS $t $s"; else echo "FAIL $t $s"; fi
}
export -f run_one; export SIM OUT

start=$(date +%s)
jobs_list | xargs -P "$JOBS" -n 2 bash -c 'run_one "$0" "$1"' | tee "$OUT/results.txt"
end=$(date +%s)

pass=$(grep -c '^PASS' "$OUT/results.txt"); fail=$(grep -c '^FAIL' "$OUT/results.txt")
insns=$(grep -h "loads checked" "$OUT"/*.log | sed 's/.*\] \([0-9]*\) loads checked.*/\1/' | paste -sd+ | bc)
echo "-----------------------------------------------------------"
echo "regression: $pass passed, $fail failed, ${insns:-0} loads checked for coherence in $((end - start)) s"
if command -v verilator_coverage >/dev/null && ls "$OUT"/*.dat >/dev/null 2>&1; then
  verilator_coverage --write "$OUT/merged.dat" "$OUT"/*.dat >/dev/null 2>&1 && \
    echo "merged coverage: $OUT/merged.dat"
fi
[ "$fail" -eq 0 ]
