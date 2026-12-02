// -----------------------------------------------------------------------------
// tb_top.sv - 4-core MESI subsystem testbench
// -----------------------------------------------------------------------------
`include "uvm_macros.svh"

package mesi_tb_pkg;
  import uvm_pkg::*;
  import mesi_pkg::*;
  `include "mesi_env.svh"
  `include "mesi_seqs.svh"
  `include "mesi_tests.svh"
endpackage : mesi_tb_pkg


module tb_top;
  import uvm_pkg::*;
  import mesi_pkg::*;
  import mesi_tb_pkg::*;

  localparam int SETS = 8, MEM_LINES = 64;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  initial begin
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
  end

  mesi_core_if  core_if [N_CORES] (clk, rst_n);
  mesi_probe_if probe (clk, rst_n);

  logic [N_CORES-1:0] core_req, core_we, core_resp;
  logic [31:0]        core_addr [N_CORES], core_wdata [N_CORES], core_rdata [N_CORES];

  for (genvar i = 0; i < N_CORES; i++) begin : g_if
    assign core_req[i]       = core_if[i].req === 1'b1;
    assign core_we[i]        = core_if[i].we;
    assign core_addr[i]      = core_if[i].addr;
    assign core_wdata[i]     = core_if[i].wdata;
    assign core_if[i].resp   = core_resp[i];
    assign core_if[i].rdata  = core_rdata[i];
  end

  mesi_top #(.SETS(SETS), .MEM_LINES(MEM_LINES), .MEM_LAT(3)) dut (
    .clk, .rst_n, .core_req, .core_we, .core_addr, .core_wdata, .core_resp, .core_rdata
  );

  // ---------------------------------------------------------------- white-box probes
  mesi_e             st   [N_CORES][SETS];
  logic [24:0]       tag  [N_CORES][SETS];
  logic [LINE_W-1:0] data [N_CORES][SETS];
  for (genvar i = 0; i < N_CORES; i++) begin : g_probe
    for (genvar s = 0; s < SETS; s++) begin : g_set
      assign st[i][s]   = dut.g_core[i].u_l1.st[s];
      assign tag[i][s]  = dut.g_core[i].u_l1.tag[s];
      assign data[i][s] = dut.g_core[i].u_l1.data[s];
      assign probe.st[i][s]   = st[i][s];
      assign probe.tag[i][s]  = tag[i][s];
      assign probe.data[i][s] = data[i][s];
    end
    assign probe.fsm[i]       = 4'(dut.g_core[i].u_l1.fsm);
    assign probe.collision[i] = dut.g_core[i].u_l1.collision && dut.g_core[i].u_l1.core_req &&
                                dut.g_core[i].u_l1.fsm == 0;
  end
  assign probe.snoop_valid = dut.snoop_valid;
  assign probe.snoop_hit   = dut.snoop_hit;
  assign probe.snoop_dirty = dut.snoop_dirty;
  assign probe.snoop_cmd   = dut.snoop_cmd;
  assign probe.snoop_line  = dut.snoop_line;
  assign probe.gnt         = dut.bus_gnt;
  assign probe.bus_req     = dut.bus_req;
  assign probe.done        = dut.bus_done;
  assign probe.gnt_cmd     = dut.snoop_cmd;
  logic [LINE_W-1:0] mem [MEM_LINES];
  for (genvar m = 0; m < MEM_LINES; m++) begin : g_mem
    assign mem[m]       = dut.u_bus.mem[m];
    assign probe.mem[m] = dut.u_bus.mem[m];
  end

  mesi_sva #(.SETS(SETS), .MEM_LINES(MEM_LINES)) u_sva (
    .clk, .rst_n, .st, .tag, .data, .mem,
    .gnt(dut.bus_gnt), .bus_req(dut.bus_req), .core_req, .core_resp
  );

  initial begin
    uvm_config_db#(virtual mesi_core_if)::set(null, "*", "core_vif0", core_if[0]);
    uvm_config_db#(virtual mesi_core_if)::set(null, "*", "core_vif1", core_if[1]);
    uvm_config_db#(virtual mesi_core_if)::set(null, "*", "core_vif2", core_if[2]);
    uvm_config_db#(virtual mesi_core_if)::set(null, "*", "core_vif3", core_if[3]);
    uvm_config_db#(virtual mesi_probe_if)::set(null, "*", "probe_vif", probe);
    run_test();
  end
endmodule : tb_top
