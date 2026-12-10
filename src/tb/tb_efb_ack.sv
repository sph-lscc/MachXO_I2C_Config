// =============================================================================
// tb_efb_ack.sv  (simulation only, design plan open items O4 and O9)
//
// Drives the generated EFB (src/ip/efb_cfg, Lattice lfmxo4 EFB simulation model)
// with the WISHBONE timing of I2C2WB_bridge (FPGA-RD-02190): CYC/STB high for
// exactly two clocks, read data sampled on the second rising edge, wb_ack_o
// ignored. For every access it records the edge (1 or 2) on which wb_ack_o is
// seen. The bridge is only safe if every ack is seen on the second edge and only
// there:
//   - ack on edge 1: the access completes on edge 1 and, because STB is still
//     high on edge 2, the EFB starts a second access (bytes written or read
//     twice; design plan O9);
//   - no ack by edge 2: read data is sampled before it is valid;
//   - ack after STB is released: the EFB is still completing the access.
//
// Sequence: open frame (0x70 <= 0x80), READ_DEVICE_ID (0x71 <= E0 00 00 00),
// four reads of 0x73, close frame (0x70 <= 0x00). Passes when every ack comes
// on the second edge only and both timings read the same (valid) ID.
// =============================================================================
`timescale 1ns / 1ps

module tb_efb_ack;

    localparam real TCLK = 37.594;   // 26.6 MHz, as OSCH in the design

    logic       clk = 1'b0;
    logic       rst = 1'b1;
    logic       cyc = 1'b0, stb = 1'b0, we = 1'b0;
    logic [7:0] adr = '0, dat_w = '0;
    wire  [7:0] dat_r;
    wire        ack;

    always #(TCLK / 2) clk = ~clk;

    GSR GSR_INST (.GSR(1'b1));
    // The lfmxo4 EFB model references PUR_INST.PURNET; the library has no PUR
    // model, so a stub provides the (released) power-up reset net.
    tb_pur_stub PUR_INST (.PUR(1'b1));

    efb_cfg dut (
        .wb_clk_i (clk), .wb_rst_i (rst),
        .wb_cyc_i (cyc), .wb_stb_i (stb), .wb_we_i (we),
        .wb_adr_i (adr), .wb_dat_i (dat_w),
        .wb_dat_o (dat_r), .wb_ack_o (ack)
    );

    int n_acc = 0, n_late = 0, n_noack = 0, n_early = 0, n_after = 0;

    // Bridge timing: STB high for two edges, sample on the second.
    task automatic acc_bridge(input logic w, input logic [7:0] a, input logic [7:0] d,
                              output logic [7:0] q);
        int ack_at = 0;
        bit ack1, ack2, ack_after = 0;
        @(posedge clk); #1;
        cyc = 1; stb = 1; we = w; adr = a; dat_w = d;
        @(posedge clk); ack1 = ack;
        @(posedge clk); ack2 = ack;
        q = dat_r;
        #1; cyc = 0; stb = 0; we = 0;
        ack_at = ack1 ? 1 : (ack2 ? 2 : 0);
        n_acc++;
        if (ack1)  n_early++;             // O9: completes on edge 1, second access on edge 2
        if (!ack2) n_noack++;
        // an ack after STB is released means the access was still in progress
        repeat (4) begin @(posedge clk); if (ack) ack_after = 1; end
        if (ack_after) n_after++;
        $display("%t  bridge %s adr %02h dat %02h  ack on edge %0d%s%s%s", $time,
                 w ? "W" : "R", a, w ? d : q, ack_at,
                 (ack1 && ack2) ? " and 2" : "",
                 ack1 ? "  ERROR: early ack (double access)" : "",
                 ack_after ? "  ERROR: ack after STB released" : "");
    endtask

    // Reference: hold STB until ack (standard WISHBONE).
    task automatic acc_wait(input logic w, input logic [7:0] a, input logic [7:0] d,
                            output logic [7:0] q);
        int n = 0;
        @(posedge clk); #1;
        cyc = 1; stb = 1; we = w; adr = a; dat_w = d;
        do begin @(posedge clk); n++; end while (!ack && n < 64);
        q = dat_r;
        #1; cyc = 0; stb = 0; we = 0;
        if (n > 2) n_late++;
        if (n < 2) n_early++;              // same early ack seen with standard timing
        $display("%t  wait   %s adr %02h dat %02h  ack after %0d clocks", $time,
                 w ? "W" : "R", a, w ? d : q, n);
        repeat (4) @(posedge clk);
    endtask

    task automatic idcode(input bit bridge_timing, output logic [31:0] id);
        logic [7:0] q;
        if (bridge_timing) begin
            acc_bridge(1, 8'h70, 8'h80, q);
            acc_bridge(1, 8'h71, 8'hE0, q);
            repeat (3) acc_bridge(1, 8'h71, 8'h00, q);
            for (int i = 3; i >= 0; i--) begin acc_bridge(0, 8'h73, 8'h00, q); id[8*i +: 8] = q; end
            acc_bridge(1, 8'h70, 8'h00, q);
        end else begin
            acc_wait(1, 8'h70, 8'h80, q);
            acc_wait(1, 8'h71, 8'hE0, q);
            repeat (3) acc_wait(1, 8'h71, 8'h00, q);
            for (int i = 3; i >= 0; i--) begin acc_wait(0, 8'h73, 8'h00, q); id[8*i +: 8] = q; end
            acc_wait(1, 8'h70, 8'h00, q);
        end
    endtask

    initial begin
        logic [31:0] id_b, id_w;
        repeat (20) @(posedge clk);
        rst = 0;
        repeat (200) @(posedge clk);

        $display("---- standard WISHBONE (wait for ack) ----");
        idcode(0, id_w);
        $display("IDCODE (wait for ack)  = %08h", id_w);

        $display("---- bridge timing (2 clocks, ack ignored) ----");
        idcode(1, id_b);
        $display("IDCODE (bridge timing) = %08h", id_b);

        $display("bridge accesses %0d: ack on edge 1 (double access) %0d, no ack on edge 2 %0d, ack after STB %0d",
                 n_acc, n_early, n_noack, n_after);
        $display("waited accesses longer than 2 clocks %0d", n_late);
        // Known issue (user, 2026-12-10): the MachXO4 EFB simulation model may not return the
        // correct device ID; it was ported incorrectly from the MachXO3 EFB model. Radiant 2026.1.1 returns 0x012B2043 instead of the silicon IDCODE
        // 0x712BE043, so the test only requires the same valid ID under both timings; the
        // silicon value is checked on hardware (test T0).
        // Design check for future software releases: a fix is scheduled (release not known).
        // Re-run this test with each new Radiant release; once the model returns 0x712BE043,
        // require that value here (design plan open item O7).
        if (n_noack == 0 && n_early == 0 && n_after == 0 && n_late == 0 &&
            id_b == id_w && id_w != '0 && id_w != '1)
            $display("TEST PASSED");
        else
            $display("TEST FAILED");
        $finish;
    end

    initial begin #2ms; $display("TEST FAILED (timeout)"); $finish; end

endmodule

// Power-up reset stub for the EFB model (lfmxo4 has no PUR simulation model).
module tb_pur_stub (input wire PUR);
    wire PURNET = PUR;
endmodule
