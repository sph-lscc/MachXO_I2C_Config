// =============================================================================
// i2c_cfg_primary_b.sv
//
// Top level of implementation "primary_b" (lscc/i2c_cfg.rdf): primary image B, stored in the internal configuration flash (used to show an update from A to B).
// USERCODE "PRMB" is set in src/cst/primary_b.pdc. See Readme.md, "Images".
// =============================================================================
`timescale 1ns / 1ps

module i2c_cfg_primary_b (
    input  wire        scl,
    inout  wire        sda,
    output logic [7:0] led_n
);

    i2c_cfg_core #(
        .I2C_ADDR    (7'h40),
        .LED_PATTERN (7'b0000011)
    ) u_core (
        .scl   (scl),
        .sda   (sda),
        .led_n (led_n)
    );

endmodule
