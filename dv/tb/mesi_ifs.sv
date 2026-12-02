// -----------------------------------------------------------------------------
// mesi_ifs.sv - per-core request interface and white-box probe interface
// -----------------------------------------------------------------------------
interface mesi_core_if (input logic clk, input logic rst_n);
  logic        req;
  logic        we;
  logic [31:0] addr;
  logic [31:0] wdata;
  logic        resp;
  logic [31:0] rdata;

  clocking drv @(posedge clk);
    default input #1step output #0.1;
    input  resp, rdata, rst_n;
    output req, we, addr, wdata;
  endclocking

  clocking mon @(posedge clk);
    default input #1step;
    input rst_n, req, we, addr, wdata, resp, rdata;
  endclocking
endinterface : mesi_core_if


// Cache state arrays and bus activity, for coverage and protocol checks
interface mesi_probe_if (input logic clk, input logic rst_n);
  import mesi_pkg::*;
  localparam int SETS = 8;

  mesi_e             st   [N_CORES][SETS];
  logic [24:0]       tag  [N_CORES][SETS];
  logic [3:0]        fsm  [N_CORES];
  logic [N_CORES-1:0] snoop_valid, snoop_hit, snoop_dirty, gnt, bus_req, done;
  bus_cmd_e          snoop_cmd;
  logic [LADDR_W-1:0] snoop_line;
  bus_cmd_e          gnt_cmd;        // command actually issued by the winner
  logic [N_CORES-1:0] collision;     // local access retried because of a snoop
  logic [LINE_W-1:0] data [N_CORES][SETS];
  logic [LINE_W-1:0] mem  [64];

  // Architectural value of a word: the M copy if one exists, else memory
  function automatic bit [31:0] final_word(int unsigned addr);
    int unsigned line = addr >> 4, set = line % SETS, w = (addr >> 2) % 4;
    for (int i = 0; i < N_CORES; i++)
      if (st[i][set] == ST_M && tag[i][set] == 25'(line / SETS)) return data[i][set][32*w +: 32];
    return mem[line % 64][32*w +: 32];
  endfunction

  clocking mon @(posedge clk);
    default input #1step;
    input st, tag, fsm, snoop_valid, snoop_hit, snoop_dirty, gnt, bus_req, done,
          snoop_cmd, snoop_line, gnt_cmd, collision, rst_n;
  endclocking
endinterface : mesi_probe_if
