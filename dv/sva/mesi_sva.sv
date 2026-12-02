// -----------------------------------------------------------------------------
// mesi_sva.sv - coherence invariants and bus protocol checks
//
// The scoreboard proves the *values* every core observed were coherent;
// these assertions prove the *state* of the system is legal on every cycle,
// which localises a bug to the cycle it happens instead of the (possibly
// much later) load that reads the wrong value.
// -----------------------------------------------------------------------------
`include "uvm_macros.svh"

module mesi_sva
  import uvm_pkg::*;
  import mesi_pkg::*;
#(
  parameter int unsigned SETS            = 8,
  parameter int unsigned MEM_LINES       = 64,
  parameter int unsigned MAX_REQ_LATENCY = 400
) (
  input logic                clk,
  input logic                rst_n,
  input mesi_e               st   [N_CORES][SETS],
  input logic [24:0]         tag  [N_CORES][SETS],
  input logic [LINE_W-1:0]   data [N_CORES][SETS],
  input logic [LINE_W-1:0]   mem  [MEM_LINES],
  input logic [N_CORES-1:0]  gnt,
  input logic [N_CORES-1:0]  bus_req,
  input logic [N_CORES-1:0]  core_req,
  input logic [N_CORES-1:0]  core_resp
);
  localparam int unsigned SET_W = $clog2(SETS);

  // ------------------------------------------------------------ SWMR
  // Single-Writer / Multiple-Reader: for every line, either one cache holds
  // it in M or E (and nobody else has it), or any number hold it in S.
  // Data-value invariant: every clean copy (S or E) equals memory.
  // NOTE: `line` is declared at the block level and *assigned* in the loop.
  // A declaration with an initializer inside a static always block is only
  // initialized once at time zero (static lifetime) - an easy way to write a
  // checker that silently checks the wrong thing.
  int unsigned line;
  always_ff @(posedge clk) begin
    if (rst_n) begin
      for (int s = 0; s < SETS; s++) begin
        for (int i = 0; i < N_CORES; i++) begin
          if (st[i][s] inside {ST_S, ST_E}) begin
            line = {tag[i][s], s[SET_W-1:0]};
            a_clean_equals_memory: assert (data[i][s] == mem[line % MEM_LINES])
              else `uvm_error("SVA_DATA", $sformatf("cache %0d line %07h is %s but differs from memory: cache %032h mem %032h",
                                                    i, line, st[i][s].name(), data[i][s], mem[line % MEM_LINES]))
          end
          for (int j = i + 1; j < N_CORES; j++) begin
            if (st[i][s] != ST_I && st[j][s] != ST_I && tag[i][s] == tag[j][s]) begin
              a_swmr: assert (st[i][s] == ST_S && st[j][s] == ST_S)
                else `uvm_error("SVA_SWMR", $sformatf("line %07h: cache %0d=%s and cache %0d=%s",
                                                      {tag[i][s], s[SET_W-1:0]}, i, st[i][s].name(),
                                                      j, st[j][s].name()))
            end
          end
        end
      end
    end
  end

  // ------------------------------------------------------------ bus protocol
  a_one_grant: assert property (@(posedge clk) disable iff (!rst_n) $onehot0(gnt))
    else `uvm_error("SVA_BUS", $sformatf("multiple grants %b", gnt))

  a_grant_to_requester: assert property (@(posedge clk) disable iff (!rst_n) (gnt & ~bus_req) == '0)
    else `uvm_error("SVA_BUS", "grant to a cache that is not requesting")

  for (genvar i = 0; i < N_CORES; i++) begin : g_core
    // A bus request is held until granted
    a_req_held: assert property (@(posedge clk) disable iff (!rst_n)
      bus_req[i] && !gnt[i] |=> bus_req[i])
      else `uvm_error("SVA_BUS", $sformatf("cache %0d dropped its bus request before grant", i))

    // Bounded liveness / fairness: every core request completes. With a
    // round-robin arbiter no cache can be starved by the others.
    int unsigned waiting;
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) waiting <= 0;
      else        waiting <= (core_req[i] && !core_resp[i]) ? waiting + 1 : 0;
    end
    a_req_completes: assert property (@(posedge clk) disable iff (!rst_n) waiting < MAX_REQ_LATENCY)
      else `uvm_error("SVA_LIVE", $sformatf("core %0d request pending for %0d cycles (starvation/deadlock)",
                                            i, MAX_REQ_LATENCY))
  end
endmodule : mesi_sva
