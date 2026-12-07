// =============================================================================
// cfg_wb_model.sv  (simulation only)
//
// Behavioural model of the MachXO3 EFB WISHBONE configuration interface, with the
// same module name and ports as the generated core src/ip/config_efb/config_EFB.v.
// It replaces that core in RTL simulation so the testbench can check, frame by
// frame, what the soft I2C target hands to the configuration logic.
//
// Registers (FPGA-TN-02064 Table 15.1): 0x70 CFGCR (bit 7 WBCE opens/closes a
// command frame), 0x71 CFGTXDR (command/data byte in), 0x72 CFGSR, 0x73 CFGRXDR
// (response byte out).
//
// Command behaviour is a simplified version of FPGA-TN-02055 Table 8.3: it is
// enough to run the programming sequence end to end (IDCODE, USERCODE, status,
// busy, enable, erase, page program, page read, DONE, disable, bypass, refresh).
// It is NOT a model of the real configuration logic timing or of its read-back
// dummy bytes; those are checked on hardware (docs/development_notes.md).
// =============================================================================
`timescale 1ns / 1ps

module config_EFB (
    input  wire       wb_clk_i,
    input  wire       wb_rst_i,
    input  wire       wb_cyc_i,
    input  wire       wb_stb_i,
    input  wire       wb_we_i,
    input  wire [7:0] wb_adr_i,
    input  wire [7:0] wb_dat_i,
    output logic [7:0] wb_dat_o,
    output logic      wb_ack_o
);
    // ---------------------------------------------------------------- settings
    parameter logic [31:0] IDCODE     = 32'h612B_E043;   // LCMXO3LF-9400C
    parameter int          BUSY_ERASE = 60000;            // clocks busy after erase
    parameter int          BUSY_PROG  = 8000;            // clocks busy after a page/USERCODE/DONE program
    parameter int          NPAGES     = 64;              // modelled CFG pages

    // ---------------------------------------------------------------- state visible to the testbench
    logic [31:0]  usercode = 32'h5052_4D41;              // "PRMA"
    logic [127:0] cfg_page [NPAGES];
    logic         cfg_erased  = 1'b0;
    logic         if_enabled  = 1'b0;                    // after 0x74, until 0x26
    logic         done_bit    = 1'b1;
    int           page_addr   = 0;
    int           busy_cnt    = 0;
    int           n_frames    = 0;                       // closed frames
    int           n_refresh   = 0;
    int           n_errors    = 0;                       // protocol errors seen by the model
    byte          last_frame[$];                         // bytes of the last closed frame

    // ---------------------------------------------------------------- frame state
    logic         wbce = 1'b0;
    byte          tx[$];                                 // bytes written in the open frame
    byte          rx[$];                                 // response bytes queued for CFGRXDR
    bit           responded;                             // response for this frame already queued

    // WISHBONE acknowledge: one cycle after the strobe (the bridge does not use it).
    always_ff @(posedge wb_clk_i or posedge wb_rst_i) begin
        if (wb_rst_i) wb_ack_o <= 1'b0;
        else          wb_ack_o <= wb_cyc_i & wb_stb_i & ~wb_ack_o;
    end

    function automatic int operands(byte op);
        // On the WISHBONE port every command has 3 operand bytes except the ones
        // TN-02055 lists with 2 (enable 0x74/0xC6, disable 0x26, refresh 0x79).
        case (op)
            8'h74, 8'hC6, 8'h26, 8'h79: return 2;
            default:                    return 3;
        endcase
    endfunction

    function automatic logic [31:0] status_word();
        // CFGSR-style status (TN-02055 Table 8.4): bit 12 busy, bit 13 fail,
        // bit 8 DONE, bit 9 configuration interface enabled.
        return {18'b0, 1'b0, (busy_cnt != 0), 2'b0, if_enabled, done_bit, 8'b0};
    endfunction

    // Queue the response once the opcode and its operands have arrived.
    task automatic respond();
        byte op = tx[0];
        logic [31:0] w;
        int npg;
        case (op)
            8'hE0: w = IDCODE;
            8'hC0: w = usercode;
            8'h3C: w = status_word();
            default: w = 'x;
        endcase
        case (op)
            8'hE0, 8'hC0, 8'h3C: for (int i = 3; i >= 0; i--) rx.push_back(w[8*i +: 8]);
            8'hF0: rx.push_back((busy_cnt != 0) ? 8'h80 : 8'h00);
            8'hE7: repeat (8) rx.push_back(8'h00);         // Feature Row (as in the generated JEDEC files)
            8'hFB: begin rx.push_back(8'h00); rx.push_back(8'h70); end   // FEABITS
            8'h73: begin                                   // read PP PP pages from the page pointer
                npg = {tx[2], tx[3]} & 16'h3FFF;
                for (int p = 0; p < npg; p++) begin
                    for (int i = 15; i >= 0; i--)
                        rx.push_back((page_addr < NPAGES) ? cfg_page[page_addr][8*i +: 8] : 8'hFF);
                    page_addr++;
                end
            end
            default: ;
        endcase
    endtask

    // Side effects when the frame closes.
    task automatic execute();
        byte op = tx[0];
        logic [127:0] pg;
        case (op)
            8'h74: if_enabled = 1'b1;
            8'h26: if_enabled = 1'b0;
            8'h0E: if (if_enabled) begin
                       if (tx[1] & 8'h04) begin                      // operand bit 18: CFG sector
                           foreach (cfg_page[i]) cfg_page[i] = '0;
                           cfg_erased = 1'b1;
                           done_bit   = 1'b0;
                       end
                       if (tx[1] & 8'h02) begin
                           $display("%t cfg_wb_model: ERROR Feature Row erase requested", $time);
                           n_errors++;
                       end
                       busy_cnt = BUSY_ERASE;
                   end else n_errors++;
            8'h46: page_addr = 0;
            8'hB4: if (tx.size() == 8) page_addr = {tx[6], tx[7]} & 16'h3FFF;   // Set Address M0 00 PP PP
                   else n_errors++;
            8'h70: if (if_enabled && tx.size() == 20) begin
                       for (int i = 0; i < 16; i++) pg[8*(15-i) +: 8] = tx[4+i];
                       if (page_addr < NPAGES) cfg_page[page_addr] = pg;
                       page_addr++;
                       busy_cnt = BUSY_PROG;
                   end else n_errors++;
            8'hC2: if (if_enabled && tx.size() == 8) begin
                       usercode = {tx[4], tx[5], tx[6], tx[7]};
                       busy_cnt = BUSY_PROG;
                   end else n_errors++;
            8'h5E: if (if_enabled) begin done_bit = 1'b1; busy_cnt = BUSY_PROG; end
                   else n_errors++;
            8'h79: n_refresh++;
            default: ;
        endcase
    endtask

    // ---------------------------------------------------------------- register access
    always @(posedge wb_clk_i) begin
        if (busy_cnt > 0) busy_cnt--;
        wb_dat_o <= 8'h00;
        if (!wb_rst_i && wb_cyc_i && wb_stb_i && !wb_ack_o) begin
            if (wb_we_i) begin
                case (wb_adr_i)
                    8'h70: begin
                        if (wb_dat_i[7] && !wbce) begin              // open a frame
                            tx.delete(); rx.delete(); responded = 0;
                        end else if (!wb_dat_i[7] && wbce) begin     // close the frame
                            if (tx.size() > 0) execute();
                            last_frame = tx;
                            n_frames++;
                        end
                        wbce = wb_dat_i[7];
                    end
                    8'h71: begin
                        if (!wbce) begin
                            $display("%t cfg_wb_model: ERROR CFGTXDR write outside a frame", $time);
                            n_errors++;
                        end
                        tx.push_back(wb_dat_i);
                        if (!responded && tx.size() == 1 + operands(tx[0])) begin
                            respond();
                            responded = 1;
                        end
                    end
                    default: begin
                        $display("%t cfg_wb_model: ERROR write to unexpected address %h", $time, wb_adr_i);
                        n_errors++;
                    end
                endcase
            end else begin
                case (wb_adr_i)
                    8'h73: begin
                        if (rx.size() == 0) begin
                            $display("%t cfg_wb_model: ERROR CFGRXDR read with no response queued (frame %p)", $time, tx);
                            n_errors++;
                            wb_dat_o <= 8'hEE;
                        end else
                            wb_dat_o <= rx.pop_front();
                    end
                    8'h72: wb_dat_o <= 8'h00;
                    default: begin
                        $display("%t cfg_wb_model: ERROR read from unexpected address %h", $time, wb_adr_i);
                        n_errors++;
                    end
                endcase
            end
        end
    end

endmodule
