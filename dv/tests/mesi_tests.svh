// -----------------------------------------------------------------------------
// Tests
// -----------------------------------------------------------------------------
class mesi_base_test extends uvm_test;
  `uvm_component_utils(mesi_base_test)
  mesi_env env;
  mesi_cfg cfg;
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  virtual function void configure(mesi_cfg c); endfunction
  virtual function uvm_sequence make_vseq();
    mesi_vseq v = mesi_vseq::type_id::create("vseq");
    v.pattern = PAT_RANDOM;
    return v;
  endfunction

  function void build_phase(uvm_phase phase);
    cfg = mesi_cfg::type_id::create("cfg");
    configure(cfg);
    cfg.apply_plusargs();
    uvm_config_db#(mesi_cfg)::set(this, "env", "cfg", cfg);
    env = mesi_env::type_id::create("env", this);
  endfunction

  task run_phase(uvm_phase phase);
    uvm_sequence v = make_vseq();
    phase.raise_objection(this);
    wait (env.agent[0].vif.rst_n === 1'b1);
    v.start(env.vseqr);
    #200ns;
    phase.drop_objection(this);
  endtask

  // Final memory image: the last written value of every word must be in the
  // owning cache (M) or in memory - checked through backdoor reads.
  function void check_phase(uvm_phase phase);
    int unsigned bad = 0;
    foreach (env.sb.golden[a]) begin
      bit [31:0] v = env.cov.vif.final_word(a);
      if (v !== env.sb.golden[a]) begin
        if (bad++ < 5)
          `uvm_error("FINAL", $sformatf("word %08h holds %08h, last store wrote %08h", a, v, env.sb.golden[a]))
      end
    end
    if (!bad) `uvm_info("FINAL", $sformatf("all %0d written words hold their last stored value",
                                           env.sb.golden.size()), UVM_LOW)
  endfunction

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errors = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errors == 0) `uvm_info("TEST", "*** TEST PASSED ***", UVM_NONE)
    else             `uvm_info("TEST", $sformatf("*** TEST FAILED *** (%0d errors)", errors), UVM_NONE)
  endfunction
endclass

class mesi_random_test extends mesi_base_test;
  `uvm_component_utils(mesi_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
endclass

`define MESI_PATTERN_TEST(NAME, PAT, CFG) \
class NAME extends mesi_base_test; \
  `uvm_component_utils(NAME) \
  function new(string name, uvm_component parent); super.new(name, parent); endfunction \
  virtual function void configure(mesi_cfg c); CFG endfunction \
  virtual function uvm_sequence make_vseq(); \
    mesi_vseq v = mesi_vseq::type_id::create("vseq"); \
    v.pattern = PAT; \
    return v; \
  endfunction \
endclass

`MESI_PATTERN_TEST(mesi_false_sharing_test, PAT_FALSE_SHARING, c.write_pct = 50;)
`MESI_PATTERN_TEST(mesi_true_sharing_test,  PAT_TRUE_SHARING,  c.write_pct = 50; c.max_think = 1;)
`MESI_PATTERN_TEST(mesi_eviction_test,      PAT_SAME_SET,      c.write_pct = 60;)
`MESI_PATTERN_TEST(mesi_pingpong_test,      PAT_PINGPONG,      c.max_think = 1;)
`MESI_PATTERN_TEST(mesi_read_mostly_test,   PAT_READ_MOSTLY,   c.max_think = 0;)

class mesi_upgrade_race_test extends mesi_base_test;
  `uvm_component_utils(mesi_upgrade_race_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function uvm_sequence make_vseq();
    return mesi_upgrade_race_vseq::type_id::create("vseq");
  endfunction
endclass

class mesi_producer_consumer_test extends mesi_base_test;
  `uvm_component_utils(mesi_producer_consumer_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function uvm_sequence make_vseq();
    return mesi_producer_consumer_vseq::type_id::create("vseq");
  endfunction
endclass
