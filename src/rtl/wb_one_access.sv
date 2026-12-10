// =============================================================================
// wb_one_access.sv
//
// WISHBONE adapter between I2C2WB_bridge (FPGA-RD-02190) and the EFB
// configuration interface (design plan open item O9).
//
// The bridge ignores wb_ack: it holds CYC/STB for exactly two clocks and
// samples the read data on the second rising edge. A slave that acknowledges
// on the first edge completes the access there and, because STB is still high,
// starts a second one on the second edge (bytes written or read twice). This
// adapter makes every bridge strobe exactly one slave access:
//
//   - The strobe is passed on until the slave acknowledges, then held low for
//     the rest of the bridge strobe (s_stb = m_stb & ~done).
//   - Read data is taken from the slave in the acknowledge cycle and held until
//     the next access, so the bridge samples valid data whether the slave
//     acknowledged on the first or the second edge.
//   - err is set (sticky, cleared only by reset) when a bridge strobe ends
//     without an acknowledge, i.e. the slave needed more than two clocks. The
//     bridge cannot wait, so such an access is lost; err makes it visible.
//
// m_* : port to the bridge (bridge = master). s_* : port to the EFB (slave).
// s_done marks the clock edge on which a slave access completes (one per bridge
// strobe at most); the REFRESH lockout counts writes on it.
// =============================================================================
`timescale 1ns / 1ps

module wb_one_access (
    input  wire        clk,
    input  wire        rst,
    // bridge side
    input  wire        m_cyc,
    input  wire        m_stb,
    input  wire        m_we,
    input  wire  [7:0] m_adr,
    input  wire  [7:0] m_dat_w,
    output logic [7:0] m_dat_r,
    output logic       m_ack,
    // EFB side
    output logic       s_cyc,
    output logic       s_stb,
    output logic       s_we,
    output logic [7:0] s_adr,
    output logic [7:0] s_dat_w,
    input  wire  [7:0] s_dat_r,
    input  wire        s_ack,
    // status
    output logic       s_done,      // slave access completes on this clock edge
    output logic       err          // sticky: a bridge strobe ended without acknowledge
);

    logic       done;               // the slave has acknowledged during this bridge strobe
    logic       m_stb_q;            // m_stb on the previous edge (end-of-strobe detection)
    logic [7:0] rd_q;               // read data held from the acknowledge cycle

    // Pass the access on until it is acknowledged once.
    assign s_cyc   = m_cyc & ~done;
    assign s_stb   = m_stb & ~done;
    assign s_we    = m_we;
    assign s_adr   = m_adr;
    assign s_dat_w = m_dat_w;

    assign s_done  = s_cyc & s_stb & s_ack;
    assign m_ack   = s_done;                            // not used by the bridge
    assign m_dat_r = s_done ? s_dat_r : rd_q;           // acknowledge on edge 2: direct; on edge 1: held

    always_ff @(posedge clk) begin
        if (rst) begin
            done    <= 1'b0;
            m_stb_q <= 1'b0;
            rd_q    <= 8'h00;
            err     <= 1'b0;
        end else begin
            m_stb_q <= m_stb;
            if (!m_stb)
                done <= 1'b0;
            else if (s_done)
                done <= 1'b1;
            if (s_done && !m_we)
                rd_q <= s_dat_r;
            if (m_stb_q && !m_stb && !done)                 // strobe ended, never acknowledged
                err <= 1'b1;
        end
    end

endmodule
