//   ==================================================================
//   >>>>>>>>>>>>>>>>>>>>>>> COPYRIGHT NOTICE <<<<<<<<<<<<<<<<<<<<<<<<<
//   ------------------------------------------------------------------
//   Copyright (c) 2019 by Lattice Semiconductor Corporation
//   ALL RIGHTS RESERVED 
//   ------------------------------------------------------------------
//
//   Permission:
//
//      Lattice SG Pte. Ltd. grants permission to use this code
//      pursuant to the terms of the Lattice Reference Design License Agreement. 
//
//
//   Disclaimer:
//
//      This VHDL or Verilog source code is intended as a design reference
//      which illustrates how these types of functions can be implemented.
//      It is the user's responsibility to verify their design for
//      consistency and functionality through the use of formal
//      verification methods.  Lattice provides no warranty
//      regarding the use or functionality of this code.
//
//   --------------------------------------------------------------------
//
//                  Lattice SG Pte. Ltd.
//                  101 Thomson Road, United Square #07-02  
//                  Singapore 307591
//
//                  web: http://www.latticesemi.com/
//                  email: techsupport@latticesemi.com
//
//   --------------------------------------------------------------------
//
// --------------------------------------------------------------------
//
//  Project:           I2C to WISHBONE configuration bridge
//  File:              I2C2WB_bridge.v
//  Description:       Interfaces a soft I2C port to the configuration
//                      logic via the internal WISHBONE port.
//
// --------------------------------------------------------------------
//
//------------------------------------------------------------
// Notes:
//
//    1- This design is suitable for upgrade path, but 
//         cannot (obviously) support programming of blank devices.
//    2- All sysConfig WRITE and READ functions are supported:
//
//------------------------------------------------------------
// Development History:
//
//   __DATE__ _BY_ _REV_ _DESCRIPTION___________________________
//   10/23/19  SH  0.00  Initial Design 
//
//------------------------------------------------------------
// Dependencies:
//    1- The I2C bus rate cannot be faster than 1.0 MHz
//    2- The WISHBONE clock must be at least 16x the IC bus clock
//    2- The WISHBONE clock equal to 40 MHz provides 50ns glitch filtering on SCL
//    3- Only 7-bit addressing is supported
//
//------------------------------------------------------------

`timescale 1ns/1ps

//----------------------------------------------------------------------------
//                                                                          --
//                         ENTITY DECLARATION                               --
//                                                                          --
//----------------------------------------------------------------------------
module I2C2WB_bridge (
        input   wire        bridge_enable,     // 1: Enable this logic 
        // I2C
        input   wire        SCL_in,     // I2C clock
        input   wire        SDA_in,     // I2C data Input
        output  wire        SDA_oe,     // I2C data Output
        // WISHBONE - to EFB
        input   wire        wb_clk_i,   // Clock
        input   wire        wb_rst_i,   // Reset 
        output  wire        wb_we_o,    // Write Enable
        output  wire  [7:0] wb_adr_o,   // Address
        output  wire  [7:0] wb_dat_o,   // Write data
        input   wire  [7:0] wb_dat_i,   // Read data 
        output  wire        wb_stb_o,   // Strobe 
        output  wire        wb_cyc_o,   // Cycle (= Strobe)
        output  wire  [7:0] wb_rd_data_reg //wb read data register out   
        );


//----------------------------------------------------------------------------
//                                                                          --
//                       ARCHITECTURE DEFINITION                            --
//                                                                          --
//----------------------------------------------------------------------------
//------------------------------
// INTERNAL SIGNAL DECLARATIONS: 
//------------------------------
// parameters (constants)

    // I2C address:
parameter  I2C_ADDR  = 7'h40;

    // WB SSM states:
`define  s_idle      2'b00
`define  s_assert    2'b01
`define  s_capture   2'b10

// wires (assigns)

wire            squelch          ;  // disable the logic by masking SDA/SCL inputs
wire            p_ack            ;  // ACK bit phase
wire            p_addr           ;  // Addr byte phase (including ACK)
wire            p_data           ;  // Data byte phase (including ACK)
wire            drive_addr_ack   ;  // Matched address ACK, drive '0' on SDA 
wire            drive_write_ack  ;  // ACK write bytes out on SDA
wire            drive_read_data  ;  // drive read data out on SDA
wire            wb_frame_open    ;  // Enable WB sysConfig port upon successful address match
wire            wb_frame_close   ;  // Disable WB sysConfig port upon Stop detection.

// regs (always)

reg             SDA_d1           ;  // Serial Data sample pipe
reg             SDA_d2           ;  // Serial Data sample pipe
reg             start_det        ;  // I2C start symbol detected
reg             start_latch      ;  // start_det -to- addr check complete
reg             stop_det         ;  // I2C stop symbol detected
reg             i2c_idle         ;  // No I2C transaction in progress
reg             SCL_d1           ;  // Serial Clock sample pipe
reg             SCL_d2           ;  // Serial Clock sample pipe
reg             SCL_d3           ;  // Serial Clock sample pipe
reg             SCL_re           ;  // Filtered SCL Rising  Edge detected
reg             SCL_fe           ;  // Filtered SCL Falling Edge detected
reg             SCL_re_d1        ;  // 'SCL_re' delayed by one clock
reg     [3:0]   I2C_bit_cnt      ;  // I2C bit position:  0: bus idle;  1-8: Addr/rw/data bits; 9: ACK/NACK
reg     [7:0]   I2C_byte_cnt     ;  // I2C byte position: 0: Address; 1+ Payload
reg     [7:0]   SDA_capt         ;  // Serial-to-Parallel shift register
reg             NACK_capt        ;  // ACK/NACK bit latch (1=NACK)
reg             addr_check       ;  // Address check period
reg             addr_match       ;  // Address match pulse
reg             addr_nomatch     ;  // Address not matched pulse
reg             addr_match_latch ;  // Latched address match, valid until next start/restart/stop
reg             i2c_active       ;  // Address match -to- stop
reg             rd_wr_latch      ;  // latched rd/wr bit (1=Read phase)
reg     [7:0]   SDA_wr_data      ;  // Parallel SDA data in
reg             WB_wr_byte       ;  // write input SDA byte to WISHBONE
reg             WB_rd_byte       ;  // latched read byte from WISHBONE
reg     [7:0]   serial_capt      ;  // parallel-to-serial pipe for SDA output
reg     [7:0]   parallel_capt    ;  // WB read data
     

reg    [7:0]    wb_adr            ;  // WISHBONE address
reg    [7:0]    wb_dat            ;  // WISHBONE write data
reg             wb_we             ;  // WISHBONE write enable
reg             wb_str            ;  // WISHBONE strobe
reg    [1:0]    state_n           ;  // WISHBONE SSM state variable
reg    [7:0]    WB_read_data      ;  // latched WISHBONE read data


//-------------------------------------//
//-- assign (non-process) operations --//
//-------------------------------------//

assign squelch = !bridge_enable;

//-------------------------------------//
//---- always (process) operations ----//
//-------------------------------------//

///////////////////////  I2C Interface ////////////////////////////


//  START/STOP detection
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        SDA_d1    <= 1'b1;
        SDA_d2    <= 1'b1;
        start_det <= 1'b0;
        stop_det  <= 1'b0;
        i2c_idle  <= 1'b1;
      end else begin
        SDA_d1 <= SDA_in || squelch;
        SDA_d2 <= SDA_d1;
        start_det <= !SDA_d1 &  SDA_d2 & SCL_in;  // SDA falling edge while SCL high
        stop_det  <=  SDA_d1 & !SDA_d2 & SCL_in;  // SDA rising  edge while SCL high
        if (start_det) begin 
          i2c_idle <= 0;
        end else if (stop_det || addr_nomatch)
          i2c_idle <= 1;
      end
    end

//  SCL filter  
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        SCL_d1    <= 1'b1;
        SCL_d2    <= 1'b1;
        SCL_d3    <= 1'b1;
        SCL_re    <= 1'b0;
        SCL_fe    <= 1'b0;
        SCL_re_d1 <= 1'b0;
      end else begin
        SCL_d1 <= SCL_in || squelch;
        SCL_d2 <= SCL_d1;
        SCL_d3 <= SCL_d2;
        SCL_re <=  SCL_d1 &   SCL_d2 & !SCL_d3; // debounced SCL rising edge
        SCL_fe <= !SCL_d1 &  !SCL_d2 &  SCL_d3; // debounced SCL falling edge
        SCL_re_d1 <= SCL_re;
      end
    end

/*
assign SCL_set =  SCL_d1 &&  SCL_d2 &&  SCL_d3;
assign SCL_clr = !SCL_d1 && !SCL_d2 && !SCL_d3;

//  SCL filter  
---------------------  more robest filter:  set: 3 highs, clear 3 lows  ---------------------------------- 
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        SCL_d1    <= 1'b1;
        SCL_d2    <= 1'b1;
        SCL_d3    <= 1'b1;
        SCL_filt  <= 1'b0;
        SCL_re    <= 1'b0;
        SCL_fe    <= 1'b0;
        SCL_re_d1 <= 1'b0;
      end else begin
        SCL_d1 <= SCL_in || squelch;
        SCL_d2 <= SCL_d1;
        SCL_d3 <= SCL_d2;
        if (SCL_set)       SCL_filt <= 1'b1;
        else if (SCL_clr)  SCL_filt <= 1'b0;
        SCL_re <=  SCL_set && (SCL_filt == 0);            // debounced SCL rising edge
        SCL_fe <=  SCL_clr && (SCL_filt == 1);            // debounced SCL falling edge
        SCL_re_d1 <= SCL_re;
      end
    end
*/

//  Count bits, bytes
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        I2C_bit_cnt  <= 4'b0;
        I2C_byte_cnt <= 8'b0;
      end else begin
        if (start_det || i2c_idle || squelch) begin         // start/stop conditions override any current state
          I2C_bit_cnt  <= 4'b0;
          I2C_byte_cnt <= 8'b0;
        end else if (SCL_fe) begin              // count bits 1-9
          if (p_ack) begin
            I2C_bit_cnt  <= 1'b1;
            I2C_byte_cnt <= I2C_byte_cnt + 1'b1;
          end else
            I2C_bit_cnt  <= I2C_bit_cnt + 1'b1;
        end  
      end
    end

assign p_ack = (I2C_bit_cnt == 4'h9);
assign p_addr = (I2C_byte_cnt == 8'h0) && (I2C_bit_cnt != 4'h0) && !i2c_idle;
assign p_data = (I2C_byte_cnt != 8'h0) && (I2C_bit_cnt != 4'h0);

//  Capture, deserialize SDA input
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        SDA_capt <= 8'b0;
        NACK_capt <= 1'b1;
      end else
        if (i2c_idle || squelch)
          NACK_capt <= 1'b1;
        else if (SCL_re && (p_addr || p_data)) begin      // capture address+rw, data bits
          if (!p_ack)
            SDA_capt <= {SDA_capt[7:0], SDA_in};
          else
            NACK_capt <= SDA_in;
        end
    end

//  I2C address detection, ACK
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        addr_check        <= 1'b0;
        addr_match        <= 1'b0;
        addr_nomatch      <= 1'b0;
        addr_match_latch  <= 1'b0;
        i2c_active        <= 1'b0;
        rd_wr_latch       <= 1'b0;
        SDA_wr_data       <= 8'b0;
      end else begin
        addr_check        <= 1'b0;
        addr_match        <= 1'b0;
        addr_nomatch      <= 1'b0;
        if (start_det) begin
          addr_match_latch <= 1'b0;
          rd_wr_latch      <= 1'b0;
        end else if (stop_det || squelch) begin
          i2c_active       <= 1'b0;
          addr_match_latch <= 1'b0;
          rd_wr_latch      <= 1'b0;
        end else if ((I2C_bit_cnt == 4'h8) && SCL_re_d1)
          if (I2C_byte_cnt == 8'h0) begin
            addr_check <= 1;
            rd_wr_latch <= SDA_capt[0];
            if (SDA_capt[7:1] == I2C_ADDR) begin
              addr_match <= 1;
              addr_match_latch <= 1;
              i2c_active       <= 1;
            end else begin
              addr_match_latch <= 0;
              addr_nomatch     <= 1;
            end
          end else
            SDA_wr_data <= SDA_capt;
      end
    end

assign drive_addr_ack = p_addr && p_ack && addr_match_latch;
assign drive_write_ack = p_data && p_ack && addr_match_latch & !rd_wr_latch;
assign drive_read_data = p_data && !p_ack && addr_match_latch & rd_wr_latch;


//  Mark WISHBONE read/write times
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        WB_wr_byte     <= 1'b0;  // write bytes for both read/write
        WB_rd_byte     <= 1'b0;  // read bytes early for read cycles
      end else begin
        if (drive_write_ack && SCL_re_d1)   
          WB_wr_byte  <= 1'b1;  
        else 
          WB_wr_byte  <= 1'b0;
        if (addr_match_latch && p_ack && !NACK_capt && rd_wr_latch && SCL_re_d1)   
          WB_rd_byte  <= 1'b1;  
        else 
          WB_rd_byte  <= 1'b0;
      end
    end
  
//  START latch 
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        start_latch <= 1'b0;
      end else begin
        if (start_det && i2c_idle) begin 
          start_latch <= 1;                 // if idle is low, then was restart condition.  only latch 'starts' 
        end else if (addr_check || squelch)
          start_latch <= 0;
      end
    end

//assign wb_frame_open  = start_det && i2c_idle;    // need to improved this - e.g. gate by addr_match
assign wb_frame_open  = addr_match && start_latch;    
assign wb_frame_close = stop_det && i2c_active;
  
//  Capture and serialize the WB read data to SO
always @ (posedge wb_clk_i or posedge wb_rst_i)
    begin
      if (wb_rst_i) begin
        serial_capt     <= 8'b0;  // 
        parallel_capt     <= 8'b0;  // 
      end else if (i2c_idle || squelch) begin
        serial_capt     <= 8'b0;  // 
        parallel_capt     <= 8'b0;  // 
      end else if (SCL_fe) begin
        if ((I2C_bit_cnt == 9)) begin     // confirm bit position for load, qualify with read phase?
          serial_capt <= WB_read_data;
          parallel_capt <= WB_read_data;
        end else 
          serial_capt <= {serial_capt[6:0],1'b0}; 
      end
    end


  
// Generate WB cycles for Start, Stop, Writes, Reads, Capture Read data
always @ (posedge wb_clk_i or posedge wb_rst_i)
  begin
    if (wb_rst_i) begin
      wb_adr     <= 8'h0;
      wb_dat     <= 8'h0;
      wb_we      <= 1'b0;
      wb_str     <= 1'b0;
      state_n      <=  `s_idle;
      WB_read_data <= 8'h0;
    end else begin
              case (state_n)
                  `s_idle : begin      // Start a WB read or write cycle
                      if (wb_frame_open) begin    
                        wb_adr <= 8'h70;       // write pre-op WB framing command
                        wb_dat <= 8'h80;
                        wb_we <= 1;
                        wb_str <= 1;
                        state_n <= `s_assert;
                      end else if (WB_wr_byte) begin
                        wb_adr <= 8'h71;       // write bytes for write cycles  
                        wb_dat <= SDA_wr_data;
                        wb_we <= 1;
                        wb_str <= 1;
                        state_n <= `s_assert;
                      end else if (WB_rd_byte) begin
                        wb_adr <= 8'h73;       // read bytes for read cycles  
                        wb_dat <= 8'h00;
                        wb_we <= 0;
                        wb_str <= 1;
                        state_n <= `s_assert;
                      end else if (wb_frame_close) begin
                        wb_adr <= 8'h70;       // write post-op WB framing command
                        wb_dat <= 8'h00;
                        wb_we <= 1;
                        wb_str <= 1;
                        WB_read_data <= 8'h0;
                        state_n <= `s_assert;
                      end else begin
                        wb_we <= 0;
                        wb_str <= 0;
                        state_n <= `s_idle;
                      end
                    end
                  `s_assert : begin      // Assert for one cycle
                        state_n <= `s_capture;
                      end
                  `s_capture : begin      // Assert/capture data on second cycle, goto idle. (wb_ack_i is implied, guaranteed by EFB)
                        wb_we <= 0;
                        wb_str <= 0;
                        WB_read_data <= wb_dat_i;
                        state_n <= `s_idle;
                      end
                  default : begin
                        wb_adr     <= 8'h0;
                        wb_dat     <= 8'h0;
                        wb_we      <= 1'b0;
                        wb_str     <= 1'b0;
                        state_n      <=  `s_idle;
                        WB_read_data <= 8'h0;
                      end
              endcase
    end
 end
        





//-------------------------------------//
//-------- output assignments  --------//
//-------------------------------------//

// oe means drive low.
assign  SDA_oe = bridge_enable && 
                  (drive_addr_ack 
                || drive_write_ack
                || (drive_read_data && !serial_capt[7] && !NACK_capt));  // shouldn't drive if last byte was NACK'd


assign  wb_adr_o = wb_adr;
assign  wb_dat_o = wb_dat;
assign  wb_we_o  = wb_we ;
assign  wb_stb_o =  wb_str;
assign  wb_cyc_o =  wb_str;

assign  wb_rd_data_reg = parallel_capt;

endmodule
