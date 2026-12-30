-- SPDX-License-Identifier: GPL-2.0-or-later
--
-- Copyright (C) 2026 MeLLo and contributors
--
-- This program is free software; you can redistribute it and/or modify it under the terms of
-- the GNU General Public License as published by the Free Software Foundation; either version 2
-- of the License, or (at your option) any later version. This program is distributed in the
-- hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
-- MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See LICENSES/GPL-2.0.txt.
--
-- Top level of the DE10-Nano HostMot2 design (Machinekit DB25 daughterboard pinout).
--
-- Written for this repository from the pin assignments of DE10_Nano_SoC_FB_DB25.qsf, the
-- soc_system component (soc_system_pkg.vhd, Platform Designer), the HostMot2_cfg entity
-- (hostmot2_cfg*.vhd.in) and the component declarations of HW/cv-ip/cv_ip_pkg.vhd. It replaces
-- the earlier top level that was based on a Terasic reference design; entity name and ports are
-- unchanged so the project files need no change.
--
-- Contents:
--   - soc_system: HPS (DDR3, Ethernet, SD, USB, UART, I2C, SPI, GPIO), the hm2reg bridge to
--     HostMot2, the 133.33 MHz HostMot2 clock, LED/switch/key PIOs, the 65 MHz HDMI
--     pixel clock. The video outputs of the soc_system wrapper are held low (no framebuffer since the
--     Quartus 25.1 port, see README.md).
--   - HostMot2 on the two 40-pin GPIO headers: 68 I/O (four DB25 headers of 17 pins) and four
--     status LEDs. Interrupt request also on ARDUINO_IO(15).
--   - sserial_clk: the 100 MHz clock of the smart-serial processors (HostMot2 clkmed) from an FPGA
--     PLL on FPGA_CLK1_50, held off until the PLL is locked.
--   - LTC2308 ADC: the own block soc_adc_ltc2308 (HW/QuartusProjects/Common) on the hm2reg bus,
--     register page SOCADCAddr (bus bytes 0x0300-0x03FF: control 0x0300, data 0x0304), read by
--     the LinuxCNC hm2_soc_ol driver with adc=1. It runs on FPGA_CLK1_50, the clock of the
--     hm2reg bridge, so the bus strobes and the address are synchronous to it. On reads of its
--     page the bridge gets the block's data instead of HostMot2's. A layout lists the block in
--     its IDROM (NANOADC, gtag 132) only if it is an *_ADC layout; the block is built in all.
--   - HPS reset requests from an In-System Sources and Probes instance (JTAG), stretched by
--     edge detectors; debounced KEY inputs; LED(0) blinks at 1 Hz while the HPS-to-FPGA reset
--     is released; LED(7..1) are the soc_system LED PIO.
--   - HDMI: no transmitter register setup (the I2C setup block was removed). HDMI_I2C_SCL and
--     HDMI_I2C_SDA are released (high impedance), so the transmitter keeps its power-on state;
--     the audio pins are not driven and HDMI_TX_INT is not used.
--
-- Clocks: FPGA_CLK1_50 feeds soc_system (the hm2reg bridge and the HPS bridges), the ADC block
-- and, as clk50, the fabric logic (HostMot2 clklow, debounce, reset logic, LED blinker), so the
-- bridge and HostMot2 share one clock. HostMot2 clkmed is derived from it (sserial_clk). FPGA_CLK2_50 and FPGA_CLK3_50 are not used.

library ieee;
use ieee.std_logic_1164.all;

use work.soc_pkg.all;
use work.cv_ip_pkg.all;

entity DE10_Nano_SoC_FB_DB25 is
    port (
        -- 50 MHz oscillators
        FPGA_CLK1_50     : in    std_logic;
        FPGA_CLK2_50     : in    std_logic;
        FPGA_CLK3_50     : in    std_logic;

        -- user keys, slide switches, LEDs
        KEY              : in    std_logic_vector(1 downto 0);
        SW               : in    std_logic_vector(3 downto 0);
        LED              : out   std_logic_vector(7 downto 0);

        -- 40-pin expansion headers JP1/JP7 (DB25 daughterboard)
        GPIO_0           : inout std_logic_vector(35 downto 0);
        GPIO_1           : inout std_logic_vector(35 downto 0);

        -- Arduino header
        ARDUINO_IO       : inout std_logic_vector(15 downto 0);
        ARDUINO_RESET_N  : inout std_logic;

        -- LTC2308 ADC (soc_adc_ltc2308)
        ADC_CONVST       : out   std_logic;
        ADC_SCK          : out   std_logic;
        ADC_SDI          : out   std_logic;
        ADC_SDO          : in    std_logic;

        -- HDMI transmitter
        HDMI_I2C_SCL     : inout std_logic;
        HDMI_I2C_SDA     : inout std_logic;
        HDMI_I2S         : inout std_logic;
        HDMI_LRCLK       : inout std_logic;
        HDMI_MCLK        : inout std_logic;
        HDMI_SCLK        : inout std_logic;
        HDMI_TX_CLK      : out   std_logic;
        HDMI_TX_D        : out   std_logic_vector(23 downto 0);
        HDMI_TX_DE       : out   std_logic;
        HDMI_TX_HS       : out   std_logic;
        HDMI_TX_INT      : in    std_logic;
        HDMI_TX_VS       : out   std_logic;

        -- HPS DDR3
        HPS_DDR3_ADDR    : out   std_logic_vector(14 downto 0);
        HPS_DDR3_BA      : out   std_logic_vector(2 downto 0);
        HPS_DDR3_CAS_N   : out   std_logic;
        HPS_DDR3_CKE     : out   std_logic;
        HPS_DDR3_CK_N    : out   std_logic;
        HPS_DDR3_CK_P    : out   std_logic;
        HPS_DDR3_CS_N    : out   std_logic;
        HPS_DDR3_DM      : out   std_logic_vector(3 downto 0);
        HPS_DDR3_DQ      : inout std_logic_vector(31 downto 0);
        HPS_DDR3_DQS_N   : inout std_logic_vector(3 downto 0);
        HPS_DDR3_DQS_P   : inout std_logic_vector(3 downto 0);
        HPS_DDR3_ODT     : out   std_logic;
        HPS_DDR3_RAS_N   : out   std_logic;
        HPS_DDR3_RESET_N : out   std_logic;
        HPS_DDR3_RZQ     : in    std_logic;
        HPS_DDR3_WE_N    : out   std_logic;

        -- HPS Ethernet (EMAC1, RGMII)
        HPS_ENET_GTX_CLK : out   std_logic;
        HPS_ENET_INT_N   : inout std_logic;
        HPS_ENET_MDC     : out   std_logic;
        HPS_ENET_MDIO    : inout std_logic;
        HPS_ENET_RX_CLK  : in    std_logic;
        HPS_ENET_RX_DATA : in    std_logic_vector(3 downto 0);
        HPS_ENET_RX_DV   : in    std_logic;
        HPS_ENET_TX_DATA : out   std_logic_vector(3 downto 0);
        HPS_ENET_TX_EN   : out   std_logic;

        -- HPS SD card
        HPS_SD_CLK       : out   std_logic;
        HPS_SD_CMD       : inout std_logic;
        HPS_SD_DATA      : inout std_logic_vector(3 downto 0);

        -- HPS USB (ULPI)
        HPS_CONV_USB_N   : inout std_logic;
        HPS_USB_CLKOUT   : in    std_logic;
        HPS_USB_DATA     : inout std_logic_vector(7 downto 0);
        HPS_USB_DIR      : in    std_logic;
        HPS_USB_NXT      : in    std_logic;
        HPS_USB_STP      : out   std_logic;

        -- HPS SPI master, UART, I2C, GPIO
        HPS_SPIM_CLK     : out   std_logic;
        HPS_SPIM_MISO    : in    std_logic;
        HPS_SPIM_MOSI    : out   std_logic;
        HPS_SPIM_SS      : inout std_logic;
        HPS_UART_RX      : in    std_logic;
        HPS_UART_TX      : out   std_logic;
        HPS_I2C0_SCLK    : inout std_logic;
        HPS_I2C0_SDAT    : inout std_logic;
        HPS_I2C1_SCLK    : inout std_logic;
        HPS_I2C1_SDAT    : inout std_logic;
        HPS_GSENSOR_INT  : inout std_logic;
        HPS_KEY          : inout std_logic;
        HPS_LED          : inout std_logic;
        HPS_LTC_GPIO     : inout std_logic
    );
end entity DE10_Nano_SoC_FB_DB25;

architecture rtl of DE10_Nano_SoC_FB_DB25 is

    -- Register page of the ADC block: hm2 word address bits 13..6 (bus byte address bits 15..8).
    -- Keep this exact form: the hm2-layout tool of the LinuxCNC fork reads the page from this
    -- declaration for the NANOADC IDROM entry. Must not be a HostMot2 page of any layout.
    constant SOCADCAddr   : std_logic_vector(7 downto 0) := x"03";

    -- fabric clock and the reset released by the HPS
    signal clk50          : std_logic;
    signal fabric_rst_n   : std_logic;

    -- soc_system PIOs and trace events
    signal pio_leds       : std_logic_vector(6 downto 0);
    signal keys_clean     : std_logic_vector(1 downto 0);
    signal trace_events   : std_logic_vector(27 downto 0);

    -- HPS reset requests: JTAG source bits (0 cold, 1 warm, 2 debug), stretched pulses
    signal rst_req_src    : std_logic_vector(2 downto 0);
    signal cold_rst_pulse : std_logic;
    signal warm_rst_pulse : std_logic;
    signal dbg_rst_pulse  : std_logic;
    signal cold_rst_req_n : std_logic;
    signal warm_rst_req_n : std_logic;
    signal dbg_rst_req_n  : std_logic;

    -- hm2reg bridge <-> HostMot2 (32-bit words, 14-bit word address)
    signal hm2_addr       : std_logic_vector(13 downto 0);
    signal hm2_to_core    : std_logic_vector(31 downto 0);
    signal hm2_from_core  : std_logic_vector(31 downto 0);
    signal hm2_rd         : std_logic;
    signal hm2_wr         : std_logic;
    signal hm2_irq        : std_logic;
    signal hm2_clk100     : std_logic;                      -- clkmed, from sserial_clk
    signal hm2_clk200     : std_logic;
    signal hm2_obus       : std_logic_vector(31 downto 0);  -- HostMot2 read data

    -- ADC block read data and page select
    signal adc_dout       : std_logic_vector(31 downto 0);
    signal adc_sel        : std_logic;

    -- HDMI pixel clock and video port of soc_system (held low by soc_system.v)
    signal pixel_clk      : std_logic;
    signal video_data     : std_logic_vector(31 downto 0);

    -- 1 Hz heartbeat on LED(0): toggle every half second of clk50
    constant HALF_SECOND  : natural := 25_000_000;
    signal beat_count     : natural range 0 to HALF_SECOND - 1;
    signal beat           : std_logic;

    component sserial_clk is    -- sserial_clk.v
        port (
            clk50  : in  std_logic;
            clk100 : out std_logic
        );
    end component sserial_clk;

begin

    clk50 <= FPGA_CLK1_50;

    LED(7 downto 1) <= pio_leds;
    LED(0)          <= beat;

    ARDUINO_IO(15)  <= hm2_irq;

    -- bus read data: the ADC block on its page, HostMot2 everywhere else
    hm2_from_core   <= adc_dout when adc_sel = '1' else hm2_obus;

    HDMI_TX_CLK     <= pixel_clk;
    HDMI_TX_D       <= video_data(23 downto 0);

    -- HDMI transmitter I2C bus released: nothing configures the transmitter
    HDMI_I2C_SCL    <= 'Z';
    HDMI_I2C_SDA    <= 'Z';

    -- STM hardware events: [13:10] switches, [9:2] LEDs (bit 9 has no LED PIO bit), [1:0] keys
    trace_events    <= std_logic_vector'(27 downto 14 => '0') & SW & '0' & pio_leds & keys_clean;

    cold_rst_req_n  <= not cold_rst_pulse;
    warm_rst_req_n  <= not warm_rst_pulse;
    dbg_rst_req_n   <= not dbg_rst_pulse;

    ---------------------------------------------------------------------------------------------
    -- HPS and Platform Designer system
    ---------------------------------------------------------------------------------------------
    -- Instance label u0: the HPS SDRAM assignments in the qsf name the hierarchy u0|core|hps_0|...
    u0 : soc_system
        port map (
            clk_clk                                   => FPGA_CLK1_50,
            reset_reset_n                             => fabric_rst_n,

            memory_mem_a                              => HPS_DDR3_ADDR,
            memory_mem_ba                             => HPS_DDR3_BA,
            memory_mem_ck                             => HPS_DDR3_CK_P,
            memory_mem_ck_n                           => HPS_DDR3_CK_N,
            memory_mem_cke                            => HPS_DDR3_CKE,
            memory_mem_cs_n                           => HPS_DDR3_CS_N,
            memory_mem_ras_n                          => HPS_DDR3_RAS_N,
            memory_mem_cas_n                          => HPS_DDR3_CAS_N,
            memory_mem_we_n                           => HPS_DDR3_WE_N,
            memory_mem_reset_n                        => HPS_DDR3_RESET_N,
            memory_mem_dq                             => HPS_DDR3_DQ,
            memory_mem_dqs                            => HPS_DDR3_DQS_P,
            memory_mem_dqs_n                          => HPS_DDR3_DQS_N,
            memory_mem_odt                            => HPS_DDR3_ODT,
            memory_mem_dm                             => HPS_DDR3_DM,
            memory_oct_rzqin                          => HPS_DDR3_RZQ,

            hps_0_hps_io_hps_io_emac1_inst_TX_CLK     => HPS_ENET_GTX_CLK,
            hps_0_hps_io_hps_io_emac1_inst_TX_CTL     => HPS_ENET_TX_EN,
            hps_0_hps_io_hps_io_emac1_inst_TXD0       => HPS_ENET_TX_DATA(0),
            hps_0_hps_io_hps_io_emac1_inst_TXD1       => HPS_ENET_TX_DATA(1),
            hps_0_hps_io_hps_io_emac1_inst_TXD2       => HPS_ENET_TX_DATA(2),
            hps_0_hps_io_hps_io_emac1_inst_TXD3       => HPS_ENET_TX_DATA(3),
            hps_0_hps_io_hps_io_emac1_inst_RX_CLK     => HPS_ENET_RX_CLK,
            hps_0_hps_io_hps_io_emac1_inst_RX_CTL     => HPS_ENET_RX_DV,
            hps_0_hps_io_hps_io_emac1_inst_RXD0       => HPS_ENET_RX_DATA(0),
            hps_0_hps_io_hps_io_emac1_inst_RXD1       => HPS_ENET_RX_DATA(1),
            hps_0_hps_io_hps_io_emac1_inst_RXD2       => HPS_ENET_RX_DATA(2),
            hps_0_hps_io_hps_io_emac1_inst_RXD3       => HPS_ENET_RX_DATA(3),
            hps_0_hps_io_hps_io_emac1_inst_MDC        => HPS_ENET_MDC,
            hps_0_hps_io_hps_io_emac1_inst_MDIO       => HPS_ENET_MDIO,

            hps_0_hps_io_hps_io_sdio_inst_CLK         => HPS_SD_CLK,
            hps_0_hps_io_hps_io_sdio_inst_CMD         => HPS_SD_CMD,
            hps_0_hps_io_hps_io_sdio_inst_D0          => HPS_SD_DATA(0),
            hps_0_hps_io_hps_io_sdio_inst_D1          => HPS_SD_DATA(1),
            hps_0_hps_io_hps_io_sdio_inst_D2          => HPS_SD_DATA(2),
            hps_0_hps_io_hps_io_sdio_inst_D3          => HPS_SD_DATA(3),

            hps_0_hps_io_hps_io_usb1_inst_CLK         => HPS_USB_CLKOUT,
            hps_0_hps_io_hps_io_usb1_inst_DIR         => HPS_USB_DIR,
            hps_0_hps_io_hps_io_usb1_inst_NXT         => HPS_USB_NXT,
            hps_0_hps_io_hps_io_usb1_inst_STP         => HPS_USB_STP,
            hps_0_hps_io_hps_io_usb1_inst_D0          => HPS_USB_DATA(0),
            hps_0_hps_io_hps_io_usb1_inst_D1          => HPS_USB_DATA(1),
            hps_0_hps_io_hps_io_usb1_inst_D2          => HPS_USB_DATA(2),
            hps_0_hps_io_hps_io_usb1_inst_D3          => HPS_USB_DATA(3),
            hps_0_hps_io_hps_io_usb1_inst_D4          => HPS_USB_DATA(4),
            hps_0_hps_io_hps_io_usb1_inst_D5          => HPS_USB_DATA(5),
            hps_0_hps_io_hps_io_usb1_inst_D6          => HPS_USB_DATA(6),
            hps_0_hps_io_hps_io_usb1_inst_D7          => HPS_USB_DATA(7),

            hps_0_hps_io_hps_io_spim1_inst_CLK        => HPS_SPIM_CLK,
            hps_0_hps_io_hps_io_spim1_inst_MOSI       => HPS_SPIM_MOSI,
            hps_0_hps_io_hps_io_spim1_inst_MISO       => HPS_SPIM_MISO,
            hps_0_hps_io_hps_io_spim1_inst_SS0        => HPS_SPIM_SS,

            hps_0_hps_io_hps_io_uart0_inst_RX         => HPS_UART_RX,
            hps_0_hps_io_hps_io_uart0_inst_TX         => HPS_UART_TX,

            hps_0_hps_io_hps_io_i2c0_inst_SCL         => HPS_I2C0_SCLK,
            hps_0_hps_io_hps_io_i2c0_inst_SDA         => HPS_I2C0_SDAT,
            hps_0_hps_io_hps_io_i2c1_inst_SCL         => HPS_I2C1_SCLK,
            hps_0_hps_io_hps_io_i2c1_inst_SDA         => HPS_I2C1_SDAT,

            hps_0_hps_io_hps_io_gpio_inst_GPIO09      => HPS_CONV_USB_N,
            hps_0_hps_io_hps_io_gpio_inst_GPIO35      => HPS_ENET_INT_N,
            hps_0_hps_io_hps_io_gpio_inst_GPIO40      => HPS_LTC_GPIO,
            hps_0_hps_io_hps_io_gpio_inst_GPIO53      => HPS_LED,
            hps_0_hps_io_hps_io_gpio_inst_GPIO54      => HPS_KEY,
            hps_0_hps_io_hps_io_gpio_inst_GPIO61      => HPS_GSENSOR_INT,

            hps_0_h2f_reset_reset_n                   => fabric_rst_n,
            hps_0_f2h_cold_reset_req_reset_n          => cold_rst_req_n,
            hps_0_f2h_warm_reset_req_reset_n          => warm_rst_req_n,
            hps_0_f2h_debug_reset_req_reset_n         => dbg_rst_req_n,
            hps_0_f2h_stm_hw_events_stm_hwevents      => trace_events,

            led_pio_export                            => pio_leds,
            dipsw_pio_export                          => SW,
            button_pio_export                         => keys_clean,

            mk_io_hm2_address                         => hm2_addr,
            mk_io_hm2_dataout                         => hm2_to_core,
            mk_io_hm2_datain                          => hm2_from_core,
            mk_io_hm2_read                            => hm2_rd,
            mk_io_hm2_write                           => hm2_wr,
            mk_io_hm2_chipsel                         => open,
            mk_io_hm2_int_in                          => hm2_irq,
            clk_100mhz_out_clk                        => open,
            clk_200mhz_out_clk                        => hm2_clk200,

            lcd_clk_clk                               => pixel_clk,
            alt_vip_itc_0_clocked_video_vid_clk       => pixel_clk,
            alt_vip_itc_0_clocked_video_vid_data      => video_data,
            alt_vip_itc_0_clocked_video_vid_datavalid => HDMI_TX_DE,
            alt_vip_itc_0_clocked_video_vid_h_sync    => HDMI_TX_HS,
            alt_vip_itc_0_clocked_video_vid_v_sync    => HDMI_TX_VS,
            alt_vip_itc_0_clocked_video_underflow     => open,
            alt_vip_itc_0_clocked_video_vid_f         => open,
            alt_vip_itc_0_clocked_video_vid_h         => open,
            alt_vip_itc_0_clocked_video_vid_v         => open
        );

    ---------------------------------------------------------------------------------------------
    -- LTC2308 ADC on the hm2reg bus, page SOCADCAddr. clk is the bridge clock FPGA_CLK1_50 (= clk50):
    -- hm2_rd/hm2_wr/hm2_addr/hm2_to_core come from the bridge in that clock domain.
    -- CLK_HZ is the frequency of that clock; the block's datasheet timing asserts use it.
    ---------------------------------------------------------------------------------------------
    adc : entity work.soc_adc_ltc2308
        generic map (
            PAGE   => SOCADCAddr,
            CLK_HZ => 50_000_000
        )
        port map (
            clk        => FPGA_CLK1_50,
            reset_n    => fabric_rst_n,
            addr       => hm2_addr,
            rd         => hm2_rd,
            wr         => hm2_wr,
            din        => hm2_to_core,
            dout       => adc_dout,
            sel        => adc_sel,
            adc_convst => ADC_CONVST,
            adc_sck    => ADC_SCK,
            adc_sdi    => ADC_SDI,
            adc_sdo    => ADC_SDO
        );

    ---------------------------------------------------------------------------------------------
    -- HPS reset requests over JTAG (In-System Sources and Probes), stretched to the widths the
    -- HPS reset manager needs: cold 6, warm 2, debug 32 clk50 cycles, rising edge of the source
    ---------------------------------------------------------------------------------------------
    rst_src : hps_reset
        port map (
            probe      => '0',
            source_clk => clk50,
            source     => rst_req_src
        );

    cold_stretch : altera_edge_detector
        generic map (PULSE_EXT => 6, EDGE_TYPE => 1, IGNORE_RST_WHILE_BUSY => 1)
        port map (clk => clk50, rst_n => fabric_rst_n,
                  signal_in => rst_req_src(0), pulse_out => cold_rst_pulse);

    warm_stretch : altera_edge_detector
        generic map (PULSE_EXT => 2, EDGE_TYPE => 1, IGNORE_RST_WHILE_BUSY => 1)
        port map (clk => clk50, rst_n => fabric_rst_n,
                  signal_in => rst_req_src(1), pulse_out => warm_rst_pulse);

    dbg_stretch : altera_edge_detector
        generic map (PULSE_EXT => 32, EDGE_TYPE => 1, IGNORE_RST_WHILE_BUSY => 1)
        port map (clk => clk50, rst_n => fabric_rst_n,
                  signal_in => rst_req_src(2), pulse_out => dbg_rst_pulse);

    ---------------------------------------------------------------------------------------------
    -- KEY inputs (active low) debounced for 1 ms (50000 cycles of clk50) for the button PIO
    ---------------------------------------------------------------------------------------------
    key_filter : debounce
        generic map (WIDTH => 2, POLARITY => "LOW", TIMEOUT => 50000, TIMEOUT_WIDTH => 16)
        port map (clk => clk50, reset_n => fabric_rst_n, data_in => KEY, data_out => keys_clean);

    ---------------------------------------------------------------------------------------------
    -- heartbeat
    ---------------------------------------------------------------------------------------------
    heartbeat : process (clk50, fabric_rst_n)
    begin
        if fabric_rst_n = '0' then
            beat_count <= 0;
            beat       <= '0';
        elsif rising_edge(clk50) then
            if beat_count = HALF_SECOND - 1 then
                beat_count <= 0;
                beat       <= not beat;
            else
                beat_count <= beat_count + 1;
            end if;
        end if;
    end process heartbeat;

    ---------------------------------------------------------------------------------------------
    -- clkmed of HostMot2: 100 MHz from an FPGA PLL on FPGA_CLK1_50, so that its phase to clklow is known and
    -- the smart-serial crossings are timed paths. Removed by Quartus in layouts without SSerial.
    ---------------------------------------------------------------------------------------------
    ss_clk : sserial_clk
        port map (clk50 => FPGA_CLK1_50, clk100 => hm2_clk100);

    ---------------------------------------------------------------------------------------------
    -- HostMot2. Clocks: clklow = clk50 (the bridge clock), clkmed = 100 MHz from sserial_clk (used
    -- by SSerial only), clkhigh = HPS user clock 2 (133.33 MHz under our U-Boot handoff).
    -- I/O: per 40-pin header, connector bits 0..17 serve DB25 header P2 and bits 18..35 header
    -- P3. Of each 18 bits, 17 are HostMot2 I/O and one (bit 1 or 19) is a HostMot2 status LED.
    -- Keep the form of the "-- GPIO_x -- DB25-Pn" lines and the "-- PIN n" comments (DB25 pin of
    -- each iobit): the hm2-layout tool of the LinuxCNC fork reads the I/O map from them.
    ---------------------------------------------------------------------------------------------
    hm2 : entity work.HostMot2_cfg
        port map (
            ibus       => hm2_to_core,
            obus       => hm2_obus,
            addr       => hm2_addr,
            readstb    => hm2_rd,
            writestb   => hm2_wr,
            clklow     => clk50,
            clkmed     => hm2_clk100,
            clkhigh    => hm2_clk200,
            irq        => hm2_irq,
            dreq       => open,
            demandmode => open,
            -- DB25 header P2 (connector bits 0..17, bit 1 = LED)
            -- GPIO_0 -- DB25-P2
            iobits( 0) => GPIO_0(16),  -- PIN 1
            iobits( 1) => GPIO_0(17),  -- PIN 14
            iobits( 2) => GPIO_0(14),  -- PIN 2
            iobits( 3) => GPIO_0(15),  -- PIN 15
            iobits( 4) => GPIO_0(12),  -- PIN 3
            iobits( 5) => GPIO_0(13),  -- PIN 16
            iobits( 6) => GPIO_0(10),  -- PIN 4
            iobits( 7) => GPIO_0(11),  -- PIN 17
            iobits( 8) => GPIO_0(08),  -- PIN 5
            iobits( 9) => GPIO_0(09),  -- PIN 6
            iobits(10) => GPIO_0(06),  -- PIN 7
            iobits(11) => GPIO_0(07),  -- PIN 8
            iobits(12) => GPIO_0(04),  -- PIN 9
            iobits(13) => GPIO_0(05),  -- PIN 10
            iobits(14) => GPIO_0(02),  -- PIN 11
            iobits(15) => GPIO_0(03),  -- PIN 12
            iobits(16) => GPIO_0(00),  -- PIN 13
            -- DB25 header P3 (connector bits 18..35, bit 19 = LED)
            -- GPIO_0 -- DB25-P3
            iobits(17) => GPIO_0(34),  -- PIN 1
            iobits(18) => GPIO_0(35),  -- PIN 14
            iobits(19) => GPIO_0(32),  -- PIN 2
            iobits(20) => GPIO_0(33),  -- PIN 15
            iobits(21) => GPIO_0(30),  -- PIN 3
            iobits(22) => GPIO_0(31),  -- PIN 16
            iobits(23) => GPIO_0(28),  -- PIN 4
            iobits(24) => GPIO_0(29),  -- PIN 17
            iobits(25) => GPIO_0(26),  -- PIN 5
            iobits(26) => GPIO_0(27),  -- PIN 6
            iobits(27) => GPIO_0(24),  -- PIN 7
            iobits(28) => GPIO_0(25),  -- PIN 8
            iobits(29) => GPIO_0(22),  -- PIN 9
            iobits(30) => GPIO_0(23),  -- PIN 10
            iobits(31) => GPIO_0(20),  -- PIN 11
            iobits(32) => GPIO_0(21),  -- PIN 12
            iobits(33) => GPIO_0(18),  -- PIN 13
            -- DB25 header P2 (connector bits 0..17, bit 1 = LED)
            -- GPIO_1 -- DB25-P2
            iobits(34) => GPIO_1(16),  -- PIN 1
            iobits(35) => GPIO_1(17),  -- PIN 14
            iobits(36) => GPIO_1(14),  -- PIN 2
            iobits(37) => GPIO_1(15),  -- PIN 15
            iobits(38) => GPIO_1(12),  -- PIN 3
            iobits(39) => GPIO_1(13),  -- PIN 16
            iobits(40) => GPIO_1(10),  -- PIN 4
            iobits(41) => GPIO_1(11),  -- PIN 17
            iobits(42) => GPIO_1(08),  -- PIN 5
            iobits(43) => GPIO_1(09),  -- PIN 6
            iobits(44) => GPIO_1(06),  -- PIN 7
            iobits(45) => GPIO_1(07),  -- PIN 8
            iobits(46) => GPIO_1(04),  -- PIN 9
            iobits(47) => GPIO_1(05),  -- PIN 10
            iobits(48) => GPIO_1(02),  -- PIN 11
            iobits(49) => GPIO_1(03),  -- PIN 12
            iobits(50) => GPIO_1(00),  -- PIN 13
            -- DB25 header P3 (connector bits 18..35, bit 19 = LED)
            -- GPIO_1 -- DB25-P3
            iobits(51) => GPIO_1(34),  -- PIN 1
            iobits(52) => GPIO_1(35),  -- PIN 14
            iobits(53) => GPIO_1(32),  -- PIN 2
            iobits(54) => GPIO_1(33),  -- PIN 15
            iobits(55) => GPIO_1(30),  -- PIN 3
            iobits(56) => GPIO_1(31),  -- PIN 16
            iobits(57) => GPIO_1(28),  -- PIN 4
            iobits(58) => GPIO_1(29),  -- PIN 17
            iobits(59) => GPIO_1(26),  -- PIN 5
            iobits(60) => GPIO_1(27),  -- PIN 6
            iobits(61) => GPIO_1(24),  -- PIN 7
            iobits(62) => GPIO_1(25),  -- PIN 8
            iobits(63) => GPIO_1(22),  -- PIN 9
            iobits(64) => GPIO_1(23),  -- PIN 10
            iobits(65) => GPIO_1(20),  -- PIN 11
            iobits(66) => GPIO_1(21),  -- PIN 12
            iobits(67) => GPIO_1(18),  -- PIN 13
            liobits    => open,
            rates      => open,
            leds(0)    => GPIO_0(1),
            leds(1)    => GPIO_0(19),
            leds(2)    => GPIO_1(1),
            leds(3)    => GPIO_1(19)
        );

end architecture rtl;
