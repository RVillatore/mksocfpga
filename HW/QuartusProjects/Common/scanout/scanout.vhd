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
-- scanout: video scan-out block. Reads a frame buffer from HPS SDRAM through an AXI3 128-bit
-- read master (the f2h_sdram0 port), passes it through a dual-clock line FIFO and sends it out
-- with a fixed-mode sync generator as 24-bit RGB with DE, HS and VS (for the ADV7513 HDMI
-- transmitter of the DE10-Nano). Written for this repository; README.md in sim/ describes the
-- interface, the registers and what Linux needs.
--
-- Clock domains:
--   csr_clk  register block (Avalon-MM slave, 32 bit, 8 registers), e.g. the 50 MHz bus clock
--   mem_clk  AXI read master and FIFO write side, the clock of the f2h_sdram0 port (130 MHz)
--   pix_clk  sync generator, FIFO read side, video outputs (65 MHz for 1024x768 at 60 Hz)
-- The domains are treated as unrelated: every crossing is a synchroniser (scanout_sync), a
-- Gray-code FIFO pointer, or a held value with request/acknowledge (scanout_snap).
-- reset_n: asynchronous, active low; it is synchronised into each domain (asserted at once,
-- released after two clocks of that domain).
--
-- Registers (byte offset; reads have one clock latency, readdatavalid; writes honour byteenable):
--   0x00 ID        RO  0x53434E31 ("SCN1")
--   0x04 CONFIG    RO  bits 7..0 BPP, 15..8 BURST_LEN, 23..16 MAX_OUTSTANDING,
--                      31..24 FIFO_ADDR_BITS
--   0x08 MODE      RO  bits 15..0 H_ACTIVE, 31..16 V_ACTIVE
--   0x0C CTRL      RW  bit 0 ENABLE (0 after reset)
--   0x10 FB_BASE   RW  frame buffer byte address; bits 11..0 read as 0 (4 KiB aligned).
--                      Taken at the next frame start (start of vertical blanking).
--   0x14 STATUS    RO  bit 0 RUNNING (sync generator running), bits 15..8 count of flushes
--                      (a frame start gave up waiting for outstanding read responses,
--                      scanout_reader.vhd), saturating; bits 31..16 count of read responses
--                      with an error (RRESP not OKAY), saturating
--   0x18 UNDERRUNS RO  pixels shown again because the FIFO was empty, wraps
--   0x1C FRAMES    RO  frames completed, wraps
-- Status values are copies from their domains, a few microseconds old at most.
--
-- Underrun: the last pixel is shown again and counted; the frame in progress then runs late by
-- the missing pixels, the next frame starts aligned (scanout_video.vhd).
-- Reset and disable: after reset ENABLE is 0: no bus traffic, de = 0, hs and vs inactive, RGB 0.
-- ENABLE 0 -> 1 starts the generator at the first line of vertical blanking; the first frame is
-- fetched during that blanking. ENABLE 1 -> 0 lets the frame in progress finish (its active
-- area), then the generator stops and no new reads are issued (reads already issued complete,
-- their data is dropped).
-- Lost or late read responses (port reset, block reset while reads are outstanding) do not hang
-- the block: reads carry an epoch in ARID, old responses are dropped, and a frame start waits at
-- most FLUSH_TIMEOUT mem_clk clocks for them (scanout_reader.vhd).
-- Write channels of the AXI port are tied off (AWVALID = WVALID = 0, BREADY = 1).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.scanout_pkg.all;

entity scanout is
    generic (
        BPP             : positive := 32;
        BURST_LEN       : positive := 16;
        MAX_OUTSTANDING : positive := 4;
        FIFO_ADDR_BITS  : positive := 9;
        AXI_ID          : natural range 0 to 15 := 0;   -- ARID bits 7..4
        FLUSH_TIMEOUT   : positive := 16384;            -- mem_clk clocks, 126 us at 130 MHz
        H_ACTIVE        : positive := 1024;
        H_FP            : positive := 24;
        H_SYNC          : positive := 136;
        H_BP            : positive := 160;
        V_ACTIVE        : positive := 768;
        V_FP            : positive := 3;
        V_SYNC          : positive := 6;
        V_BP            : positive := 29;
        HS_POL          : std_logic := '0';
        VS_POL          : std_logic := '0'
    );
    port (
        reset_n            : in  std_logic;

        -- register block
        csr_clk            : in  std_logic;
        csr_address        : in  std_logic_vector(4 downto 0);   -- byte address
        csr_read           : in  std_logic;
        csr_write          : in  std_logic;
        csr_writedata      : in  std_logic_vector(31 downto 0);
        csr_byteenable     : in  std_logic_vector(3 downto 0);
        csr_readdata       : out std_logic_vector(31 downto 0);
        csr_readdatavalid  : out std_logic;
        csr_waitrequest    : out std_logic;

        -- AXI3 master (f2h_sdram0)
        mem_clk            : in  std_logic;
        axi_arid           : out std_logic_vector(7 downto 0);
        axi_araddr         : out std_logic_vector(31 downto 0);
        axi_arlen          : out std_logic_vector(3 downto 0);
        axi_arsize         : out std_logic_vector(2 downto 0);
        axi_arburst        : out std_logic_vector(1 downto 0);
        axi_arlock         : out std_logic_vector(1 downto 0);
        axi_arcache        : out std_logic_vector(3 downto 0);
        axi_arprot         : out std_logic_vector(2 downto 0);
        axi_arvalid        : out std_logic;
        axi_arready        : in  std_logic;
        axi_rid            : in  std_logic_vector(7 downto 0);
        axi_rdata          : in  std_logic_vector(127 downto 0);
        axi_rresp          : in  std_logic_vector(1 downto 0);
        axi_rlast          : in  std_logic;
        axi_rvalid         : in  std_logic;
        axi_rready         : out std_logic;
        axi_awid           : out std_logic_vector(7 downto 0);
        axi_awaddr         : out std_logic_vector(31 downto 0);
        axi_awlen          : out std_logic_vector(3 downto 0);
        axi_awsize         : out std_logic_vector(2 downto 0);
        axi_awburst        : out std_logic_vector(1 downto 0);
        axi_awlock         : out std_logic_vector(1 downto 0);
        axi_awcache        : out std_logic_vector(3 downto 0);
        axi_awprot         : out std_logic_vector(2 downto 0);
        axi_awvalid        : out std_logic;
        axi_awready        : in  std_logic;
        axi_wid            : out std_logic_vector(7 downto 0);
        axi_wdata          : out std_logic_vector(127 downto 0);
        axi_wstrb          : out std_logic_vector(15 downto 0);
        axi_wlast          : out std_logic;
        axi_wvalid         : out std_logic;
        axi_wready         : in  std_logic;
        axi_bid            : in  std_logic_vector(7 downto 0);
        axi_bresp          : in  std_logic_vector(1 downto 0);
        axi_bvalid         : in  std_logic;
        axi_bready         : out std_logic;

        -- video
        pix_clk            : in  std_logic;
        vid_r              : out std_logic_vector(7 downto 0);
        vid_g              : out std_logic_vector(7 downto 0);
        vid_b              : out std_logic_vector(7 downto 0);
        vid_de             : out std_logic;
        vid_hs             : out std_logic;
        vid_vs             : out std_logic
    );
end entity scanout;

architecture rtl of scanout is
    constant FRAME_BEATS : positive := H_ACTIVE * V_ACTIVE * BPP / 128;
    constant ID_VALUE    : std_logic_vector(31 downto 0) := x"53434E31";

    -- resets, active high, synchronous to their domain
    signal csr_rst, mem_rst, pix_rst : std_logic;

    -- register block (csr_clk)
    signal ctrl_enable : std_logic := '0';
    signal fb_base     : std_logic_vector(31 downto 12) := (others => '0');
    signal rdata_q     : std_logic_vector(31 downto 0) := (others => '0');
    signal rvalid_q    : std_logic := '0';
    signal st_pix      : std_logic_vector(64 downto 0);   -- running, underruns, frames
    signal st_mem      : std_logic_vector(23 downto 0);   -- error count, flush count

    -- mem_clk
    signal base_mem    : std_logic_vector(19 downto 0);
    signal run_mem     : std_logic_vector(0 downto 0);
    signal id_mem      : std_logic_vector(1 downto 0);
    signal fifo_we     : std_logic;
    signal fifo_wdata  : std_logic_vector(130 downto 0);
    signal fifo_wused  : unsigned(FIFO_ADDR_BITS downto 0);
    signal err_count   : unsigned(15 downto 0);
    signal flush_count : unsigned(7 downto 0);

    -- pix_clk
    signal enable_pix  : std_logic_vector(0 downto 0);
    signal fifo_rdata  : std_logic_vector(130 downto 0);
    signal fifo_rvalid : std_logic;
    signal fifo_re     : std_logic;
    signal frame_id    : std_logic_vector(1 downto 0);
    signal running     : std_logic;
    signal frames      : unsigned(31 downto 0);
    signal underruns   : unsigned(31 downto 0);
    signal pix_status  : std_logic_vector(64 downto 0);
begin
    ---------------------------------------------------------------------------------------------
    -- resets
    ---------------------------------------------------------------------------------------------
    csr_rst_sync : entity work.scanout_reset port map (clk => csr_clk, reset_n => reset_n, rst => csr_rst);
    mem_rst_sync : entity work.scanout_reset port map (clk => mem_clk, reset_n => reset_n, rst => mem_rst);
    pix_rst_sync : entity work.scanout_reset port map (clk => pix_clk, reset_n => reset_n, rst => pix_rst);

    ---------------------------------------------------------------------------------------------
    -- register block
    ---------------------------------------------------------------------------------------------
    csr_waitrequest   <= '0';
    csr_readdata      <= rdata_q;
    csr_readdatavalid <= rvalid_q;

    csr : process (csr_clk)
        variable wd : std_logic_vector(31 downto 0);
    begin
        if rising_edge(csr_clk) then
            if csr_rst = '1' then
                ctrl_enable <= '0';
                fb_base     <= (others => '0');
                rdata_q     <= (others => '0');
                rvalid_q    <= '0';
            else
                if csr_write = '1' then
                    case csr_address(4 downto 2) is
                        when "011" =>
                            if csr_byteenable(0) = '1' then
                                ctrl_enable <= csr_writedata(0);
                            end if;
                        when "100" =>
                            wd := fb_base & x"000";
                            for i in 1 to 3 loop
                                if csr_byteenable(i) = '1' then
                                    wd(8 * i + 7 downto 8 * i) := csr_writedata(8 * i + 7 downto 8 * i);
                                end if;
                            end loop;
                            fb_base <= wd(31 downto 12);
                        when others => null;
                    end case;
                end if;

                rvalid_q <= csr_read;
                if csr_read = '1' then
                    case csr_address(4 downto 2) is
                        when "000" => rdata_q <= ID_VALUE;
                        when "001" => rdata_q <= std_logic_vector(to_unsigned(FIFO_ADDR_BITS, 8))
                                               & std_logic_vector(to_unsigned(MAX_OUTSTANDING, 8))
                                               & std_logic_vector(to_unsigned(BURST_LEN, 8))
                                               & std_logic_vector(to_unsigned(BPP, 8));
                        when "010" => rdata_q <= std_logic_vector(to_unsigned(V_ACTIVE, 16))
                                               & std_logic_vector(to_unsigned(H_ACTIVE, 16));
                        when "011" => rdata_q <= (31 downto 1 => '0') & ctrl_enable;
                        when "100" => rdata_q <= fb_base & x"000";
                        when "101" => rdata_q <= st_mem & (7 downto 1 => '0') & st_pix(64);
                        when "110" => rdata_q <= st_pix(63 downto 32);
                        when others => rdata_q <= st_pix(31 downto 0);
                    end case;
                end if;
            end if;
        end if;
    end process;

    -- control into the other domains
    enable_sync : entity work.scanout_sync
        port map (clk => pix_clk, rst => pix_rst, d(0) => ctrl_enable, q => enable_pix);

    base_snap : entity work.scanout_snap
        generic map (WIDTH => 20)
        port map (src_clk => csr_clk, src_rst => csr_rst, src_data => fb_base,
                  dst_clk => mem_clk, dst_rst => mem_rst, dst_data => base_mem);

    -- status back into the register domain
    pix_status <= running & std_logic_vector(underruns) & std_logic_vector(frames);
    pix_snap : entity work.scanout_snap
        generic map (WIDTH => 65)
        port map (src_clk => pix_clk, src_rst => pix_rst, src_data => pix_status,
                  dst_clk => csr_clk, dst_rst => csr_rst, dst_data => st_pix);

    mem_snap : entity work.scanout_snap
        generic map (WIDTH => 24)
        port map (src_clk => mem_clk, src_rst => mem_rst,
                  src_data => std_logic_vector(err_count) & std_logic_vector(flush_count),
                  dst_clk => csr_clk, dst_rst => csr_rst, dst_data => st_mem);

    -- pixel domain state into the memory domain
    run_sync : entity work.scanout_sync
        port map (clk => mem_clk, rst => mem_rst, d(0) => running, q => run_mem);
    id_sync : entity work.scanout_sync
        generic map (WIDTH => 2)
        port map (clk => mem_clk, rst => mem_rst, d => frame_id, q => id_mem);

    ---------------------------------------------------------------------------------------------
    -- read master
    ---------------------------------------------------------------------------------------------
    reader : entity work.scanout_reader
        generic map (
            BURST_LEN       => BURST_LEN,
            MAX_OUTSTANDING => MAX_OUTSTANDING,
            FIFO_ADDR_BITS  => FIFO_ADDR_BITS,
            FRAME_BEATS     => FRAME_BEATS,
            AXI_ID          => AXI_ID,
            FLUSH_TIMEOUT   => FLUSH_TIMEOUT
        )
        port map (
            clk        => mem_clk,
            rst        => mem_rst,
            base       => unsigned(base_mem) & x"000",
            run        => run_mem(0),
            frame_id   => id_mem,
            arid       => axi_arid,
            araddr     => axi_araddr,
            arlen      => axi_arlen,
            arsize     => axi_arsize,
            arburst    => axi_arburst,
            arvalid    => axi_arvalid,
            arready    => axi_arready,
            rid        => axi_rid,
            rdata      => axi_rdata,
            rresp      => axi_rresp,
            rlast      => axi_rlast,
            rvalid     => axi_rvalid,
            rready     => axi_rready,
            fifo_we    => fifo_we,
            fifo_wdata => fifo_wdata,
            fifo_wused => fifo_wused,
            err_count  => err_count,
            flush_count => flush_count
        );

    axi_arlock  <= "00";      -- normal access
    axi_arcache <= "0000";    -- not used by the HPS FPGA-to-SDRAM port
    axi_arprot  <= "000";

    axi_awid    <= (others => '0');
    axi_awaddr  <= (others => '0');
    axi_awlen   <= (others => '0');
    axi_awsize  <= (others => '0');
    axi_awburst <= (others => '0');
    axi_awlock  <= (others => '0');
    axi_awcache <= (others => '0');
    axi_awprot  <= (others => '0');
    axi_awvalid <= '0';
    axi_wid     <= (others => '0');
    axi_wdata   <= (others => '0');
    axi_wstrb   <= (others => '0');
    axi_wlast   <= '0';
    axi_wvalid  <= '0';
    axi_bready  <= '1';

    ---------------------------------------------------------------------------------------------
    -- line FIFO: {frame id, start of frame, 128 data bits}
    ---------------------------------------------------------------------------------------------
    fifo : entity work.scanout_fifo
        generic map (WIDTH => 131, ADDR_BITS => FIFO_ADDR_BITS)
        port map (
            wclk   => mem_clk,
            wrst   => mem_rst,
            we     => fifo_we,
            wdata  => fifo_wdata,
            wused  => fifo_wused,
            rclk   => pix_clk,
            rrst   => pix_rst,
            re     => fifo_re,
            rdata  => fifo_rdata,
            rvalid => fifo_rvalid
        );

    ---------------------------------------------------------------------------------------------
    -- sync generator and pixel output
    ---------------------------------------------------------------------------------------------
    video : entity work.scanout_video
        generic map (
            BPP => BPP,
            H_ACTIVE => H_ACTIVE, H_FP => H_FP, H_SYNC => H_SYNC, H_BP => H_BP,
            V_ACTIVE => V_ACTIVE, V_FP => V_FP, V_SYNC => V_SYNC, V_BP => V_BP,
            HS_POL => HS_POL, VS_POL => VS_POL
        )
        port map (
            clk         => pix_clk,
            rst         => pix_rst,
            enable      => enable_pix(0),
            fifo_rdata  => fifo_rdata,
            fifo_rvalid => fifo_rvalid,
            fifo_re     => fifo_re,
            frame_id    => frame_id,
            running     => running,
            r           => vid_r,
            g           => vid_g,
            b           => vid_b,
            de          => vid_de,
            hs          => vid_hs,
            vs          => vid_vs,
            frame_count => frames,
            underruns   => underruns
        );
end architecture rtl;
