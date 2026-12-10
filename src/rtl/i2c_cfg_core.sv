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
// image), led[7] blinks as a heartbeat.
//
// See Readme.md, "How it works", and docs/design_plan.md.
// =============================================================================
`timescale 1ns / 1ps

module i2c_cfg_core #(
    parameter logic [6:0] I2C_ADDR      = 7'h40,    // soft target address (approved: same as the hardened port)
    parameter logic [6:0] LED_PATTERN   = 7'h01,    // image identification on XLED0..XLED6
    parameter string      OSC_FREQ      = "26.60",  // OSCH NOM_FREQ, MHz
    parameter int         HEARTBEAT_BIT = 24        // led[7] toggles every 2^HEARTBEAT_BIT clocks (about 0.6 s at 26.6 MHz)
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
    logic       wb_we, wb_stb, wb_cyc, wb_ack;
    logic [7:0] wb_adr, wb_dat_w, wb_dat_r;

    assign sda = sda_oe ? 1'b0 : 1'bz;

    I2C2WB_bridge #(.I2C_ADDR(I2C_ADDR)) u_bridge (
        .bridge_enable  (1'b1),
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
    // EFB: WISHBONE configuration interface only (src/ip/efb_cfg)
    // -------------------------------------------------------------------------
    efb_cfg u_efb (
        .wb_clk_i (clk),
        .wb_rst_i (rst),
        .wb_cyc_i (wb_cyc),
        .wb_stb_i (wb_stb),
        .wb_we_i  (wb_we),
        .wb_adr_i (wb_adr),
        .wb_dat_i (wb_dat_w),
        .wb_dat_o (wb_dat_r),
        .wb_ack_o (wb_ack)      // not used: RD-02190 relies on the fixed EFB access time
    );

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

    assign led_n = ~{hb_cnt[HEARTBEAT_BIT], LED_PATTERN};

endmodule
