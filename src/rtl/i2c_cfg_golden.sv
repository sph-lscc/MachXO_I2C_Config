// =============================================================================
// i2c_cfg_golden.sv
//
// Top level of implementation "golden" (lscc/i2c_cfg.rdf): golden (fail-safe) image, stored in the external SPI flash at 0x010000.
// USERCODE "GLD1" is set in src/cst/golden.pdc. See Readme.md, "Images".
// =============================================================================
`timescale 1ns / 1ps

module i2c_cfg_golden (
    input  wire        scl,
    inout  wire        sda,
    output logic [7:0] led_n
);

    i2c_cfg_core #(
        .I2C_ADDR    (7'h40),
        .LED_PATTERN (7'b1111111)
    ) u_core (
        .scl   (scl),
        .sda   (sda),
        .led_n (led_n)
    );

endmodule
