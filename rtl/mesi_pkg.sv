// -----------------------------------------------------------------------------
// mesi_pkg.sv - parameters and types of the MESI cache-coherent subsystem
// -----------------------------------------------------------------------------
package mesi_pkg;

  localparam int unsigned N_CORES   = 4;
  localparam int unsigned LINE_WORDS = 4;                 // 16-byte lines
  localparam int unsigned LINE_W    = 32 * LINE_WORDS;
  localparam int unsigned LADDR_W   = 28;                 // line address = addr[31:4]

  typedef enum logic [1:0] {
    ST_I = 2'd0,   // invalid
    ST_S = 2'd1,   // shared, clean
    ST_E = 2'd2,   // exclusive, clean
    ST_M = 2'd3    // modified, dirty
  } mesi_e;

  typedef enum logic [2:0] {
    BUS_NONE = 3'd0,
    BUS_RD   = 3'd1,   // read miss: get a copy, others keep/downgrade to S
    BUS_RDX  = 3'd2,   // write miss: get an exclusive copy, others invalidate
    BUS_UPGR = 3'd3,   // write hit on S: others invalidate, no data transfer
    BUS_WB   = 3'd4    // eviction of a modified line
  } bus_cmd_e;

endpackage : mesi_pkg
