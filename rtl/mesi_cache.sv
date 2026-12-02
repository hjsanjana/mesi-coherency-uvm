// -----------------------------------------------------------------------------
// mesi_cache.sv - private L1 data cache with a MESI snooping controller
//
//   * direct mapped, SETS lines of 16 bytes, write-back / write-allocate
//   * blocking: one outstanding core request
//   * snoop port answers every bus transaction of the other caches in the
//     same cycle it is broadcast (atomic bus), independently of the core FSM
//
// Races handled (and targeted by the UVM tests):
//   1. Upgrade race     : a pending BusUpgr whose S copy is invalidated by
//                         another writer before our grant is re-issued as
//                         BusRdX (we no longer have the data)
//   2. Writeback race   : a pending eviction of an M line that is snooped
//                         (and flushed) before our grant is cancelled
//   3. Snoop collision  : a local write hit in the same cycle as a snoop to
//                         the same line is retried after the snoop
// -----------------------------------------------------------------------------
module mesi_cache
  import mesi_pkg::*;
#(
  parameter int unsigned SETS = 8
) (
  input  logic                clk,
  input  logic                rst_n,

  // ------------------------------------------------ core side (blocking)
  input  logic                core_req,
  input  logic                core_we,
  input  logic [31:0]         core_addr,
  input  logic [31:0]         core_wdata,
  output logic                core_resp,       // one cycle
  output logic [31:0]         core_rdata,

  // ------------------------------------------------ bus master side
  output logic                bus_req,
  output bus_cmd_e            bus_req_cmd,
  output logic [LADDR_W-1:0]  bus_req_line,
  output logic [LINE_W-1:0]   bus_req_data,    // write-back data
  input  logic                bus_gnt,         // our transaction is broadcast this cycle
  input  logic                bus_done,        // our transaction completes this cycle
  input  logic [LINE_W-1:0]   bus_fill_data,
  input  logic                bus_fill_shared,

  // ------------------------------------------------ snoop side
  input  logic                snoop_valid,     // another cache's transaction
  input  bus_cmd_e            snoop_cmd,
  input  logic [LADDR_W-1:0]  snoop_line,
  output logic                snoop_hit,
  output logic                snoop_dirty,
  output logic [LINE_W-1:0]   snoop_data
);
  localparam int unsigned SET_W = $clog2(SETS);
  localparam int unsigned TAG_W = LADDR_W - SET_W;

  // ---------------------------------------------------------------- arrays
  mesi_e             st   [SETS];
  logic [TAG_W-1:0]  tag  [SETS];
  logic [LINE_W-1:0] data [SETS];

  // ---------------------------------------------------------------- request decode
  typedef enum logic [2:0] { IDLE, WB_WAIT, MISS_WAIT, UPGR_WAIT, BUS_BUSY, RESP } fsm_e;
  fsm_e fsm;

  logic                req_we;
  logic [31:0]         req_addr, req_wdata;
  logic                unused_byte_offset;
  assign unused_byte_offset = ^{req_addr[1:0], core_addr[1:0]};   // word-aligned accesses
  bus_cmd_e            issued;

  logic [LADDR_W-1:0]  cur_line;
  logic [SET_W-1:0]    cur_idx;
  logic [TAG_W-1:0]    cur_tag;
  logic [1:0]          cur_word;
  logic                cur_hit;

  // In IDLE the request comes straight from the core; afterwards from the latch
  assign cur_line = (fsm == IDLE) ? core_addr[31:4] : req_addr[31:4];
  assign cur_word = (fsm == IDLE) ? core_addr[3:2]  : req_addr[3:2];
  assign cur_idx  = cur_line[SET_W-1:0];
  assign cur_tag  = cur_line[LADDR_W-1:SET_W];
  assign cur_hit  = (st[cur_idx] != ST_I) && (tag[cur_idx] == cur_tag);

  // ---------------------------------------------------------------- snoop port
  logic [SET_W-1:0] sn_idx;
  logic             sn_match;
  assign sn_idx      = snoop_line[SET_W-1:0];
  assign sn_match    = (st[sn_idx] != ST_I) && (tag[sn_idx] == snoop_line[LADDR_W-1:SET_W]);
  assign snoop_hit   = snoop_valid && sn_match;
  assign snoop_dirty = snoop_hit && (st[sn_idx] == ST_M);
  assign snoop_data  = data[sn_idx];

  // A local hit must not update the line in the same cycle a snoop does
  logic collision;
  assign collision = snoop_valid && sn_match && (sn_idx == cur_idx);

  // ---------------------------------------------------------------- bus request
  logic victim_dirty;
  assign victim_dirty = (st[req_addr[4 +: SET_W]] == ST_M);

  always_comb begin
    bus_req      = 1'b0;
    bus_req_cmd  = BUS_NONE;
    bus_req_line = req_addr[31:4];
    bus_req_data = data[req_addr[4 +: SET_W]];
    unique case (fsm)
      WB_WAIT: begin
        bus_req = 1'b1;
        if (victim_dirty) begin
          // evict the line currently occupying our set
          bus_req_cmd  = BUS_WB;
          bus_req_line = {tag[req_addr[4 +: SET_W]], req_addr[4 +: SET_W]};
        end else begin
          // writeback race: the victim was flushed by a snoop -> skip the WB
          bus_req_cmd  = req_we ? BUS_RDX : BUS_RD;
        end
      end
      MISS_WAIT: begin
        bus_req     = 1'b1;
        bus_req_cmd = req_we ? BUS_RDX : BUS_RD;
      end
      UPGR_WAIT: begin
        bus_req     = 1'b1;
        // upgrade race: our S copy was invalidated while waiting -> need data
        bus_req_cmd = cur_hit ? BUS_UPGR : BUS_RDX;
      end
      default: ;
    endcase
  end

  // ---------------------------------------------------------------- write helper
  function automatic logic [LINE_W-1:0] merge(logic [LINE_W-1:0] line, logic [1:0] w,
                                              logic [31:0] v);
    logic [LINE_W-1:0] r = line;
    r[32*w +: 32] = v;
    return r;
  endfunction

  // ---------------------------------------------------------------- sequential
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fsm        <= IDLE;
      core_resp  <= 1'b0;
      core_rdata <= '0;
      req_we     <= 1'b0;
      req_addr   <= '0;
      req_wdata  <= '0;
      issued     <= BUS_NONE;
      for (int i = 0; i < SETS; i++) begin
        st[i]   <= ST_I;
        tag[i]  <= '0;
        data[i] <= '0;
      end
    end else begin
      core_resp <= 1'b0;

      // -------------------------------------------- snoop state update
      if (snoop_valid && sn_match) begin
        unique case (snoop_cmd)
          BUS_RD:            st[sn_idx] <= ST_S;     // M flushes, E/S keep a copy
          BUS_RDX, BUS_UPGR: st[sn_idx] <= ST_I;
          default: ;
        endcase
      end

      // -------------------------------------------- controller
      unique case (fsm)
        IDLE: if (core_req && !collision) begin
          req_we    <= core_we;
          req_addr  <= core_addr;
          req_wdata <= core_wdata;
          if (cur_hit && !core_we) begin                         // read hit
            core_rdata <= data[cur_idx][32*cur_word +: 32];
            core_resp  <= 1'b1;
            fsm        <= RESP;
          end else if (cur_hit && st[cur_idx] inside {ST_E, ST_M}) begin  // write hit E/M
            data[cur_idx] <= merge(data[cur_idx], cur_word, core_wdata);
            st[cur_idx]   <= ST_M;
            core_resp     <= 1'b1;
            fsm           <= RESP;
          end else if (cur_hit) begin                            // write hit S
            fsm <= UPGR_WAIT;
          end else if (st[cur_idx] == ST_M) begin                // miss, dirty victim
            fsm <= WB_WAIT;
          end else begin                                         // miss, clean victim
            fsm <= MISS_WAIT;
          end
        end

        WB_WAIT, MISS_WAIT, UPGR_WAIT: if (bus_gnt) begin
          issued <= bus_req_cmd;
          fsm    <= BUS_BUSY;
        end

        BUS_BUSY: if (bus_done) begin
          unique case (issued)
            BUS_WB: begin
              st[req_addr[4 +: SET_W]] <= ST_I;                  // victim gone
              fsm <= MISS_WAIT;
            end
            BUS_UPGR: begin
              data[req_addr[4 +: SET_W]] <= merge(data[req_addr[4 +: SET_W]], req_addr[3:2], req_wdata);
              st[req_addr[4 +: SET_W]]   <= ST_M;
              core_resp <= 1'b1;
              fsm       <= RESP;
            end
            default: begin                                       // BUS_RD / BUS_RDX fill
              tag[req_addr[4 +: SET_W]] <= req_addr[31:4+SET_W];
              if (req_we) begin
                data[req_addr[4 +: SET_W]] <= merge(bus_fill_data, req_addr[3:2], req_wdata);
                st[req_addr[4 +: SET_W]]   <= ST_M;
              end else begin
                data[req_addr[4 +: SET_W]] <= bus_fill_data;
                st[req_addr[4 +: SET_W]]   <= bus_fill_shared ? ST_S : ST_E;
                core_rdata <= bus_fill_data[32*req_addr[3:2] +: 32];
              end
              core_resp <= 1'b1;
              fsm       <= RESP;
            end
          endcase
        end

        RESP: fsm <= IDLE;
        default: fsm <= IDLE;
      endcase
    end
  end
endmodule : mesi_cache
