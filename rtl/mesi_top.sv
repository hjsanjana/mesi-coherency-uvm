// -----------------------------------------------------------------------------
// mesi_top.sv - four cores' private L1 caches + snooping bus + shared memory
// -----------------------------------------------------------------------------
module mesi_top
  import mesi_pkg::*;
#(
  parameter int unsigned SETS      = 8,
  parameter int unsigned MEM_LINES = 64,
  parameter int unsigned MEM_LAT   = 3
) (
  input  logic                clk,
  input  logic                rst_n,
  input  logic [N_CORES-1:0]  core_req,
  input  logic [N_CORES-1:0]  core_we,
  input  logic [31:0]         core_addr  [N_CORES],
  input  logic [31:0]         core_wdata [N_CORES],
  output logic [N_CORES-1:0]  core_resp,
  output logic [31:0]         core_rdata [N_CORES]
);
  logic     [N_CORES-1:0] bus_req, bus_gnt, bus_done;
  bus_cmd_e               bus_req_cmd  [N_CORES];
  logic     [LADDR_W-1:0] bus_req_line [N_CORES];
  logic     [LINE_W-1:0]  bus_req_data [N_CORES];
  logic     [LINE_W-1:0]  fill_data;
  logic                   fill_shared;
  logic     [N_CORES-1:0] snoop_valid, snoop_hit, snoop_dirty;
  bus_cmd_e               snoop_cmd;
  logic     [LADDR_W-1:0] snoop_line;
  logic     [LINE_W-1:0]  snoop_data [N_CORES];

  for (genvar i = 0; i < N_CORES; i++) begin : g_core
    mesi_cache #(.SETS(SETS)) u_l1 (
      .clk, .rst_n,
      .core_req        (core_req[i]),
      .core_we         (core_we[i]),
      .core_addr       (core_addr[i]),
      .core_wdata      (core_wdata[i]),
      .core_resp       (core_resp[i]),
      .core_rdata      (core_rdata[i]),
      .bus_req         (bus_req[i]),
      .bus_req_cmd     (bus_req_cmd[i]),
      .bus_req_line    (bus_req_line[i]),
      .bus_req_data    (bus_req_data[i]),
      .bus_gnt         (bus_gnt[i]),
      .bus_done        (bus_done[i]),
      .bus_fill_data   (fill_data),
      .bus_fill_shared (fill_shared),
      .snoop_valid     (snoop_valid[i]),
      .snoop_cmd       (snoop_cmd),
      .snoop_line      (snoop_line),
      .snoop_hit       (snoop_hit[i]),
      .snoop_dirty     (snoop_dirty[i]),
      .snoop_data      (snoop_data[i])
    );
  end

  mesi_bus #(.MEM_LINES(MEM_LINES), .MEM_LAT(MEM_LAT)) u_bus (
    .clk, .rst_n,
    .req         (bus_req),
    .req_cmd     (bus_req_cmd),
    .req_line    (bus_req_line),
    .req_data    (bus_req_data),
    .gnt         (bus_gnt),
    .done        (bus_done),
    .fill_data   (fill_data),
    .fill_shared (fill_shared),
    .snoop_valid (snoop_valid),
    .snoop_cmd   (snoop_cmd),
    .snoop_line  (snoop_line),
    .snoop_hit   (snoop_hit),
    .snoop_dirty (snoop_dirty),
    .snoop_data  (snoop_data)
  );
endmodule : mesi_top
