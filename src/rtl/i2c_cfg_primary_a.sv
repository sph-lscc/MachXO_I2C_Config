// =============================================================================
// i2c_cfg_primary_a.sv
//
// Top level of implementation "primary_a" (lscc/i2c_cfg.rdf): primary image A, stored in the internal configuration flash.
// USERCODE "PRMA" is set in src/cst/primary_a.pdc. See Readme.md, "Images".
// =============================================================================
`timescale 1ns / 1ps

module i2c_cfg_primary_a (
    input  wire        scl,
    inout  wire        sda,
    output logic [7:0] led_n
);

    i2c_cfg_core #(
        .I2C_ADDR    (7'h40),
        .LED_PATTERN (7'b0000001)
    ) u_core (
        .scl   (scl),
        .sda   (sda),
        .led_n (led_n)
    );

endmodule
