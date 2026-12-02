// -----------------------------------------------------------------------------
// mesi_bus.sv - atomic snooping bus: round-robin arbiter, snoop broadcast,
//               cache-to-cache transfer and the shared memory
//
// One transaction at a time:
//   cycle 0 (grant)  the winner's command is broadcast to every other cache,
//                    which answers hit/dirty and updates its state at the edge
//   RD/RDX + dirty   the owner of the M copy supplies the line (cache-to-cache)
//                    and it is written back to memory in the same cycle
//   RD/RDX + clean   memory supplies the line after MEM_LAT cycles
//   UPGR             invalidation only, completes next cycle
//   WB               line written to memory, completes next cycle
// -----------------------------------------------------------------------------
module mesi_bus
  import mesi_pkg::*;
#(
  parameter int unsigned MEM_LINES = 64,
  parameter int unsigned MEM_LAT   = 3
) (
  input  logic                 clk,
  input  logic                 rst_n,
  // from / to caches
  input  logic     [N_CORES-1:0]              req,
  input  bus_cmd_e                            req_cmd  [N_CORES],
  input  logic     [LADDR_W-1:0]              req_line [N_CORES],
  input  logic     [LINE_W-1:0]               req_data [N_CORES],
  output logic     [N_CORES-1:0]              gnt,
  output logic     [N_CORES-1:0]              done,
  output logic     [LINE_W-1:0]               fill_data,
  output logic                                fill_shared,
  // snoop broadcast
  output logic     [N_CORES-1:0]              snoop_valid,
  output bus_cmd_e                            snoop_cmd,
  output logic     [LADDR_W-1:0]              snoop_line,
  input  logic     [N_CORES-1:0]              snoop_hit,
  input  logic     [N_CORES-1:0]              snoop_dirty,
  input  logic     [LINE_W-1:0]               snoop_data [N_CORES]
);
  localparam int unsigned IDX_W = $clog2(N_CORES);
  localparam int unsigned MEM_W = $clog2(MEM_LINES);

  logic [LINE_W-1:0] mem [MEM_LINES];

  typedef enum logic [1:0] { B_IDLE, B_MEM, B_DONE } bstate_e;
  bstate_e            bst;
  logic [IDX_W-1:0]   owner, last;
  logic [MEM_W-1:0]   cur_line;      // memory index of the transaction
  logic [7:0]         cnt;

  // ---------------------------------------------------------------- round-robin arbiter
  logic             any;
  logic [IDX_W-1:0] winner;
  always_comb begin
    any    = 1'b0;
    winner = last;
    for (int k = 1; k <= N_CORES; k++) begin
      if (!any && req[IDX_W'((32'(last) + k) % N_CORES)]) begin
        any    = 1'b1;
        winner = IDX_W'((32'(last) + k) % N_CORES);
      end
    end
  end

  // ---------------------------------------------------------------- broadcast (grant cycle)
  logic             grant_now;
  logic             dirty_any;
  logic [LINE_W-1:0] dirty_line;
  assign grant_now  = (bst == B_IDLE) && any;
  assign snoop_cmd  = req_cmd[winner];
  assign snoop_line = req_line[winner];

  always_comb begin
    gnt         = '0;
    snoop_valid = '0;
    if (grant_now) begin
      gnt[winner] = 1'b1;
      for (int i = 0; i < N_CORES; i++) snoop_valid[i] = (IDX_W'(i) != winner);
    end
    dirty_any  = |(snoop_dirty & snoop_valid);
    dirty_line = '0;
    for (int i = 0; i < N_CORES; i++)
      if (snoop_dirty[i] && snoop_valid[i]) dirty_line = snoop_data[i];
  end

  // The owner completes (fills) in the B_DONE cycle; the next grant can only
  // happen in the following cycle, so every later snoop sees the filled line.
  always_comb begin
    done = '0;
    if (bst == B_DONE) done[owner] = 1'b1;
  end

  // ---------------------------------------------------------------- transaction FSM
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bst         <= B_IDLE;
      owner       <= '0;
      last        <= IDX_W'(N_CORES - 1);
      cur_line    <= '0;
      cnt         <= '0;
      fill_data   <= '0;
      fill_shared <= 1'b0;
    end else begin
      unique case (bst)
        B_IDLE: if (grant_now) begin
          owner       <= winner;
          last        <= winner;
          cur_line    <= req_line[winner][MEM_W-1:0];
          fill_shared <= |(snoop_hit & snoop_valid);
          unique case (req_cmd[winner])
            BUS_WB: begin
              mem[req_line[winner][MEM_W-1:0]] <= req_data[winner];
              bst <= B_DONE;
            end
            BUS_UPGR: bst <= B_DONE;
            default: begin                                   // BUS_RD / BUS_RDX
              if (dirty_any) begin
                fill_data <= dirty_line;                     // cache-to-cache
                mem[req_line[winner][MEM_W-1:0]] <= dirty_line;   // flush
                bst <= B_DONE;
              end else begin
                cnt <= 8'(MEM_LAT - 1);
                bst <= B_MEM;
              end
            end
          endcase
        end
        B_MEM: begin
          if (cnt == 0) begin
            fill_data <= mem[cur_line];
            bst       <= B_DONE;
          end else begin
            cnt <= cnt - 8'd1;
          end
        end
        B_DONE: bst <= B_IDLE;
        default: bst <= B_IDLE;
      endcase
    end
  end

  // Memory is a model: zero at time 0, backdoor access for the testbench
  initial for (int i = 0; i < MEM_LINES; i++) mem[i] = '0;

`ifndef SYNTHESIS
  function automatic logic [LINE_W-1:0] bd_read(int unsigned line);
    return mem[line % MEM_LINES];
  endfunction
`endif
endmodule : mesi_bus
