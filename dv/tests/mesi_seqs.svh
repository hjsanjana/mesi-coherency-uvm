// -----------------------------------------------------------------------------
// Traffic patterns. Each core sequence generates `ops` requests whose
// addresses come from a pattern; virtual sequences start one per core.
// Store data is unique (core id + counter) so every load can be traced back
// to the exact store it observed.
// -----------------------------------------------------------------------------
typedef enum { PAT_RANDOM, PAT_FALSE_SHARING, PAT_TRUE_SHARING, PAT_SAME_SET,
               PAT_PINGPONG, PAT_READ_MOSTLY } mesi_pattern_e;

class mesi_core_seq extends uvm_sequence #(mesi_item);
  `uvm_object_utils(mesi_core_seq)
  int             core;
  int unsigned    ops = 200;
  int unsigned    hot_lines = 12;
  int unsigned    write_pct = 40;
  int unsigned    max_think = 3;
  mesi_pattern_e  pattern = PAT_RANDOM;
  int unsigned    stamp;

  function new(string name = "mesi_core_seq"); super.new(name); endfunction

  function bit [31:0] pick_addr(output bit we);
    int unsigned line, word;
    we = ($urandom_range(99) < write_pct);
    case (pattern)
      PAT_FALSE_SHARING: begin           // same lines, each core owns one word
        line = $urandom_range(0, 3);
        word = we ? core : $urandom_range(0, 3);
      end
      PAT_TRUE_SHARING: begin            // everybody hammers the same two words
        line = 0; word = $urandom_range(0, 1);
      end
      PAT_SAME_SET: begin                // lines that all map to set 0 -> evictions
        line = 8 * $urandom_range(0, 5); word = $urandom_range(0, 3);
      end
      PAT_PINGPONG: begin                // ownership bounces between writers
        line = 1; word = $urandom_range(0, 3); we = (core < 2) ? ($urandom_range(99) < 80) : 0;
      end
      PAT_READ_MOSTLY: begin             // many sharers, occasional writer -> big invalidations
        line = $urandom_range(0, 3); word = $urandom_range(0, 3);
        we = ($urandom_range(99) < 8);
      end
      default: begin
        line = $urandom_range(0, hot_lines - 1); word = $urandom_range(0, 3);
      end
    endcase
    return (line << 4) | (word << 2);
  endfunction

  task body();
    for (int n = 0; n < ops; n++) begin
      mesi_item it = mesi_item::type_id::create("it");
      bit w;
      bit [31:0] a = pick_addr(w);
      start_item(it);
      if (!it.randomize() with { addr == a; we == w; think <= max_think; })
        `uvm_fatal("SEQ", "randomize failed")
      it.wdata = {core[7:0], 24'(++stamp)};
      finish_item(it);
    end
  endtask
endclass


class mesi_vseq extends uvm_sequence;
  `uvm_object_utils(mesi_vseq)
  `uvm_declare_p_sequencer(mesi_vseqr)
  mesi_pattern_e pattern = PAT_RANDOM;
  function new(string name = "mesi_vseq"); super.new(name); endfunction

  task body();
    mesi_core_seq s[N_CORES];
    foreach (s[i]) begin
      s[i] = mesi_core_seq::type_id::create($sformatf("core%0d_seq", i));
      s[i].core      = i;
      s[i].pattern   = pattern;
      s[i].ops       = p_sequencer.cfg.ops_per_core;
      s[i].hot_lines = p_sequencer.cfg.hot_lines;
      s[i].write_pct = p_sequencer.cfg.write_pct;
      s[i].max_think = p_sequencer.cfg.max_think;
    end
    fork
      s[0].start(p_sequencer.core_sqr[0]);
      s[1].start(p_sequencer.core_sqr[1]);
      s[2].start(p_sequencer.core_sqr[2]);
      s[3].start(p_sequencer.core_sqr[3]);
    join
  endtask
endclass


// Upgrade storm: every core reads the same lines (S everywhere), then all
// of them write at once - only one BusUpgr can win, the others lose their S
// copy while waiting and must turn their upgrade into a BusRdX.
class mesi_upgrade_race_vseq extends uvm_sequence;
  `uvm_object_utils(mesi_upgrade_race_vseq)
  `uvm_declare_p_sequencer(mesi_vseqr)
  int unsigned rounds = 60;
  function new(string name = "mesi_upgrade_race_vseq"); super.new(name); endfunction

  task one(int core, bit [31:0] addr, bit we, bit [31:0] data);
    mesi_item it = mesi_item::type_id::create("it");
    it.addr = addr; it.we = we; it.wdata = data; it.think = 0;
    p_sequencer.core_sqr[core].execute_item(it);
  endtask

  task body();
    for (int r = 0; r < rounds; r++) begin
      bit [31:0] a = (($urandom_range(0, 5)) << 4) | ($urandom_range(0, 3) << 2);
      fork
        begin one(0, a, 0, 0); one(0, a, 1, {8'h0, 24'(r)}); end
        begin one(1, a, 0, 0); one(1, a, 1, {8'h1, 24'(r)}); end
        begin one(2, a, 0, 0); one(2, a, 1, {8'h2, 24'(r)}); end
        begin one(3, a, 0, 0); one(3, a, 1, {8'h3, 24'(r)}); end
      join
    end
  endtask
endclass


// Message passing: core 0 writes a payload then a flag; core 1 spins on the
// flag and then reads the payload. With coherent blocking cores the payload
// must always be visible once the flag is - an end-to-end ordering check on
// top of the per-load scoreboard.
class mesi_producer_consumer_vseq extends uvm_sequence;
  `uvm_object_utils(mesi_producer_consumer_vseq)
  `uvm_declare_p_sequencer(mesi_vseqr)
  int unsigned messages = 40;
  function new(string name = "mesi_producer_consumer_vseq"); super.new(name); endfunction

  localparam bit [31:0] FLAG = 32'h0000_0100, DATA = 32'h0000_0040;

  task access(int core, bit [31:0] addr, bit we, bit [31:0] wd, output bit [31:0] rd);
    mesi_item it = mesi_item::type_id::create("it");
    it.addr = addr; it.we = we; it.wdata = wd; it.think = $urandom_range(0, 2);
    p_sequencer.core_sqr[core].execute_item(it);
    rd = it.rdata;
  endtask

  task body();
    bit [31:0] d;
    fork
      // producer
      for (int m = 1; m <= messages; m++) begin
        for (int w = 0; w < 4; w++) access(0, DATA + 4 * w, 1, (m << 8) | w, d);
        access(0, FLAG, 1, m, d);
        // wait for the acknowledgement before the next message
        do access(0, FLAG + 4, 0, 0, d); while (d != m);
      end
      // consumer
      for (int m = 1; m <= messages; m++) begin
        do access(1, FLAG, 0, 0, d); while (d != m);
        for (int w = 0; w < 4; w++) begin
          access(1, DATA + 4 * w, 0, 0, d);
          if (d != ((m << 8) | w))
            `uvm_error("ORDERING", $sformatf("message %0d word %0d: saw %08h after the flag", m, w, d))
        end
        access(1, FLAG + 4, 1, m, d);
      end
      // cores 2 and 3 add interfering traffic on the same lines
      for (int k = 0; k < 4 * messages; k++) access(2, DATA + 4 * $urandom_range(0, 3), 0, 0, d);
      for (int k = 0; k < 4 * messages; k++) access(3, 32'h0000_0080 + 16 * $urandom_range(0, 3), 1, k, d);
    join
  endtask
endclass
