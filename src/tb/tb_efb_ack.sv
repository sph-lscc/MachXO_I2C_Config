// =============================================================================
// tb_efb_ack.sv  (simulation only, design plan open items O4 and O9)
//
// Checks the WISHBONE path from I2C2WB_bridge (FPGA-RD-02190) to the EFB
// through wb_one_access (src/rtl/wb_one_access.sv). The testbench drives the
// adapter with the bridge's timing: CYC/STB high for exactly two clocks, read
// data sampled on the second rising edge, acknowledge ignored.
//
// Part 1, real EFB (src/ip/efb_cfg, Lattice lfmxo4 EFB simulation model) behind
// the adapter. READ_DEVICE_ID, first with standard WISHBONE (wait for the
// acknowledge), then with the bridge's timing: open frame (0x70 <= 0x80),
// 0x71 <= E0 00 00 00, four reads of 0x73, close frame (0x70 <= 0x00). The
// edge on which the EFB acknowledges is reported for information.
// Pass: both timings read the same valid ID, every strobe gives exactly one EFB
// access, and the adapter's error flag stays low.
//
// Part 2, behavioural slave that acknowledges after 1, 2 or 3 clocks, each
// behind its own adapter: three writes (11 22 33) and three reads (the slave
// returns A0, A1, A2 ... and steps on each completed read).
// Pass: for 1 and 2 clocks, exactly one access per strobe, writes and read data
// correct, error flag low; for 3 clocks, error flag set.
//
// Part 3, negative control: the 1-clock slave without the adapter. The check of
// part 2 must detect the double accesses (the failure of design plan O9).
// =============================================================================
`timescale 1ns / 1ps

module tb_efb_ack;

    localparam real TCLK = 37.594;   // 26.6 MHz, as OSCH in the design
    localparam int  N    = 5;        // 0: EFB; 1..3: slave with ack delay 1..3; 4: delay 1, no adapter

    logic clk = 1'b0;
    logic rst = 1'b1;

    always #(TCLK / 2) clk = ~clk;

    GSR GSR_INST (.GSR(1'b1));
    // The lfmxo4 EFB model references PUR_INST.PURNET; the library has no PUR
    // model, so a stub provides the (released) power-up reset net.
    tb_pur_stub PUR_INST (.PUR(1'b1));

    // Bridge-side signals (driven by the tasks) and slave-side signals, per path.
    logic       m_cyc [N] = '{default: 1'b0};
    logic       m_stb [N] = '{default: 1'b0};
    logic       m_we  [N] = '{default: 1'b0};
    logic [7:0] m_adr [N] = '{default: 8'h00};
    logic [7:0] m_dw  [N] = '{default: 8'h00};
    wire  [7:0] m_dr  [N];
    wire        m_ack [N];
    wire        err   [N];
    wire        s_cyc [N], s_stb [N], s_we [N], s_ack [N], s_done [N];
    wire  [7:0] s_adr [N], s_dw [N], s_dr [N];

    int n_sacc [N] = '{default: 0};      // completed slave accesses per path

    // ---------------------------------------------------------------- paths 0..3: adapter
    for (genvar k = 0; k < 4; k++) begin : g_adapt
        wb_one_access u_one (
            .clk (clk), .rst (rst),
            .m_cyc (m_cyc[k]), .m_stb (m_stb[k]), .m_we (m_we[k]),
            .m_adr (m_adr[k]), .m_dat_w (m_dw[k]), .m_dat_r (m_dr[k]), .m_ack (m_ack[k]),
            .s_cyc (s_cyc[k]), .s_stb (s_stb[k]), .s_we (s_we[k]),
            .s_adr (s_adr[k]), .s_dat_w (s_dw[k]), .s_dat_r (s_dr[k]), .s_ack (s_ack[k]),
            .s_done (s_done[k]), .err (err[k])
        );
    end

    // path 0: real EFB
    efb_cfg dut (
        .wb_clk_i (clk), .wb_rst_i (rst),
        .wb_cyc_i (s_cyc[0]), .wb_stb_i (s_stb[0]), .wb_we_i (s_we[0]),
        .wb_adr_i (s_adr[0]), .wb_dat_i (s_dw[0]),
        .wb_dat_o (s_dr[0]), .wb_ack_o (s_ack[0])
    );

    // paths 1..3: behavioural slave, acknowledge after k clocks
    tb_wb_delay_slave #(.D(1)) u_slv1 (.clk(clk), .rst(rst), .cyc(s_cyc[1]), .stb(s_stb[1]), .we(s_we[1]),
                                       .dat_i(s_dw[1]), .dat_o(s_dr[1]), .ack(s_ack[1]));
    tb_wb_delay_slave #(.D(2)) u_slv2 (.clk(clk), .rst(rst), .cyc(s_cyc[2]), .stb(s_stb[2]), .we(s_we[2]),
                                       .dat_i(s_dw[2]), .dat_o(s_dr[2]), .ack(s_ack[2]));
    tb_wb_delay_slave #(.D(3)) u_slv3 (.clk(clk), .rst(rst), .cyc(s_cyc[3]), .stb(s_stb[3]), .we(s_we[3]),
                                       .dat_i(s_dw[3]), .dat_o(s_dr[3]), .ack(s_ack[3]));

    // path 4: 1-clock slave connected straight to the bridge timing (no adapter)
    tb_wb_delay_slave #(.D(1)) u_slv4 (.clk(clk), .rst(rst), .cyc(m_cyc[4]), .stb(m_stb[4]), .we(m_we[4]),
                                       .dat_i(m_dw[4]), .dat_o(m_dr[4]), .ack(m_ack[4]));
    assign s_done[4] = m_cyc[4] & m_stb[4] & m_ack[4];
    assign err[4]    = 1'b0;

    for (genvar k = 0; k < N; k++) begin : g_cnt
        always @(posedge clk) if (!rst && s_done[k]) n_sacc[k]++;
    end

    // ---------------------------------------------------------------- bus tasks
    int efb_ack_edge [3] = '{0, 0, 0};   // EFB accesses completed on edge 1, edge 2, not by edge 2

    // Bridge timing: STB high for two edges, read data sampled on the second.
    task automatic acc_bridge(input int k, input logic w, input logic [7:0] a, input logic [7:0] d,
                              output logic [7:0] q);
        bit e1, e2;
        @(posedge clk); #1;
        m_cyc[k] = 1; m_stb[k] = 1; m_we[k] = w; m_adr[k] = a; m_dw[k] = d;
        @(posedge clk); e1 = s_done[k];
        @(posedge clk); e2 = s_done[k];
        q = m_dr[k];
        #1; m_cyc[k] = 0; m_stb[k] = 0; m_we[k] = 0;
        if (k == 0) begin
            if (e1) efb_ack_edge[0]++; else if (e2) efb_ack_edge[1]++; else efb_ack_edge[2]++;
        end
        $display("%t  path %0d bridge %s adr %02h dat %02h  ack on edge %0d", $time, k,
                 w ? "W" : "R", a, w ? d : q, e1 ? 1 : (e2 ? 2 : 0));
        repeat (4) @(posedge clk);       // gap between accesses (at least one clock in the bridge)
    endtask

    // Reference: hold STB until the acknowledge (standard WISHBONE), path 0 only.
    task automatic acc_wait(input logic w, input logic [7:0] a, input logic [7:0] d,
                            output logic [7:0] q);
        int n = 0;
        @(posedge clk); #1;
        m_cyc[0] = 1; m_stb[0] = 1; m_we[0] = w; m_adr[0] = a; m_dw[0] = d;
        do begin @(posedge clk); n++; end while (!m_ack[0] && n < 64);
        q = m_dr[0];
        #1; m_cyc[0] = 0; m_stb[0] = 0; m_we[0] = 0;
        $display("%t  path 0 wait   %s adr %02h dat %02h  ack after %0d clocks", $time,
                 w ? "W" : "R", a, w ? d : q, n);
        repeat (4) @(posedge clk);
    endtask

    task automatic idcode(input bit bridge_timing, output logic [31:0] id);
        logic [7:0] q;
        if (bridge_timing) begin
            acc_bridge(0, 1, 8'h70, 8'h80, q);
            acc_bridge(0, 1, 8'h71, 8'hE0, q);
            repeat (3) acc_bridge(0, 1, 8'h71, 8'h00, q);
            for (int i = 3; i >= 0; i--) begin acc_bridge(0, 0, 8'h73, 8'h00, q); id[8*i +: 8] = q; end
            acc_bridge(0, 1, 8'h70, 8'h00, q);
        end else begin
            acc_wait(1, 8'h70, 8'h80, q);
            acc_wait(1, 8'h71, 8'hE0, q);
            repeat (3) acc_wait(1, 8'h71, 8'h00, q);
            for (int i = 3; i >= 0; i--) begin acc_wait(0, 8'h73, 8'h00, q); id[8*i +: 8] = q; end
            acc_wait(1, 8'h70, 8'h00, q);
        end
    endtask

    // Part 2/3 sequence on path k; returns 1 when accesses, writes and reads are all correct.
    task automatic slave_seq(input int k, output bit ok);
        logic [7:0] q;
        byte        rd [3];
        int         n0 = n_sacc[k];
        byte        wr_exp [$] = '{8'h11, 8'h22, 8'h33};
        byte        wr_log [$];
        acc_bridge(k, 1, 8'h71, 8'h11, q);
        acc_bridge(k, 1, 8'h71, 8'h22, q);
        acc_bridge(k, 1, 8'h71, 8'h33, q);
        for (int i = 0; i < 3; i++) begin acc_bridge(k, 0, 8'h73, 8'h00, q); rd[i] = q; end
        case (k)
            1: wr_log = u_slv1.wr_log;
            2: wr_log = u_slv2.wr_log;
            3: wr_log = u_slv3.wr_log;
            4: wr_log = u_slv4.wr_log;
        endcase
        ok = (n_sacc[k] - n0 == 6) && (wr_log == wr_exp) &&
             (rd[0] == 8'hA0) && (rd[1] == 8'hA1) && (rd[2] == 8'hA2);
        $display("path %0d: %0d slave accesses for 6 strobes, writes %p, reads %02h %02h %02h, error flag %0b -> %s",
                 k, n_sacc[k] - n0, wr_log, rd[0], rd[1], rd[2], err[k], ok ? "correct" : "NOT correct");
    endtask

    // ---------------------------------------------------------------- test
    initial begin
        logic [31:0] id_b, id_w;
        bit          ok1, ok2, ok3, ok4;
        int          fails;
        fails = 0;

        repeat (20) @(posedge clk);
        rst = 0;
        repeat (200) @(posedge clk);

        $display("---- part 1: EFB through wb_one_access ----");
        idcode(0, id_w);
        $display("IDCODE (wait for ack)  = %08h", id_w);
        idcode(1, id_b);
        $display("IDCODE (bridge timing) = %08h", id_b);
        $display("EFB accesses: %0d for 20 strobes; acknowledged on edge 1: %0d, edge 2: %0d, not by edge 2: %0d; error flag %0b",
                 n_sacc[0], efb_ack_edge[0], efb_ack_edge[1], efb_ack_edge[2], err[0]);
        // Known issue (user, 2026-12-10): the MachXO4 EFB simulation model may not return the
        // correct device ID; it was ported incorrectly from the MachXO3 EFB model. Radiant
        // 2026.1.1 returns 0x012B2043 instead of the silicon IDCODE 0x712BE043, so the test only
        // requires the same valid ID under both timings; the silicon value is checked on
        // hardware (test T0). Design check for future software releases: re-run this test with
        // each new Radiant release; once the model returns 0x712BE043, require that value here
        // (design plan open item O7).
        if (!(id_b == id_w && id_w != '0 && id_w != '1)) begin fails++; $display("FAIL: IDCODE"); end
        if (n_sacc[0] != 20)                             begin fails++; $display("FAIL: EFB access count"); end
        if (err[0])                                      begin fails++; $display("FAIL: EFB error flag set"); end

        $display("---- part 2: slave with acknowledge after 1, 2, 3 clocks ----");
        slave_seq(1, ok1);
        slave_seq(2, ok2);
        slave_seq(3, ok3);
        if (!ok1 || err[1]) begin fails++; $display("FAIL: 1-clock slave"); end
        if (!ok2 || err[2]) begin fails++; $display("FAIL: 2-clock slave"); end
        if (!err[3])        begin fails++; $display("FAIL: 3-clock slave, error flag not set"); end

        $display("---- part 3: negative control, 1-clock slave without adapter ----");
        slave_seq(4, ok4);
        if (ok4) begin fails++; $display("FAIL: double access not detected"); end
        else     $display("double access detected, as expected");

        if (fails == 0) $display("TEST PASSED");
        else            $display("TEST FAILED (%0d)", fails);
        $finish;
    end

    initial begin #3ms; $display("TEST FAILED (timeout)"); $finish; end

endmodule

// Behavioural WISHBONE slave: acknowledges after D clocks of CYC & STB
// (D = 1: in the first clock, combinationally). While STB stays high after an
// acknowledge it starts the next access, as a real slave does. Read data starts
// at A0 and steps on each completed read; completed writes are logged.
module tb_wb_delay_slave #(parameter int D = 2) (
    input  wire        clk,
    input  wire        rst,
    input  wire        cyc,
    input  wire        stb,
    input  wire        we,
    input  wire  [7:0] dat_i,
    output logic [7:0] dat_o,
    output logic       ack
);
    int         cnt = 0;
    logic [7:0] rd_seq = 8'hA0;
    byte        wr_log [$];

    assign ack   = cyc && stb && (cnt == D - 1);
    assign dat_o = rd_seq;

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0;
        end else begin
            if (!(cyc && stb) || ack) cnt <= 0;
            else                      cnt <= cnt + 1;
            if (cyc && stb && ack) begin
                if (we) wr_log.push_back(dat_i);
                else    rd_seq <= rd_seq + 8'd1;
            end
        end
    end
endmodule

// Power-up reset stub for the EFB model (lfmxo4 has no PUR simulation model).
module tb_pur_stub (input wire PUR);
    wire PURNET = PUR;
endmodule
