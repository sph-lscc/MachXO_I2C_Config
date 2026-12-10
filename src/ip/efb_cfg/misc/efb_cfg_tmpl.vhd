component efb_cfg is
    port(
        wb_clk_i: in std_logic;
        wb_rst_i: in std_logic;
        wb_cyc_i: in std_logic;
        wb_stb_i: in std_logic;
        wb_we_i: in std_logic;
        wb_adr_i: in std_logic_vector(7 downto 0);
        wb_dat_i: in std_logic_vector(7 downto 0);
        wb_dat_o: out std_logic_vector(7 downto 0);
        wb_ack_o: out std_logic
    );
end component;

__: efb_cfg port map(
    wb_clk_i=>,
    wb_rst_i=>,
    wb_cyc_i=>,
    wb_stb_i=>,
    wb_we_i=>,
    wb_adr_i=>,
    wb_dat_i=>,
    wb_dat_o=>,
    wb_ack_o=>
);
