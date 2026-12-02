# Design notes and interview walkthrough

## Why an atomic bus?

A split-transaction bus has better throughput, but it creates transient
states (IS, IM, SM...) and many more races. An atomic bus with a
single-cycle broadcast keeps the protocol to four stable states and still
has the three classic races (upgrade, writeback, snoop collision). It is
small enough to verify thoroughly and to explain on a whiteboard.

## Where is the serialization point?

The **grant cycle**. The winner's command is broadcast, every other cache
answers (hit/dirty) and updates its state at the end of that cycle. The
requester fills in the completion cycle, and the bus re-arbitrates only in
the *next* cycle. One of the injected bugs (`done_before_fill`) moves
completion one cycle late, which lets a second transaction be snooped
before the first one fills. The SWMR assertion catches it.

## Why is the scoreboard ordered by completion time?

With blocking cores and an atomic bus, the cycle in which a load or store
completes (reads or writes the cache array) is a valid global order. Every
load must therefore return the latest store before it in that order. Stores
in the same cycle are applied before loads. A same-cycle store and load to
one line is impossible in a correct design, and SWMR would flag it anyway.

## Why assertions *and* a scoreboard?

The scoreboard checks *values*, but only when a load happens. A bug that
creates two M copies is only seen once a later load reads the wrong value,
possibly thousands of cycles after the cause. SWMR and the data-value
invariant are checked on every cycle, so they fire at the cycle the illegal
state appears.

## A checker bug worth remembering

The first version of the data-value invariant fired on every run, while the
scoreboard showed zero coherence violations. The cause was in the checker:
`int unsigned line = {...};` declared *inside* an `always_ff` loop has
static lifetime. The initializer runs once at time zero and `line` stays 0
forever. Declaring the variable outside and assigning it in the loop fixed
it. Lesson: when a checker and a scoreboard disagree, suspect the checker
too.

## Coverage per line, not per set

A direct-mapped set can go from S to E because line A was replaced by line
B. That is not a MESI transition. Coverage compares state *and tag*, so a
replacement is recorded as an eviction of A plus an I->E arc for B. The 12
legal arcs are explicit bins.

## Questions to expect

* *Why does BusUpgr exist when BusRdX would work?* It saves the data
  transfer: the writer already has the (clean) data.
* *How is E useful?* A read miss with no sharers gets E, and a later write
  is silent (E->M) with no bus transaction. This is common for private data.
* *What about MOESI?* O(wned) lets a dirty line be shared without a memory
  write-back on BusRd. Here a BusRd that hits M flushes to memory.
* *How would this change for a directory protocol?* Snoops become directed
  messages, and there are transient states and acknowledgement counting,
  with much more race coverage needed.
