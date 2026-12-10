// =============================================================================
// i2c_cfg_core.sv
//
// Soft I2C configuration target for the MachXO4 (LFMXO4-110HC), shared by every
// image of the I2C_Config design (golden image in SPI flash, primary images in
// the internal configuration flash).
//
//   SCL/SDA (balls B12/A12, the dedicated I2C configuration pins, used as user
//   I/O because SYSCONFIG I2C_PORT=DISABLE)
//     -> I2C2WB_bridge (FPGA-RD-02190, I2C target -> WISHBONE master)
//     -> wb_one_access (one EFB access per bridge strobe, design plan O9)
//     -> efb_cfg       (lscc_efb 1.3.0, WISHBONE configuration interface only,
//        src/ip/efb_cfg; registers 0x70..0x75, FPGA-IPUG-02287)
//     -> configuration logic (same command set as the hardened I2C port,
//        FPGA-TN-02393)
//
// Clock: internal oscillator OSCH at OSC_FREQ (FPGA-TN-02391). RD-02190 requires the WISHBONE
// clock to be at least 16 times the SCL rate (26.6 MHz -> 1.66 MHz SCL limit,
// above the 400 kHz used here).
//
// LEDs (board XLED0..XLED7, active low): led[6:0] show LED_PATTERN (identifies the
// image), led[7] blinks as a heartbeat (about 0.6 s per half period); it blinks
// 8 times faster once wb_one_access has seen an EFB access that was not
// acknowledged within the bridge's two clocks (sticky until reconfiguration).
//
// See Readme.md, "How it works", and docs/design_plan.md.
// =============================================================================
`timescale 1ns / 1ps

module i2c_cfg_core #(
    parameter logic [6:0] I2C_ADDR      = 7'h40,    // soft target address (approved: same as the hardened port)
    parameter logic [6:0] LED_PATTERN   = 7'h01,    // image identification on XLED0..XLED6
    parameter string      OSC_FREQ      = "26.60",  // OSCH NOM_FREQ, MHz
    parameter int         HEARTBEAT_BIT = 24,       // led[7] toggles every 2^HEARTBEAT_BIT clocks (about 0.6 s at 26.6 MHz)
    parameter int         REFRESH_LOCK_BIT = 23     // target disabled for 2^REFRESH_LOCK_BIT clocks after REFRESH (about 315 ms)
) (
    input  wire       scl,       // I2C clock (input only: the target never stretches the clock)
    inout  wire       sda,       // I2C data, open drain
    output logic [7:0] led_n     // board LEDs XLED0..XLED7 (balls G1 H2 J2 F4 H1 J1 G3 G4), active low
);

    // -------------------------------------------------------------------------
    // Clock: internal oscillator
    // -------------------------------------------------------------------------
    logic clk;

    OSCH #(.NOM_FREQ(OSC_FREQ)) u_osch (
        .STDBY    (1'b0),
        .OSC      (clk),
        .SEDSTDBY ()
    );

    // -------------------------------------------------------------------------
    // Power-on reset: held for 16 clocks after configuration. The counter
    // starts at zero because GSR clears all registers at the end of
    // configuration.
    // -------------------------------------------------------------------------
    logic [3:0] por_cnt = 4'h0;
    logic       rst;

    always_ff @(posedge clk) begin
        if (por_cnt != 4'hF)
            por_cnt <= por_cnt + 4'd1;
    end

    assign rst = (por_cnt != 4'hF);

    // -------------------------------------------------------------------------
    // I2C target -> WISHBONE bridge (FPGA-RD-02190)
    // -------------------------------------------------------------------------
    logic       sda_oe;
    logic       wb_we, wb_stb, wb_cyc;              // bridge side
    logic [7:0] wb_adr, wb_dat_w, wb_dat_r;
    logic       efb_we, efb_stb, efb_cyc, efb_ack;  // EFB side
    logic [7:0] efb_adr, efb_dat_w, efb_dat_r;
    logic       efb_done;                           // an EFB access completes on this edge
    logic       wb_err;                             // sticky: EFB access not acknowledged in time

    assign sda = sda_oe ? 1'b0 : 1'bz;

    logic refresh_lock;     // see "REFRESH lockout" below

    I2C2WB_bridge #(.I2C_ADDR(I2C_ADDR)) u_bridge (
        .bridge_enable  (!refresh_lock),
        .SCL_in         (scl),
        .SDA_in         (sda),
        .SDA_oe         (sda_oe),
        .wb_clk_i       (clk),
        .wb_rst_i       (rst),
        .wb_we_o        (wb_we),
        .wb_adr_o       (wb_adr),
        .wb_dat_o       (wb_dat_w),
        .wb_dat_i       (wb_dat_r),
        .wb_stb_o       (wb_stb),
        .wb_cyc_o       (wb_cyc),
        .wb_rd_data_reg ()
    );

    // -------------------------------------------------------------------------
    // One EFB access per bridge strobe (design plan O9). The bridge holds STB
    // for two clocks and ignores the acknowledge; the adapter ends the EFB
    // access at its acknowledge, holds the read data and flags an access that
    // is not acknowledged within the two clocks.
    // -------------------------------------------------------------------------
    wb_one_access u_one (
        .clk     (clk),
        .rst     (rst),
        .m_cyc   (wb_cyc),
        .m_stb   (wb_stb),
        .m_we    (wb_we),
        .m_adr   (wb_adr),
        .m_dat_w (wb_dat_w),
        .m_dat_r (wb_dat_r),
        .m_ack   (),            // the bridge has no acknowledge input
        .s_cyc   (efb_cyc),
        .s_stb   (efb_stb),
        .s_we    (efb_we),
        .s_adr   (efb_adr),
        .s_dat_w (efb_dat_w),
        .s_dat_r (efb_dat_r),
        .s_ack   (efb_ack),
        .s_done  (efb_done),
        .err     (wb_err)
    );

    // -------------------------------------------------------------------------
    // EFB: WISHBONE configuration interface only (src/ip/efb_cfg)
    // -------------------------------------------------------------------------
    efb_cfg u_efb (
        .wb_clk_i (clk),
        .wb_rst_i (rst),
        .wb_cyc_i (efb_cyc),
        .wb_stb_i (efb_stb),
        .wb_we_i  (efb_we),
        .wb_adr_i (efb_adr),
        .wb_dat_i (efb_dat_w),
        .wb_dat_o (efb_dat_r),
        .wb_ack_o (efb_ack)
    );

    // -------------------------------------------------------------------------
    // REFRESH lockout
    //
    // After a REFRESH command (0x79 00 00) completes, any further access to the
    // configuration interface during tREFRESH aborts the refresh and leaves the
    // device unprogrammed (FPGA-IPUG-02287 Table 6.15). The REFRESH frame ends
    // with the frame-close write (0x70 <= 0x00) that the bridge issues on STOP.
    // From then on the bridge is disabled (bridge_enable = 0: SCL/SDA inputs
    // masked, SDA released, so the target NACKs and makes no WISHBONE access).
    // The refresh reconfigures the device, which clears the lockout. If it does
    // not take place, the target comes back after 2^REFRESH_LOCK_BIT clocks.
    // Writes are tracked on efb_done from wb_one_access: exactly one per
    // completed EFB access, whichever clock the EFB acknowledges on (O9).
    // -------------------------------------------------------------------------
    logic                    wb_wr_done;
    logic                    cmd_first;     // next 0x71 byte is the command opcode
    logic                    cmd_refresh;   // the open frame carries REFRESH
    logic [REFRESH_LOCK_BIT:0] lock_cnt;

    assign wb_wr_done = efb_done && efb_we;

    always_ff @(posedge clk) begin
        if (rst) begin
            cmd_first    <= 1'b0;
            cmd_refresh  <= 1'b0;
            refresh_lock <= 1'b0;
            lock_cnt     <= '0;
        end else if (refresh_lock) begin
            lock_cnt <= lock_cnt + 1'b1;
            if (lock_cnt[REFRESH_LOCK_BIT])
                refresh_lock <= 1'b0;
        end else if (wb_wr_done) begin
            if (efb_adr == 8'h70 && efb_dat_w[7]) begin           // frame open
                cmd_first   <= 1'b1;
                cmd_refresh <= 1'b0;
            end else if (efb_adr == 8'h71 && cmd_first) begin     // opcode
                cmd_first   <= 1'b0;
                cmd_refresh <= (efb_dat_w == 8'h79);
            end else if (efb_adr == 8'h70 && !efb_dat_w[7]) begin // frame close
                cmd_first    <= 1'b0;
                cmd_refresh  <= 1'b0;
                refresh_lock <= cmd_refresh;
                lock_cnt     <= '0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // LEDs
    // -------------------------------------------------------------------------
    logic [HEARTBEAT_BIT:0] hb_cnt;

    always_ff @(posedge clk) begin
        if (rst)
            hb_cnt <= '0;
        else
            hb_cnt <= hb_cnt + 1'b1;
    end

    // led[7]: heartbeat; 8 times faster after a WISHBONE timing error (wb_err)
    assign led_n = ~{(wb_err ? hb_cnt[HEARTBEAT_BIT-3] : hb_cnt[HEARTBEAT_BIT]), LED_PATTERN};

endmodule
