// soc_system for the display variant of DE10_Nano_SoC_FB_DB25 (build.sh with VARIANT=display).
//
// Same module name and port list as ../soc_system.v, so the top level is unchanged; the display
// build lists this file instead of ../soc_system.v. It wraps soc_system_display_core (the
// Platform Designer system made by display/soc_system_display.tcl from soc_system_core.qsys)
// and the video scan-out block (../../Common/scanout/scanout.vhd), which drives the former
// video outputs of soc_system: the top level connects them to HDMI_TX_D (23:16 red, 15:8 green,
// 7:0 blue), HDMI_TX_DE, HDMI_TX_HS and HDMI_TX_VS, and the video clock input to the 65 MHz
// pll_lcd output that also drives HDMI_TX_CLK.
//
// Clocks of the scan-out block: registers on clk_clk (FPGA_CLK1_50, the clock of the
// lightweight bridge side), read master on pll_lcd outclk0 (130 MHz, also the f2h_sdram0 port
// clock), pixels on the video clock input. Reset: reset_reset_n (the HPS-to-FPGA reset).
//
// Build-time options (Verilog macros, set by build.sh from DISPLAY_BPP and DISPLAY_BURST):
// SCANOUT_BPP 32 (XRGB8888, default) or 16 (RGB565), SCANOUT_BURST 1, 2, 4, 8 or 16 (default 16).
//
// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 MeLLo and contributors

module soc_system (
	input  wire          alt_vip_itc_0_clocked_video_vid_clk,
	output wire [31:0]   alt_vip_itc_0_clocked_video_vid_data,
	output wire          alt_vip_itc_0_clocked_video_underflow,
	output wire          alt_vip_itc_0_clocked_video_vid_datavalid,
	output wire          alt_vip_itc_0_clocked_video_vid_v_sync,
	output wire          alt_vip_itc_0_clocked_video_vid_h_sync,
	output wire          alt_vip_itc_0_clocked_video_vid_f,
	output wire          alt_vip_itc_0_clocked_video_vid_h,
	output wire          alt_vip_itc_0_clocked_video_vid_v,
	input  wire [1:0]    button_pio_export,
	input  wire          clk_clk,
	output wire          clk_100mhz_out_clk,
	output wire          clk_200mhz_out_clk,
	input  wire [3:0]    dipsw_pio_export,
	input  wire          hps_0_f2h_cold_reset_req_reset_n,
	input  wire          hps_0_f2h_debug_reset_req_reset_n,
	input  wire [27:0]   hps_0_f2h_stm_hw_events_stm_hwevents,
	input  wire          hps_0_f2h_warm_reset_req_reset_n,
	output wire          hps_0_h2f_reset_reset_n,
	output wire          hps_0_hps_io_hps_io_emac1_inst_TX_CLK,
	output wire          hps_0_hps_io_hps_io_emac1_inst_TXD0,
	output wire          hps_0_hps_io_hps_io_emac1_inst_TXD1,
	output wire          hps_0_hps_io_hps_io_emac1_inst_TXD2,
	output wire          hps_0_hps_io_hps_io_emac1_inst_TXD3,
	input  wire          hps_0_hps_io_hps_io_emac1_inst_RXD0,
	inout  wire          hps_0_hps_io_hps_io_emac1_inst_MDIO,
	output wire          hps_0_hps_io_hps_io_emac1_inst_MDC,
	input  wire          hps_0_hps_io_hps_io_emac1_inst_RX_CTL,
	output wire          hps_0_hps_io_hps_io_emac1_inst_TX_CTL,
	input  wire          hps_0_hps_io_hps_io_emac1_inst_RX_CLK,
	input  wire          hps_0_hps_io_hps_io_emac1_inst_RXD1,
	input  wire          hps_0_hps_io_hps_io_emac1_inst_RXD2,
	input  wire          hps_0_hps_io_hps_io_emac1_inst_RXD3,
	inout  wire          hps_0_hps_io_hps_io_sdio_inst_CMD,
	inout  wire          hps_0_hps_io_hps_io_sdio_inst_D0,
	inout  wire          hps_0_hps_io_hps_io_sdio_inst_D1,
	output wire          hps_0_hps_io_hps_io_sdio_inst_CLK,
	inout  wire          hps_0_hps_io_hps_io_sdio_inst_D2,
	inout  wire          hps_0_hps_io_hps_io_sdio_inst_D3,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D0,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D1,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D2,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D3,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D4,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D5,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D6,
	inout  wire          hps_0_hps_io_hps_io_usb1_inst_D7,
	input  wire          hps_0_hps_io_hps_io_usb1_inst_CLK,
	output wire          hps_0_hps_io_hps_io_usb1_inst_STP,
	input  wire          hps_0_hps_io_hps_io_usb1_inst_DIR,
	input  wire          hps_0_hps_io_hps_io_usb1_inst_NXT,
	output wire          hps_0_hps_io_hps_io_spim1_inst_CLK,
	output wire          hps_0_hps_io_hps_io_spim1_inst_MOSI,
	input  wire          hps_0_hps_io_hps_io_spim1_inst_MISO,
	output wire          hps_0_hps_io_hps_io_spim1_inst_SS0,
	input  wire          hps_0_hps_io_hps_io_uart0_inst_RX,
	output wire          hps_0_hps_io_hps_io_uart0_inst_TX,
	inout  wire          hps_0_hps_io_hps_io_i2c0_inst_SDA,
	inout  wire          hps_0_hps_io_hps_io_i2c0_inst_SCL,
	inout  wire          hps_0_hps_io_hps_io_i2c1_inst_SDA,
	inout  wire          hps_0_hps_io_hps_io_i2c1_inst_SCL,
	inout  wire          hps_0_hps_io_hps_io_gpio_inst_GPIO09,
	inout  wire          hps_0_hps_io_hps_io_gpio_inst_GPIO35,
	inout  wire          hps_0_hps_io_hps_io_gpio_inst_GPIO40,
	inout  wire          hps_0_hps_io_hps_io_gpio_inst_GPIO53,
	inout  wire          hps_0_hps_io_hps_io_gpio_inst_GPIO54,
	inout  wire          hps_0_hps_io_hps_io_gpio_inst_GPIO61,
	output wire          lcd_clk_clk,
	output wire [6:0]    led_pio_export,
	output wire [14:0]   memory_mem_a,
	output wire [2:0]    memory_mem_ba,
	output wire          memory_mem_ck,
	output wire          memory_mem_ck_n,
	output wire          memory_mem_cke,
	output wire          memory_mem_cs_n,
	output wire          memory_mem_ras_n,
	output wire          memory_mem_cas_n,
	output wire          memory_mem_we_n,
	output wire          memory_mem_reset_n,
	inout  wire [31:0]   memory_mem_dq,
	inout  wire [3:0]    memory_mem_dqs,
	inout  wire [3:0]    memory_mem_dqs_n,
	output wire          memory_mem_odt,
	output wire [3:0]    memory_mem_dm,
	input  wire          memory_oct_rzqin,
	output wire [31:0]   mk_io_hm2_dataout,
	output wire [13:0]   mk_io_hm2_address,
	output wire          mk_io_hm2_read,
	output wire          mk_io_hm2_chipsel,
	input  wire [31:0]   mk_io_hm2_datain,
	output wire          mk_io_hm2_write,
	input  wire          mk_io_hm2_int_in,
	input  wire          reset_reset_n
);

`ifdef SCANOUT_BPP
	localparam BPP = `SCANOUT_BPP;
`else
	localparam BPP = 32;
`endif
`ifdef SCANOUT_BURST
	localparam BURST_LEN = `SCANOUT_BURST;
`else
	localparam BURST_LEN = 16;
`endif

	wire          sdram_clk;

	wire [7:0]    axi_arid;
	wire [31:0]   axi_araddr;
	wire [3:0]    axi_arlen;
	wire [2:0]    axi_arsize;
	wire [1:0]    axi_arburst;
	wire [1:0]    axi_arlock;
	wire [3:0]    axi_arcache;
	wire [2:0]    axi_arprot;
	wire          axi_arvalid;
	wire          axi_arready;
	wire [7:0]    axi_rid;
	wire [127:0]  axi_rdata;
	wire [1:0]    axi_rresp;
	wire          axi_rlast;
	wire          axi_rvalid;
	wire          axi_rready;
	wire [7:0]    axi_awid;
	wire [31:0]   axi_awaddr;
	wire [3:0]    axi_awlen;
	wire [2:0]    axi_awsize;
	wire [1:0]    axi_awburst;
	wire [1:0]    axi_awlock;
	wire [3:0]    axi_awcache;
	wire [2:0]    axi_awprot;
	wire          axi_awvalid;
	wire          axi_awready;
	wire [7:0]    axi_wid;
	wire [127:0]  axi_wdata;
	wire [15:0]   axi_wstrb;
	wire          axi_wlast;
	wire          axi_wvalid;
	wire          axi_wready;
	wire [7:0]    axi_bid;
	wire [1:0]    axi_bresp;
	wire          axi_bvalid;
	wire          axi_bready;

	wire [4:0]    csr_address;
	wire          csr_read;
	wire          csr_write;
	wire [31:0]   csr_writedata;
	wire [3:0]    csr_byteenable;
	wire [31:0]   csr_readdata;
	wire          csr_readdatavalid;
	wire          csr_waitrequest;

	wire [7:0]    vid_r;
	wire [7:0]    vid_g;
	wire [7:0]    vid_b;

	assign alt_vip_itc_0_clocked_video_vid_data = {8'h00, vid_r, vid_g, vid_b};
	assign alt_vip_itc_0_clocked_video_underflow = 1'b0;
	assign alt_vip_itc_0_clocked_video_vid_f = 1'b0;
	assign alt_vip_itc_0_clocked_video_vid_h = 1'b0;
	assign alt_vip_itc_0_clocked_video_vid_v = 1'b0;

	soc_system_display_core core (
		.button_pio_export                        (button_pio_export),
		.clk_clk                                  (clk_clk),
		.clk_100mhz_out_clk                       (clk_100mhz_out_clk),
		.clk_200mhz_out_clk                       (clk_200mhz_out_clk),
		.dipsw_pio_export                         (dipsw_pio_export),
		.hps_0_f2h_cold_reset_req_reset_n         (hps_0_f2h_cold_reset_req_reset_n),
		.hps_0_f2h_debug_reset_req_reset_n        (hps_0_f2h_debug_reset_req_reset_n),
		.hps_0_f2h_stm_hw_events_stm_hwevents     (hps_0_f2h_stm_hw_events_stm_hwevents),
		.hps_0_f2h_warm_reset_req_reset_n         (hps_0_f2h_warm_reset_req_reset_n),
		.hps_0_h2f_reset_reset_n                  (hps_0_h2f_reset_reset_n),
		.hps_0_hps_io_hps_io_emac1_inst_TX_CLK    (hps_0_hps_io_hps_io_emac1_inst_TX_CLK),
		.hps_0_hps_io_hps_io_emac1_inst_TXD0      (hps_0_hps_io_hps_io_emac1_inst_TXD0),
		.hps_0_hps_io_hps_io_emac1_inst_TXD1      (hps_0_hps_io_hps_io_emac1_inst_TXD1),
		.hps_0_hps_io_hps_io_emac1_inst_TXD2      (hps_0_hps_io_hps_io_emac1_inst_TXD2),
		.hps_0_hps_io_hps_io_emac1_inst_TXD3      (hps_0_hps_io_hps_io_emac1_inst_TXD3),
		.hps_0_hps_io_hps_io_emac1_inst_RXD0      (hps_0_hps_io_hps_io_emac1_inst_RXD0),
		.hps_0_hps_io_hps_io_emac1_inst_MDIO      (hps_0_hps_io_hps_io_emac1_inst_MDIO),
		.hps_0_hps_io_hps_io_emac1_inst_MDC       (hps_0_hps_io_hps_io_emac1_inst_MDC),
		.hps_0_hps_io_hps_io_emac1_inst_RX_CTL    (hps_0_hps_io_hps_io_emac1_inst_RX_CTL),
		.hps_0_hps_io_hps_io_emac1_inst_TX_CTL    (hps_0_hps_io_hps_io_emac1_inst_TX_CTL),
		.hps_0_hps_io_hps_io_emac1_inst_RX_CLK    (hps_0_hps_io_hps_io_emac1_inst_RX_CLK),
		.hps_0_hps_io_hps_io_emac1_inst_RXD1      (hps_0_hps_io_hps_io_emac1_inst_RXD1),
		.hps_0_hps_io_hps_io_emac1_inst_RXD2      (hps_0_hps_io_hps_io_emac1_inst_RXD2),
		.hps_0_hps_io_hps_io_emac1_inst_RXD3      (hps_0_hps_io_hps_io_emac1_inst_RXD3),
		.hps_0_hps_io_hps_io_sdio_inst_CMD        (hps_0_hps_io_hps_io_sdio_inst_CMD),
		.hps_0_hps_io_hps_io_sdio_inst_D0         (hps_0_hps_io_hps_io_sdio_inst_D0),
		.hps_0_hps_io_hps_io_sdio_inst_D1         (hps_0_hps_io_hps_io_sdio_inst_D1),
		.hps_0_hps_io_hps_io_sdio_inst_CLK        (hps_0_hps_io_hps_io_sdio_inst_CLK),
		.hps_0_hps_io_hps_io_sdio_inst_D2         (hps_0_hps_io_hps_io_sdio_inst_D2),
		.hps_0_hps_io_hps_io_sdio_inst_D3         (hps_0_hps_io_hps_io_sdio_inst_D3),
		.hps_0_hps_io_hps_io_usb1_inst_D0         (hps_0_hps_io_hps_io_usb1_inst_D0),
		.hps_0_hps_io_hps_io_usb1_inst_D1         (hps_0_hps_io_hps_io_usb1_inst_D1),
		.hps_0_hps_io_hps_io_usb1_inst_D2         (hps_0_hps_io_hps_io_usb1_inst_D2),
		.hps_0_hps_io_hps_io_usb1_inst_D3         (hps_0_hps_io_hps_io_usb1_inst_D3),
		.hps_0_hps_io_hps_io_usb1_inst_D4         (hps_0_hps_io_hps_io_usb1_inst_D4),
		.hps_0_hps_io_hps_io_usb1_inst_D5         (hps_0_hps_io_hps_io_usb1_inst_D5),
		.hps_0_hps_io_hps_io_usb1_inst_D6         (hps_0_hps_io_hps_io_usb1_inst_D6),
		.hps_0_hps_io_hps_io_usb1_inst_D7         (hps_0_hps_io_hps_io_usb1_inst_D7),
		.hps_0_hps_io_hps_io_usb1_inst_CLK        (hps_0_hps_io_hps_io_usb1_inst_CLK),
		.hps_0_hps_io_hps_io_usb1_inst_STP        (hps_0_hps_io_hps_io_usb1_inst_STP),
		.hps_0_hps_io_hps_io_usb1_inst_DIR        (hps_0_hps_io_hps_io_usb1_inst_DIR),
		.hps_0_hps_io_hps_io_usb1_inst_NXT        (hps_0_hps_io_hps_io_usb1_inst_NXT),
		.hps_0_hps_io_hps_io_spim1_inst_CLK       (hps_0_hps_io_hps_io_spim1_inst_CLK),
		.hps_0_hps_io_hps_io_spim1_inst_MOSI      (hps_0_hps_io_hps_io_spim1_inst_MOSI),
		.hps_0_hps_io_hps_io_spim1_inst_MISO      (hps_0_hps_io_hps_io_spim1_inst_MISO),
		.hps_0_hps_io_hps_io_spim1_inst_SS0       (hps_0_hps_io_hps_io_spim1_inst_SS0),
		.hps_0_hps_io_hps_io_uart0_inst_RX        (hps_0_hps_io_hps_io_uart0_inst_RX),
		.hps_0_hps_io_hps_io_uart0_inst_TX        (hps_0_hps_io_hps_io_uart0_inst_TX),
		.hps_0_hps_io_hps_io_i2c0_inst_SDA        (hps_0_hps_io_hps_io_i2c0_inst_SDA),
		.hps_0_hps_io_hps_io_i2c0_inst_SCL        (hps_0_hps_io_hps_io_i2c0_inst_SCL),
		.hps_0_hps_io_hps_io_i2c1_inst_SDA        (hps_0_hps_io_hps_io_i2c1_inst_SDA),
		.hps_0_hps_io_hps_io_i2c1_inst_SCL        (hps_0_hps_io_hps_io_i2c1_inst_SCL),
		.hps_0_hps_io_hps_io_gpio_inst_GPIO09     (hps_0_hps_io_hps_io_gpio_inst_GPIO09),
		.hps_0_hps_io_hps_io_gpio_inst_GPIO35     (hps_0_hps_io_hps_io_gpio_inst_GPIO35),
		.hps_0_hps_io_hps_io_gpio_inst_GPIO40     (hps_0_hps_io_hps_io_gpio_inst_GPIO40),
		.hps_0_hps_io_hps_io_gpio_inst_GPIO53     (hps_0_hps_io_hps_io_gpio_inst_GPIO53),
		.hps_0_hps_io_hps_io_gpio_inst_GPIO54     (hps_0_hps_io_hps_io_gpio_inst_GPIO54),
		.hps_0_hps_io_hps_io_gpio_inst_GPIO61     (hps_0_hps_io_hps_io_gpio_inst_GPIO61),
		.lcd_clk_clk                              (lcd_clk_clk),
		.led_pio_export                           (led_pio_export),
		.memory_mem_a                             (memory_mem_a),
		.memory_mem_ba                            (memory_mem_ba),
		.memory_mem_ck                            (memory_mem_ck),
		.memory_mem_ck_n                          (memory_mem_ck_n),
		.memory_mem_cke                           (memory_mem_cke),
		.memory_mem_cs_n                          (memory_mem_cs_n),
		.memory_mem_ras_n                         (memory_mem_ras_n),
		.memory_mem_cas_n                         (memory_mem_cas_n),
		.memory_mem_we_n                          (memory_mem_we_n),
		.memory_mem_reset_n                       (memory_mem_reset_n),
		.memory_mem_dq                            (memory_mem_dq),
		.memory_mem_dqs                           (memory_mem_dqs),
		.memory_mem_dqs_n                         (memory_mem_dqs_n),
		.memory_mem_odt                           (memory_mem_odt),
		.memory_mem_dm                            (memory_mem_dm),
		.memory_oct_rzqin                         (memory_oct_rzqin),
		.mk_io_hm2_dataout                        (mk_io_hm2_dataout),
		.mk_io_hm2_address                        (mk_io_hm2_address),
		.mk_io_hm2_read                           (mk_io_hm2_read),
		.mk_io_hm2_chipsel                        (mk_io_hm2_chipsel),
		.mk_io_hm2_datain                         (mk_io_hm2_datain),
		.mk_io_hm2_write                          (mk_io_hm2_write),
		.mk_io_hm2_int_in                         (mk_io_hm2_int_in),
		.reset_reset_n                            (reset_reset_n),

		// display additions (display/soc_system_display.tcl)
		.sdram_clk_clk                            (sdram_clk),
		.f2h_sdram0_clock_clk                     (sdram_clk),
		.f2h_sdram0_data_araddr                   (axi_araddr),
		.f2h_sdram0_data_arlen                    (axi_arlen),
		.f2h_sdram0_data_arid                     (axi_arid),
		.f2h_sdram0_data_arsize                   (axi_arsize),
		.f2h_sdram0_data_arburst                  (axi_arburst),
		.f2h_sdram0_data_arlock                   (axi_arlock),
		.f2h_sdram0_data_arprot                   (axi_arprot),
		.f2h_sdram0_data_arvalid                  (axi_arvalid),
		.f2h_sdram0_data_arcache                  (axi_arcache),
		.f2h_sdram0_data_arready                  (axi_arready),
		.f2h_sdram0_data_rdata                    (axi_rdata),
		.f2h_sdram0_data_rresp                    (axi_rresp),
		.f2h_sdram0_data_rlast                    (axi_rlast),
		.f2h_sdram0_data_rid                      (axi_rid),
		.f2h_sdram0_data_rvalid                   (axi_rvalid),
		.f2h_sdram0_data_rready                   (axi_rready),
		.f2h_sdram0_data_awaddr                   (axi_awaddr),
		.f2h_sdram0_data_awlen                    (axi_awlen),
		.f2h_sdram0_data_awid                     (axi_awid),
		.f2h_sdram0_data_awsize                   (axi_awsize),
		.f2h_sdram0_data_awburst                  (axi_awburst),
		.f2h_sdram0_data_awlock                   (axi_awlock),
		.f2h_sdram0_data_awprot                   (axi_awprot),
		.f2h_sdram0_data_awvalid                  (axi_awvalid),
		.f2h_sdram0_data_awcache                  (axi_awcache),
		.f2h_sdram0_data_awready                  (axi_awready),
		.f2h_sdram0_data_wdata                    (axi_wdata),
		.f2h_sdram0_data_wstrb                    (axi_wstrb),
		.f2h_sdram0_data_wlast                    (axi_wlast),
		.f2h_sdram0_data_wvalid                   (axi_wvalid),
		.f2h_sdram0_data_wid                      (axi_wid),
		.f2h_sdram0_data_wready                   (axi_wready),
		.f2h_sdram0_data_bresp                    (axi_bresp),
		.f2h_sdram0_data_bid                      (axi_bid),
		.f2h_sdram0_data_bvalid                   (axi_bvalid),
		.f2h_sdram0_data_bready                   (axi_bready),
		.display_csr_address                      (csr_address),
		.display_csr_read                         (csr_read),
		.display_csr_write                        (csr_write),
		.display_csr_writedata                    (csr_writedata),
		.display_csr_byteenable                   (csr_byteenable),
		.display_csr_readdata                     (csr_readdata),
		.display_csr_readdatavalid                (csr_readdatavalid),
		.display_csr_waitrequest                  (csr_waitrequest),
		.display_csr_burstcount                   (),
		.display_csr_debugaccess                  ()
	);

	scanout #(
		.BPP             (BPP),
		.BURST_LEN       (BURST_LEN),
		.MAX_OUTSTANDING (4),
		.FIFO_ADDR_BITS  (9),
		.AXI_ID          (0)
	) u_scanout (
		.reset_n           (reset_reset_n),
		.csr_clk           (clk_clk),
		.csr_address       (csr_address),
		.csr_read          (csr_read),
		.csr_write         (csr_write),
		.csr_writedata     (csr_writedata),
		.csr_byteenable    (csr_byteenable),
		.csr_readdata      (csr_readdata),
		.csr_readdatavalid (csr_readdatavalid),
		.csr_waitrequest   (csr_waitrequest),
		.mem_clk           (sdram_clk),
		.axi_arid          (axi_arid),
		.axi_araddr        (axi_araddr),
		.axi_arlen         (axi_arlen),
		.axi_arsize        (axi_arsize),
		.axi_arburst       (axi_arburst),
		.axi_arlock        (axi_arlock),
		.axi_arcache       (axi_arcache),
		.axi_arprot        (axi_arprot),
		.axi_arvalid       (axi_arvalid),
		.axi_arready       (axi_arready),
		.axi_rid           (axi_rid),
		.axi_rdata         (axi_rdata),
		.axi_rresp         (axi_rresp),
		.axi_rlast         (axi_rlast),
		.axi_rvalid        (axi_rvalid),
		.axi_rready        (axi_rready),
		.axi_awid          (axi_awid),
		.axi_awaddr        (axi_awaddr),
		.axi_awlen         (axi_awlen),
		.axi_awsize        (axi_awsize),
		.axi_awburst       (axi_awburst),
		.axi_awlock        (axi_awlock),
		.axi_awcache       (axi_awcache),
		.axi_awprot        (axi_awprot),
		.axi_awvalid       (axi_awvalid),
		.axi_awready       (axi_awready),
		.axi_wid           (axi_wid),
		.axi_wdata         (axi_wdata),
		.axi_wstrb         (axi_wstrb),
		.axi_wlast         (axi_wlast),
		.axi_wvalid        (axi_wvalid),
		.axi_wready        (axi_wready),
		.axi_bid           (axi_bid),
		.axi_bresp         (axi_bresp),
		.axi_bvalid        (axi_bvalid),
		.axi_bready        (axi_bready),
		.pix_clk           (alt_vip_itc_0_clocked_video_vid_clk),
		.vid_r             (vid_r),
		.vid_g             (vid_g),
		.vid_b             (vid_b),
		.vid_de            (alt_vip_itc_0_clocked_video_vid_datavalid),
		.vid_hs            (alt_vip_itc_0_clocked_video_vid_h_sync),
		.vid_vs            (alt_vip_itc_0_clocked_video_vid_v_sync)
	);

endmodule
