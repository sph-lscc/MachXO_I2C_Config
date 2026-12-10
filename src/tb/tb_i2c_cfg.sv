// =============================================================================
// tb_i2c_cfg.sv  (self-checking)
//
// Drives the soft I2C configuration target (i2c_cfg_primary_a -> i2c_cfg_core ->
// I2C2WB_bridge) as the host does on the board, through the EFB model
// src/tb/cfg_wb_model.sv, and checks every WISHBONE frame and every byte read.
//
// The host sequence is the one used for the hardened I2C port at address 0x40
// (FPGA-TN-02393 Table 8.2, transparent mode). It is run at 100 kHz
// and at 400 kHz.
//
// Pass criterion: the line "TEST PASSED" (any failure prints "TEST FAILED").
// =============================================================================
`timescale 1ns / 1ps

module tb_i2c_cfg;

    localparam logic [6:0] ADDR    = 7'h40;
    localparam int         NPG     = 4;          // pages written in the update test

    // ---------------------------------------------------------------- bus and DUT
    wire  scl, sda;
    logic scl_lo = 1'b0, sda_lo = 1'b0;          // master drives low when 1
    wire  [7:0] led_n;

    pullup (scl);
    pullup (sda);
    assign scl = scl_lo ? 1'b0 : 1'bz;
    assign sda = sda_lo ? 1'b0 : 1'bz;

    i2c_cfg_primary_a dut (.scl(scl), .sda(sda), .led_n(led_n));
    // REFRESH lockout shortened for simulation: 2^14 clocks (about 0.6 ms) instead of 2^23.
    defparam dut.u_core.REFRESH_LOCK_BIT = 14;

    // ---------------------------------------------------------------- bookkeeping
    int  errors = 0;
    int  busy_seen = 0;                          // polls that returned busy (proves the polling path)
    real t_half = 1250.0;                        // half SCL period, ns (set per run)

    task automatic fail(string msg);
        errors++;
        $display("%t ERROR: %s", $time, msg);
    endtask

    task automatic check32(string what, logic [31:0] got, logic [31:0] exp);
        if (got !== exp) fail($sformatf("%s = %h, expected %h", what, got, exp));
        else             $display("%t   %s = %h (ok)", $time, what, got);
    endtask

    // ---------------------------------------------------------------- I2C master (open drain)
    task automatic bus_start();
        // From idle (SCL and SDA high): SDA falls while SCL is high, then SCL falls.
        sda_lo = 1; #(t_half);
        scl_lo = 1; #(t_half/2);
    endtask

    task automatic bus_stop();
        // SCL is low here: SDA low, SCL high, then SDA rises while SCL is high.
        sda_lo = 1; #(t_half/2);
        scl_lo = 0; #(t_half);
        sda_lo = 0; #(t_half);
    endtask

    task automatic bit_out(bit b);
        sda_lo = !b;  #(t_half/2);
        scl_lo = 0;   #(t_half);
        scl_lo = 1;   #(t_half/2);
    endtask

    task automatic bit_in(output bit b);
        sda_lo = 0;   #(t_half/2);
        scl_lo = 0;   #(t_half/2);
        b = (sda !== 1'b0);
        #(t_half/2);
        scl_lo = 1;   #(t_half/2);
    endtask

    task automatic wr_byte(byte d, output bit ack);
        bit a;
        for (int i = 7; i >= 0; i--) bit_out(d[i]);
        bit_in(a);
        ack = !a;
    endtask

    task automatic rd_byte(output byte d, input bit ack);
        bit b;
        for (int i = 7; i >= 0; i--) begin bit_in(b); d[i] = b; end
        bit_out(!ack);
    endtask

    // ---------------------------------------------------------------- transactions
    // Write: START, address+W, bytes, STOP. Every byte must be acknowledged.
    task automatic cfg_write(byte bytes[$], logic [6:0] addr = ADDR, bit expect_ack = 1);
        bit ack;
        bus_start();
        wr_byte({addr, 1'b0}, ack);
        if (ack != expect_ack) fail($sformatf("address %h+W: ack=%0d, expected %0d", addr, ack, expect_ack));
        if (ack) foreach (bytes[i]) begin
            wr_byte(bytes[i], ack);
            if (!ack) fail($sformatf("byte %0d (%h) of %p not acknowledged", i, bytes[i], bytes));
        end
        bus_stop();
        #(4*t_half);
    endtask

    // Command then read: START, address+W, command bytes, repeated START, address+R,
    // n bytes (ACK all but the last), STOP. This is the hardened-port read format.
    task automatic cfg_read(byte cmd[$], int n, output byte data[$]);
        bit ack;
        byte d;
        data.delete();
        bus_start();
        wr_byte({ADDR, 1'b0}, ack);  if (!ack) fail("address+W not acknowledged");
        foreach (cmd[i]) begin
            wr_byte(cmd[i], ack);
            if (!ack) fail($sformatf("command byte %0d not acknowledged", i));
        end
        // repeated START: release SDA while SCL is low, raise SCL, pull SDA low, pull SCL low
        sda_lo = 0; #(t_half/2);
        scl_lo = 0; #(t_half/2);
        sda_lo = 1; #(t_half/2);
        scl_lo = 1; #(t_half/2);
        wr_byte({ADDR, 1'b1}, ack);  if (!ack) fail("address+R not acknowledged");
        for (int i = 0; i < n; i++) begin
            rd_byte(d, i < n-1);
            data.push_back(d);
        end
        bus_stop();
        #(4*t_half);
    endtask

    function automatic logic [31:0] w32(byte b[$]);
        return {b[0], b[1], b[2], b[3]};
    endfunction

    // Poll the busy flag (0xF0, bit 7) until clear.
    task automatic wait_not_busy(string what);
        byte r[$];
        int  n = 0;
        do begin
            cfg_read('{8'hF0, 8'h00, 8'h00, 8'h00}, 1, r);
            n++;
        end while (r[0][7] && n < 100);
        busy_seen += n - 1;
        if (r[0][7]) fail($sformatf("still busy after %s", what));
        else         $display("%t   not busy after %s (%0d polls)", $time, what, n);
    endtask

    // Check the last WISHBONE frame the model received.
    task automatic check_frame(string what, byte exp[$]);
        if (dut.u_core.u_efb.last_frame != exp)
            fail($sformatf("%s: frame %p, expected %p", what, dut.u_core.u_efb.last_frame, exp));
    endtask

    // ---------------------------------------------------------------- one complete run
    task automatic run_sequence(real khz);
        byte r[$], cmd[$], exp[$];
        logic [127:0] page [NPG];
        int f0;

        t_half = 1.0e6 / khz / 2.0;
        $display("\n%t ===== run at %0.0f kHz =====", $time, khz);

        // T1: IDCODE (also the first command after power-up, FPGA-TN-02393)
        f0 = dut.u_core.u_efb.n_frames;
        cfg_read('{8'hE0, 8'h00, 8'h00, 8'h00}, 4, r);
        check32("T1 IDCODE", w32(r), 32'h712B_E043);
        check_frame("T1 frame", '{8'hE0, 8'h00, 8'h00, 8'h00});
        if (dut.u_core.u_efb.n_frames != f0 + 1)
            fail("T1: a repeated START must not open a second WISHBONE frame");

        // T2: another address is ignored (no ACK, no WISHBONE frame)
        f0 = dut.u_core.u_efb.n_frames;
        cfg_write('{8'hE0, 8'h00, 8'h00, 8'h00}, 7'h41, 0);
        if (dut.u_core.u_efb.n_frames != f0) fail("T2: frame opened for address 0x41");
        else $display("%t   T2 address 0x41 ignored (ok)", $time);

        // T3: USERCODE
        cfg_read('{8'hC0, 8'h00, 8'h00, 8'h00}, 4, r);
        check32("T3 USERCODE", w32(r), dut.u_core.u_efb.usercode);

        // T4: transparent update of the configuration flash (FPGA-TN-02393)
        for (int p = 0; p < NPG; p++) page[p] = {$urandom, $urandom, $urandom, $urandom};

        cfg_write('{8'h74, 8'h08, 8'h00});                         check_frame("enable", '{8'h74, 8'h08, 8'h00});
        cfg_write('{8'h0E, 8'h04, 8'h00, 8'h00});                  check_frame("erase CFG", '{8'h0E, 8'h04, 8'h00, 8'h00});
        wait_not_busy("erase");
        cfg_write('{8'h46, 8'h00, 8'h00, 8'h00});
        for (int p = 0; p < NPG; p++) begin
            cmd = '{8'h70, 8'h00, 8'h00, 8'h01};
            for (int i = 15; i >= 0; i--) cmd.push_back(page[p][8*i +: 8]);
            cfg_write(cmd);
            check_frame($sformatf("program page %0d", p), cmd);
            wait_not_busy($sformatf("page %0d", p));
        end
        cfg_write('{8'hC2, 8'h00, 8'h00, 8'h00, 8'h50, 8'h52, 8'h4D, 8'h42});   // USERCODE "PRMB"
        wait_not_busy("USERCODE");

        // verify by read-back, one page at a time as scripts/xo4_cfg_i2c.py does
        // (Set Address 0xB4, then Read 0x73 00 00 01: identical on the hardened port and here)
        exp.delete();
        r.delete();
        for (int p = 0; p < NPG; p++) begin
            byte got[$];
            cfg_write('{8'hB4, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, byte'(p)});
            cfg_read('{8'h73, 8'h00, 8'h00, 8'h01}, 16, got);
            for (int i = 15; i >= 0; i--) exp.push_back(page[p][8*i +: 8]);
            r = {r, got};
        end
        if (r != exp) fail("T4 read-back differs from the written pages");
        else          $display("%t   T4 single-page read-back of %0d pages matches (ok)", $time, NPG);

        // Feature Row read (the tool compares it with the JEDEC file before erasing)
        cfg_read('{8'hE7, 8'h00, 8'h00, 8'h00}, 8, r);
        if (r.size() != 8 || r[7] !== 8'h00) fail("T4 Feature Row read");
        cfg_read('{8'hFB, 8'h00, 8'h00, 8'h00}, 2, r);
        if (r.size() != 2 || r[1] !== 8'h70) fail($sformatf("T4 FEABITS read %p", r));

        cfg_write('{8'h5E, 8'h00, 8'h00, 8'h00});
        wait_not_busy("DONE");
        cfg_read('{8'h3C, 8'h00, 8'h00, 8'h00}, 4, r);
        if (w32(r)[13]) fail("T4 status: fail bit set");
        if (!w32(r)[8]) fail("T4 status: DONE not set");
        cfg_write('{8'h26, 8'h00, 8'h00});
        cfg_write('{8'hFF, 8'hFF, 8'hFF, 8'hFF});

        for (int p = 0; p < NPG; p++)
            if (dut.u_core.u_efb.cfg_page[p] !== page[p]) fail($sformatf("T4 model page %0d differs", p));
        cfg_read('{8'hC0, 8'h00, 8'h00, 8'h00}, 4, r);
        check32("T4 USERCODE after update", w32(r), 32'h5052_4D42);

        // T5: REFRESH is passed through (the real device then reloads). Afterwards the
        // target must make no configuration access during tREFRESH (FPGA-IPUG-02287
        // Table 6.15): it NACKs its address and opens no frame until the lockout ends.
        f0 = dut.u_core.u_efb.n_refresh;
        cfg_write('{8'h79, 8'h00, 8'h00});
        if (dut.u_core.u_efb.n_refresh != f0 + 1) fail("T5 REFRESH not received");
        if (!dut.u_core.refresh_lock) fail("T5 lockout not active after REFRESH");
        f0 = dut.u_core.u_efb.n_frames;
        cfg_write('{8'hE0, 8'h00, 8'h00, 8'h00}, ADDR, 0);
        if (dut.u_core.u_efb.n_frames != f0) fail("T5 frame opened during the REFRESH lockout");
        else $display("%t   T5 address NACKed, no access during lockout (ok)", $time);
        wait (!dut.u_core.refresh_lock);
        #(4*t_half);
        cfg_read('{8'hE0, 8'h00, 8'h00, 8'h00}, 4, r);
        check32("T5 IDCODE after lockout", w32(r), 32'h712B_E043);

        // restore USERCODE for the next run
        dut.u_core.u_efb.usercode = 32'h5052_4D41;
    endtask

    // ---------------------------------------------------------------- checks running all the time
    // The target must never pull SDA low unless it has been addressed.
    always @(negedge sda)
        if (!sda_lo && !dut.u_core.u_bridge.addr_match_latch && $time > 0)
            fail("SDA pulled low by the target while not addressed");

    // ---------------------------------------------------------------- main
    initial begin
        #(5us);                                   // power-on reset and oscillator start
        if (led_n[6:0] !== ~7'b0000001) fail($sformatf("LED pattern %b", led_n));
        run_sequence(100.0);
        run_sequence(400.0);

        if (busy_seen == 0) fail("the busy flag was never seen set: polling not exercised");
        else $display("%t polls that returned busy: %0d", $time, busy_seen);
        if (dut.u_core.u_efb.n_errors != 0)
            fail($sformatf("EFB model reported %0d protocol errors", dut.u_core.u_efb.n_errors));
        $display("\n%t frames received by the EFB model: %0d", $time, dut.u_core.u_efb.n_frames);
        if (errors == 0) $display("TEST PASSED");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin
        #(200ms);
        $display("TEST FAILED (timeout)");
        $finish;
    end

endmodule
