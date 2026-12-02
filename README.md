# 4-core MESI cache-coherent subsystem + UVM verification

[![ci](https://github.com/hjsanjana/mesi-coherency-uvm/actions/workflows/ci.yml/badge.svg)](https://github.com/hjsanjana/mesi-coherency-uvm/actions/workflows/ci.yml)
[![mutation testing](https://github.com/hjsanjana/mesi-coherency-uvm/actions/workflows/mutation.yml/badge.svg)](https://github.com/hjsanjana/mesi-coherency-uvm/actions/workflows/mutation.yml)
![simulator](https://img.shields.io/badge/simulator-Verilator%205%20(open%20source)-blue)

Four private L1 data caches kept coherent with the **MESI** protocol over an
atomic **snooping bus** with a round-robin arbiter, cache-to-cache transfers
and a shared memory, plus a UVM environment with **per-core agents**, a
**coherency scoreboard**, **protocol checkers** and directed **race**
scenarios.

## The design

```
   core0        core1        core2        core3          (UVM agents: blocking load/store)
     │            │            │            │
 ┌───▼───┐    ┌───▼───┐    ┌───▼───┐    ┌───▼───┐
 │ L1 $0 │    │ L1 $1 │    │ L1 $2 │    │ L1 $3 │       8 sets x 16 B, write-back/allocate
 │ MESI  │    │ MESI  │    │ MESI  │    │ MESI  │       snoop port + core FSM
 └───┬───┘    └───┬───┘    └───┬───┘    └───┬───┘
     └─── req/gnt ┴──── snoop broadcast ─────┴──────┐
                 ┌──────────────────────────────────▼─┐
                 │ mesi_bus: RR arbiter, hit/dirty     │──► shared memory (MEM_LAT cycles)
                 │ collection, cache-to-cache + flush  │
                 └─────────────────────────────────────┘
```

| Bus transaction | Issued on | Effect on other caches | Data from |
|---|---|---|---|
| `BusRd` | read miss | M -> S (flush to memory), E -> S | M owner (cache-to-cache) or memory |
| `BusRdX` | write miss | M/E/S -> I | M owner or memory |
| `BusUpgr` | write hit in S | S -> I | none |
| `BusWB` | eviction of an M line | none | evicting cache -> memory |

Transactions are **atomic**: the requester fills in the completion cycle and
the bus re-arbitrates only in the next cycle, so every later snoop sees the
filled line.

### The races, and how the RTL handles them

| Race | What happens | Handling | Directed by |
|---|---|---|---|
| **Upgrade race** | Two caches hold S and both write. One `BusUpgr` wins and invalidates the other, whose own pending upgrade is now stale (it no longer has the data). | The bus command is chosen *at grant time*: a stale upgrade is issued as `BusRdX`. | `mesi_upgrade_race_test` |
| **Writeback race** | A cache waits to evict an M line, and another cache's `BusRd`/`BusRdX` snoops and flushes that line first. | At grant, if the victim is no longer M the writeback is skipped and the miss is issued directly. | `mesi_eviction_test` |
| **Snoop collision** | A core's write hit and a snoop to the same line in the same cycle. | The local access retries one cycle later, after the snoop's state change. | `mesi_pingpong_test`, `mesi_true_sharing_test` |

## Verification

```
            mesi_vseqr ── virtual sequences (random, false/true sharing, same-set
            │             evictions, ping-pong, read-mostly, upgrade storm,
            │             producer/consumer)
  core0..3 agents: sequencer ─► driver ─► DUT ─► monitor ─┐
                                                          ▼
                     mesi_scoreboard: golden memory in completion order
                     mesi_coverage:   MESI arcs x cause, bus cases, races
                     mesi_sva:        SWMR, clean data == memory, bus protocol,
                                      bounded request latency (starvation)
```

**Scoreboard (values).** Each store updates a golden memory at its
completion cycle, and each load must return the latest store to that word
in global completion order. Store data is unique (core ID plus a counter),
so a wrong value identifies the exact store that leaked. At the end, every
written word is read back through a backdoor (from the M copy if there is
one, otherwise from memory) and must hold its last stored value.

**SVA (state, every cycle):**
* **SWMR (single writer, multiple readers):** for every line, either one cache holds it in M or E and nobody else has it, or every copy is S.
* **Data-value invariant:** every clean copy (S or E) is identical to memory.
* One grant at a time, grants only to requesters, requests held until granted.
* **Bounded latency:** no core waits more than 400 cycles. Round-robin arbitration must prevent starvation.

**Coverage:** all 12 legal MESI arcs, tracked per *line* (state + tag) so
that a replacement is not confused with a transition. Also every bus case
(command x number of sharers x dirty supplier, 15 bins), evicted-victim
states, and the three races above.

**Producer/consumer test:** core 0 writes a 4-word message and then a flag;
core 1 spins on the flag and reads the message while cores 2 and 3 add
interfering traffic. Seeing the flag but stale data is reported as an
ordering violation, an end-to-end check on top of the per-load scoreboard.

## Results

| | |
|---|---|
| **Regression** | 8 tests x 3 seeds: **24/24 pass**, **20,356 loads** checked against the golden memory, plus a backdoor check of the final value of every written word |
| **Bus traffic** | 44,493 MESI line transitions and 23,973 bus transactions per regression |
| **Races exercised** | 1,668 upgrade->RdX conversions, 386 cancelled writebacks, 1,910 snoop collisions |
| **Functional coverage** | **100%** (32/32 bins) merged with [dvreg](https://github.com/hjsanjana/dv-regression-framework): 12/12 MESI arcs, 15/15 bus cases, both eviction types, 3/3 races |
| **Mutation testing** | **10/10** injected protocol bugs detected (below) |

A single random seed already closes the coverage model, so the directed
patterns exist for race *density* and bug-finding power. The mutation table
shows the writeback race is only caught by the same-set eviction pattern,
even though random traffic also covers the race bin.


## Mutation testing

`make bugs` injects realistic protocol bugs one at a time and runs the test
list until a checker fires.

**Result: 10/10 injected protocol bugs detected.**

| Injected bug | Caught by | Checker | First report |
|---|---|---|---|
| **`upgrade_race_not_handled`**<br><sub>A pending BusUpgr whose S copy was invalidated is still issued as BusUpgr (the core writes into a line it no longer holds)</sub> | mesi_random_test (seed 1) | COHERENCE | <sub>core2 LD [00000050] 00000037 (issued @0, done @734): expected 03000044 (latest store in...</sub> |
| **`snoop_rd_keeps_exclusive`**<br><sub>On a snooped BusRd an M/E owner supplies data but keeps its exclusive state</sub> | mesi_upgrade_race_test (seed 1) | SVA_SWMR | <sub>line 0000001: cache 0=ST_M and cache 1=ST_S</sub> |
| **`exclusive_despite_sharers`**<br><sub>A read miss is filled in E even when other caches reported a shared copy</sub> | mesi_upgrade_race_test (seed 1) | SVA_SWMR | <sub>line 0000001: cache 0=ST_S and cache 1=ST_E</sub> |
| **`no_flush_on_dirty_snoop`**<br><sub>Cache-to-cache transfer of a dirty line without writing it back to memory</sub> | mesi_upgrade_race_test (seed 1) | SVA_DATA | <sub>cache 3 line 0000002 is ST_S but differs from memory: cache 000000000300000100000000000...</sub> |
| **`dirty_victim_dropped`**<br><sub>Eviction of a modified line without a writeback (data loss)</sub> | mesi_random_test (seed 1) | COHERENCE | <sub>core0 LD [0000008c] 00000000 (issued @0, done @149): expected 0000000a (latest store in...</sub> |
| **`snoop_collision_ignored`**<br><sub>A local write hit is allowed in the same cycle as a snoop to the same line</sub> | mesi_random_test (seed 1) | SVA_SWMR | <sub>line 0000006: cache 0=ST_M and cache 1=ST_M</sub> |
| **`upgrade_does_not_invalidate`**<br><sub>Sharers ignore BusUpgr (only BusRdX invalidates)</sub> | mesi_upgrade_race_test (seed 1) | SVA_SWMR | <sub>line 0000001: cache 0=ST_M and cache 1=ST_S</sub> |
| **`fixed_priority_arbiter`**<br><sub>Arbiter always restarts from core 0 instead of rotating (starvation under contention)</sub> | mesi_true_sharing_test (seed 1) | SVA_LIVE | <sub>core 3 request pending for 400 cycles (starvation/deadlock)</sub> |
| **`writeback_race_not_handled`**<br><sub>A pending writeback is still issued after a snoop already flushed the victim</sub> | mesi_eviction_test (seed 1) | SVA_DATA | <sub>cache 0 line 0000010 is ST_S but differs from memory: cache 010000810300006f0300007c010...</sub> |
| **`done_before_fill`**<br><sub>Completion is registered one cycle late, so the bus re-arbitrates before the requester has filled (non-atomic transaction)</sub> | mesi_upgrade_race_test (seed 1) | SVA_SWMR | <sub>line 0000001: cache 0=ST_S and cache 1=ST_E</sub> |

* **The SWMR and data-value assertions catch most protocol bugs at the cycle
  the illegal state appears**, often before any core reads a wrong value.
* **`fixed_priority_arbiter` is functionally correct.** Every value is
  right; it only starves a core. It is caught by the bounded-latency
  assertion under the contention of `mesi_true_sharing_test`.
* **`writeback_race_not_handled`** needs a pending eviction to be snooped
  before its grant. Only the same-set eviction pattern creates that, so the
  directed traffic patterns earn their place next to random traffic.


## Running it

```bash
make sim                                     # Verilator 5.x, UVM fetched automatically
make run TEST=mesi_upgrade_race_test SEED=3
make regress SEEDS=4                         # every test x 4 seeds, merged coverage
make bugs                                    # mutation testing
make lint
```

## Layout

```
rtl/mesi_pkg.sv     parameters, MESI states, bus commands
rtl/mesi_cache.sv   L1 cache: arrays, core FSM, snoop port, race handling
rtl/mesi_bus.sv     arbiter, snoop broadcast, cache-to-cache, memory
rtl/mesi_top.sv     4 caches + bus
dv/env/             config, item, agent, scoreboard, coverage, env
dv/tests/           sequences (traffic patterns, races) and tests
dv/sva/mesi_sva.sv  coherence invariants and bus protocol checks
bugs/               injected-bug catalogue
```

## License

MIT
