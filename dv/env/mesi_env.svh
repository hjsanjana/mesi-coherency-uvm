// -----------------------------------------------------------------------------
// MESI verification environment
//   mesi_core_agent x4  : sequencer + driver (blocking core) + monitor
//   mesi_vseqr          : virtual sequencer coordinating the four cores
//   mesi_scoreboard     : golden memory, checks every load against the value
//                         of the most recent store in completion order
//   mesi_coverage       : MESI state transitions x cause, bus traffic, races
// -----------------------------------------------------------------------------

class mesi_cfg extends uvm_object;
  `uvm_object_utils(mesi_cfg)
  int unsigned ops_per_core  = 400;
  int unsigned hot_lines     = 12;    // address footprint in cache lines
  int unsigned write_pct     = 40;
  int unsigned max_think     = 3;     // idle cycles between requests
  int unsigned base_line     = 0;
  function new(string name = "mesi_cfg"); super.new(name); endfunction
  function void apply_plusargs();
    void'($value$plusargs("ops=%d", ops_per_core));
    void'($value$plusargs("hot_lines=%d", hot_lines));
    void'($value$plusargs("write_pct=%d", write_pct));
    void'($value$plusargs("max_think=%d", max_think));
  endfunction
endclass


class mesi_item extends uvm_sequence_item;
  `uvm_object_utils(mesi_item)
  rand bit          we;
  rand bit [31:0]   addr;
  rand bit [31:0]   wdata;
  rand int unsigned think;
  bit  [31:0]       rdata;
  int               core;
  longint unsigned  t_issue, t_done;
  constraint c_align { addr[1:0] == 0; }
  constraint c_think { think inside {[0:3]}; }
  function new(string name = "mesi_item"); super.new(name); endfunction
  function string convert2string();
    return $sformatf("core%0d %s [%08h] %08h (issued @%0d, done @%0d)", core, we ? "ST" : "LD",
                     addr, we ? wdata : rdata, t_issue, t_done);
  endfunction
endclass


// -----------------------------------------------------------------------------
// Agent
// -----------------------------------------------------------------------------
class mesi_core_driver extends uvm_driver #(mesi_item);
  `uvm_component_utils(mesi_core_driver)
  virtual mesi_core_if vif;
  int core;
  longint unsigned cycle;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task run_phase(uvm_phase phase);
    vif.drv.req <= 0;
    fork forever begin @(vif.drv); cycle++; end join_none
    forever begin
      mesi_item it;
      seq_item_port.get_next_item(it);
      repeat (it.think) @(vif.drv);
      while (!vif.drv.rst_n) @(vif.drv);
      vif.drv.req   <= 1;
      vif.drv.we    <= it.we;
      vif.drv.addr  <= it.addr;
      vif.drv.wdata <= it.wdata;
      it.t_issue = cycle;
      do @(vif.drv); while (!vif.drv.resp);
      vif.drv.req <= 0;
      it.rdata  = vif.drv.rdata;
      it.t_done = cycle;
      it.core   = core;
      seq_item_port.item_done();
    end
  endtask
endclass


class mesi_core_monitor extends uvm_monitor;
  `uvm_component_utils(mesi_core_monitor)
  virtual mesi_core_if vif;
  int core;
  uvm_analysis_port #(mesi_item) ap;
  longint unsigned cycle;
  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon);
      cycle++;
      if (vif.mon.rst_n && vif.mon.req && vif.mon.resp) begin
        mesi_item it = new("it");
        it.core   = core;
        it.we     = vif.mon.we;
        it.addr   = vif.mon.addr;
        it.wdata  = vif.mon.wdata;
        it.rdata  = vif.mon.rdata;
        it.t_done = cycle;
        ap.write(it);
      end
    end
  endtask
endclass


class mesi_core_agent extends uvm_agent;
  `uvm_component_utils(mesi_core_agent)
  uvm_sequencer #(mesi_item) sqr;
  mesi_core_driver           drv;
  mesi_core_monitor          mon;
  virtual mesi_core_if       vif;
  int                        core;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  function void build_phase(uvm_phase phase);
    sqr = uvm_sequencer#(mesi_item)::type_id::create("sqr", this);
    drv = mesi_core_driver ::type_id::create("drv", this);
    mon = mesi_core_monitor::type_id::create("mon", this);
    drv.vif = vif; drv.core = core;
    mon.vif = vif; mon.core = core;
  endfunction
  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass


class mesi_vseqr extends uvm_sequencer;
  `uvm_component_utils(mesi_vseqr)
  uvm_sequencer #(mesi_item) core_sqr[N_CORES];
  mesi_cfg cfg;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
endclass


// -----------------------------------------------------------------------------
// Scoreboard: coherence = every load returns the latest store to that word
// in the global completion order. Within one cycle stores are applied before
// loads (a same-cycle load/store to one line is impossible in a correct
// design and is caught separately by the SWMR assertion).
// -----------------------------------------------------------------------------
class mesi_scoreboard extends uvm_subscriber #(mesi_item);
  `uvm_component_utils(mesi_scoreboard)
  bit [31:0]   golden[int unsigned];
  mesi_item    pending[$];
  longint unsigned pending_cycle = -1;
  int unsigned n_loads, n_stores, n_err;
  int unsigned per_core[N_CORES];
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void write(mesi_item it);
    if (it.t_done != pending_cycle) flush_cycle();
    pending_cycle = it.t_done;
    pending.push_back(it);
  endfunction

  function void flush_cycle();
    foreach (pending[i]) if (pending[i].we) begin
      golden[pending[i].addr] = pending[i].wdata;
      n_stores++;
      per_core[pending[i].core]++;
    end
    foreach (pending[i]) if (!pending[i].we) begin
      bit [31:0] exp_v = golden.exists(pending[i].addr) ? golden[pending[i].addr] : 32'h0;
      n_loads++;
      per_core[pending[i].core]++;
      if (pending[i].rdata !== exp_v) begin
        n_err++;
        `uvm_error("COHERENCE", $sformatf("%s: expected %08h (latest store in completion order)",
                                         pending[i].convert2string(), exp_v))
      end
    end
    pending.delete();
  endfunction

  function void check_phase(uvm_phase phase);
    flush_cycle();
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COHERENCE", $sformatf("%0d loads checked, %0d stores, per core %p, %0d violations",
                                     n_loads, n_stores, per_core, n_err), UVM_NONE)
  endfunction
endclass


// -----------------------------------------------------------------------------
// Coverage
// -----------------------------------------------------------------------------
class mesi_coverage extends uvm_component;
  `uvm_component_utils(mesi_coverage)
  virtual mesi_probe_if vif;

  // Arcs are tracked per *line* (state + tag), so a replacement in a set is
  // seen as an eviction of the old line plus an I->X arc of the new one.
  int arc;          // cause*16 + from*4 + to
  int victim;       // state of an evicted line
  int bus_case;     // cmd*8 + sharers*2 + dirty
  int race;         // 1 upgr->rdx, 2 wb cancelled, 3 snoop collision

  covergroup cg_transition;
    option.per_instance = 1;
    cp_arc: coverpoint arc {
      // local (core access)
      bins rd_miss_to_S    = {0*16 + 0*4 + 1};
      bins rd_miss_to_E    = {0*16 + 0*4 + 2};
      bins wr_miss_to_M    = {0*16 + 0*4 + 3};
      bins upgrade_S_to_M  = {0*16 + 1*4 + 3};
      bins silent_E_to_M   = {0*16 + 2*4 + 3};
      bins writeback_M_to_I = {0*16 + 3*4 + 0};
      // snooped BusRd
      bins snp_rd_M_to_S   = {1*16 + 3*4 + 1};
      bins snp_rd_E_to_S   = {1*16 + 2*4 + 1};
      // snooped BusRdX
      bins snp_rdx_M_to_I  = {2*16 + 3*4 + 0};
      bins snp_rdx_E_to_I  = {2*16 + 2*4 + 0};
      bins snp_rdx_S_to_I  = {2*16 + 1*4 + 0};
      // snooped BusUpgr
      bins snp_upgr_S_to_I = {3*16 + 1*4 + 0};
    }
  endgroup

  covergroup cg_evict;
    option.per_instance = 1;
    cp_victim: coverpoint victim { bins S = {1}; bins E = {2}; }   // M victims leave via writeback
  endgroup

  covergroup cg_bus;
    option.per_instance = 1;
    cp_case: coverpoint bus_case {
      bins rd_from_memory    = {1*8 + 0*2};
      bins rd_1_sharer       = {1*8 + 1*2};
      bins rd_2_sharers      = {1*8 + 2*2};
      bins rd_3_sharers      = {1*8 + 3*2};
      bins rd_cache_to_cache = {1*8 + 1*2 + 1};
      bins rdx_from_memory   = {2*8 + 0*2};
      bins rdx_inv_1         = {2*8 + 1*2};
      bins rdx_inv_2         = {2*8 + 2*2};
      bins rdx_inv_3         = {2*8 + 3*2};
      bins rdx_cache_to_cache = {2*8 + 1*2 + 1};
      bins upgr_no_sharer    = {3*8 + 0*2};
      bins upgr_inv_1        = {3*8 + 1*2};
      bins upgr_inv_2        = {3*8 + 2*2};
      bins upgr_inv_3        = {3*8 + 3*2};
      bins writeback         = {4*8};
    }
  endgroup

  covergroup cg_race;
    option.per_instance = 1;
    cp_race: coverpoint race { bins upgrade_became_rdx = {1}; bins writeback_cancelled = {2};
                               bins snoop_collision = {3}; }
  endgroup

  int unsigned n_trans, n_tx;
  int unsigned races[4];
  logic [N_CORES-1:0] last_snoop_valid, last_snoop_hit;
  bus_cmd_e           last_snoop_cmd;
  int                 last_snoop_set;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_transition = new();
    cg_evict      = new();
    cg_bus        = new();
    cg_race       = new();
  endfunction

  task run_phase(uvm_phase phase);
    mesi_e       pst [N_CORES][8];
    logic [24:0] ptag[N_CORES][8];
    bit          started;
    forever begin
      @(vif.mon);
      if (!vif.mon.rst_n) begin started = 0; continue; end
      if (started) begin
        for (int i = 0; i < N_CORES; i++) begin
          for (int s = 0; s < 8; s++) begin
            mesi_e cs = vif.mon.st[i][s];
            mesi_e ps = pst[i][s];
            if (cs == ps && (cs == ST_I || vif.mon.tag[i][s] == ptag[i][s])) continue;
            begin
              int cause = 0;
              if (last_snoop_valid[i] && last_snoop_hit[i] && last_snoop_set == s)
                cause = (last_snoop_cmd == BUS_RD) ? 1 : (last_snoop_cmd == BUS_RDX) ? 2 : 3;
              if (ps != ST_I && cs != ST_I && vif.mon.tag[i][s] != ptag[i][s]) begin
                victim = int'(ps);                        // replacement
                cg_evict.sample();
                ps = ST_I;
              end
              arc = cause * 16 + int'(ps) * 4 + int'(cs);
              cg_transition.sample();
              n_trans++;
            end
          end
        end
      end
      started = 1;
      for (int i = 0; i < N_CORES; i++)
        for (int s = 0; s < 8; s++) begin
          pst[i][s]  = vif.mon.st[i][s];
          ptag[i][s] = vif.mon.tag[i][s];
        end

      // bus transaction, sampled in its grant cycle
      if (|vif.mon.gnt) begin
        bit dirty = |(vif.mon.snoop_dirty & vif.mon.snoop_valid);
        int sh    = $countones(vif.mon.snoop_hit & vif.mon.snoop_valid);
        bus_case = int'(vif.mon.gnt_cmd) * 8 + sh * 2 + int'(dirty);
        cg_bus.sample();
        n_tx++;
        for (int i = 0; i < N_CORES; i++) if (vif.mon.gnt[i]) begin
          // core FSM encodings (mesi_cache): 1 = WB_WAIT, 3 = UPGR_WAIT
          if (vif.mon.fsm[i] == 3 && vif.mon.gnt_cmd == BUS_RDX) begin
            race = 1; cg_race.sample(); races[1]++;
          end
          if (vif.mon.fsm[i] == 1 && vif.mon.gnt_cmd inside {BUS_RD, BUS_RDX}) begin
            race = 2; cg_race.sample(); races[2]++;
          end
        end
      end
      if (|vif.mon.collision) begin race = 3; cg_race.sample(); races[3]++; end
      last_snoop_valid = vif.mon.snoop_valid;
      last_snoop_hit   = vif.mon.snoop_hit;
      last_snoop_cmd   = vif.mon.snoop_cmd;
      last_snoop_set   = int'(vif.mon.snoop_line[2:0]);
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("COVERAGE", $sformatf({"state arcs %.1f%%, evictions %.1f%%, bus %.1f%%, races %.1f%% ",
                                      "(%0d line transitions, %0d bus transactions; races: upgr->rdx %0d, ",
                                      "wb cancelled %0d, snoop collisions %0d)"},
                                     cg_transition.get_coverage(), cg_evict.get_coverage(),
                                     cg_bus.get_coverage(), cg_race.get_coverage(),
                                     n_trans, n_tx, races[1], races[2], races[3]), UVM_NONE)
  endfunction
endclass


class mesi_env extends uvm_env;
  `uvm_component_utils(mesi_env)
  mesi_cfg         cfg;
  mesi_core_agent  agent[N_CORES];
  mesi_vseqr       vseqr;
  mesi_scoreboard  sb;
  mesi_coverage    cov;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    virtual mesi_probe_if pvif;
    if (!uvm_config_db#(mesi_cfg)::get(this, "", "cfg", cfg)) `uvm_fatal("CFG", "no cfg")
    for (int i = 0; i < N_CORES; i++) begin
      agent[i] = mesi_core_agent::type_id::create($sformatf("core%0d", i), this);
      agent[i].core = i;
      if (!uvm_config_db#(virtual mesi_core_if)::get(this, "", $sformatf("core_vif%0d", i), agent[i].vif))
        `uvm_fatal("VIF", $sformatf("core_vif%0d missing", i))
    end
    vseqr = mesi_vseqr::type_id::create("vseqr", this);
    vseqr.cfg = cfg;
    sb  = mesi_scoreboard::type_id::create("sb", this);
    cov = mesi_coverage::type_id::create("cov", this);
    if (!uvm_config_db#(virtual mesi_probe_if)::get(this, "", "probe_vif", cov.vif)) `uvm_fatal("VIF", "probe")
  endfunction

  function void connect_phase(uvm_phase phase);
    for (int i = 0; i < N_CORES; i++) begin
      vseqr.core_sqr[i] = agent[i].sqr;
      agent[i].mon.ap.connect(sb.analysis_export);
    end
  endfunction
endclass
