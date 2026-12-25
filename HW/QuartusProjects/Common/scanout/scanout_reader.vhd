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
-- scanout_reader: frame-buffer read master of the scan-out block (memory clock domain).
--
-- AXI3 read channels (AR, R) of a 128-bit port with 8-bit IDs, as the HPS FPGA-to-SDRAM port
-- f2h_sdram0 in its AXI-3 128-bit configuration. Write channels are not driven here (scanout.vhd
-- ties them off). Every read is an INCR burst of BURST_LEN beats of 16 bytes (ARSIZE 4).
-- BURST_LEN is a power of two from 1 to 16, so with a 4 KiB aligned base no burst crosses a
-- 4 KiB boundary.
--
-- Frame protocol (with scanout_video):
--   * frame_id (two-bit Gray count from the pixel domain, synchronised) changes when the pixel
--     domain starts a frame (at the start of vertical blanking). On a change the reader stops
--     issuing reads, drops the data of reads still outstanding, and when none is left starts the
--     new frame: address = base (sampled now: a base change takes effect at a frame start),
--     FRAME_BEATS beats to read, first word tagged start-of-frame.
--   * run = 0 (pixel domain stopped): no new reads; outstanding data is dropped.
--   * Each FIFO word carries {frame id (2), start of frame (1), data (128)}.
-- Request pattern: a burst is issued only when the FIFO has room for it on top of what it holds
-- (wused, never below the true count) and all beats still outstanding, and fewer than
-- MAX_OUTSTANDING bursts are outstanding. RREADY is therefore always 1. In steady state the
-- reader keeps the FIFO nearly full and issues one burst each time the pixel side has consumed
-- BURST_LEN words (BURST_LEN x 4 pixels at 32 bpp), i.e. a regular pattern along each line; at a
-- frame start it fills the empty FIFO in back-to-back bursts during vertical blanking.
-- RRESP other than OKAY counts in err_count (the data is used anyway).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.scanout_pkg.all;

entity scanout_reader is
    generic (
        BURST_LEN       : positive := 16;    -- beats per burst: 1, 2, 4, 8 or 16
        MAX_OUTSTANDING : positive := 4;     -- bursts in flight at most
        FIFO_ADDR_BITS  : positive := 9;
        FRAME_BEATS     : positive := 196608; -- 128-bit words per frame
        AXI_ID          : natural  := 0
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        base        : in  unsigned(31 downto 0);           -- frame buffer byte address
        run         : in  std_logic;                       -- synchronised from the pixel domain
        frame_id    : in  std_logic_vector(1 downto 0);    -- synchronised Gray count

        arid        : out std_logic_vector(7 downto 0);
        araddr      : out std_logic_vector(31 downto 0);
        arlen       : out std_logic_vector(3 downto 0);
        arsize      : out std_logic_vector(2 downto 0);
        arburst     : out std_logic_vector(1 downto 0);
        arvalid     : out std_logic;
        arready     : in  std_logic;
        rdata       : in  std_logic_vector(127 downto 0);
        rresp       : in  std_logic_vector(1 downto 0);
        rlast       : in  std_logic;
        rvalid      : in  std_logic;
        rready      : out std_logic;

        fifo_we     : out std_logic;
        fifo_wdata  : out std_logic_vector(130 downto 0);
        fifo_wused  : in  unsigned(FIFO_ADDR_BITS downto 0);

        err_count   : out unsigned(15 downto 0)
    );
end entity scanout_reader;

architecture rtl of scanout_reader is
    constant DEPTH       : natural := 2 ** FIFO_ADDR_BITS;
    constant BURST_BYTES : natural := BURST_LEN * 16;
    constant FRAME_BURST : natural := FRAME_BEATS / BURST_LEN;

    signal cur_id      : std_logic_vector(1 downto 0) := "00";
    signal restart     : std_logic := '0';      -- frame change seen, waiting for outstanding = 0
    signal active      : std_logic := '0';      -- fetching the frame cur_id
    signal sof_pend    : std_logic := '0';
    signal addr        : unsigned(31 downto 0) := (others => '0');
    signal bursts_left : natural range 0 to FRAME_BURST := 0;
    signal ar_v        : std_logic := '0';
    signal out_beats   : natural range 0 to DEPTH + BURST_LEN := 0;
    signal out_bursts  : natural range 0 to MAX_OUTSTANDING := 0;
    signal errs        : unsigned(15 downto 0) := (others => '0');
    signal accept      : std_logic;
    signal room        : std_logic;
    signal ar_fire     : std_logic;
    signal r_fire      : std_logic;
begin
    assert BURST_LEN = 1 or BURST_LEN = 2 or BURST_LEN = 4 or BURST_LEN = 8 or BURST_LEN = 16
        report "scanout_reader: BURST_LEN must be 1, 2, 4, 8 or 16" severity failure;
    assert FRAME_BEATS mod BURST_LEN = 0
        report "scanout_reader: FRAME_BEATS must be a multiple of BURST_LEN" severity failure;
    assert BURST_LEN <= DEPTH / 2
        report "scanout_reader: FIFO too small for BURST_LEN" severity failure;

    arid    <= std_logic_vector(to_unsigned(AXI_ID, 8));
    araddr  <= std_logic_vector(addr);
    arlen   <= std_logic_vector(to_unsigned(BURST_LEN - 1, 4));
    arsize  <= "100";
    arburst <= "01";
    arvalid <= ar_v;
    rready  <= '1';

    ar_fire <= ar_v and arready;
    r_fire  <= rvalid;                -- rready is always 1
    -- data of the current frame is written; data of an aborted frame or after a stop is dropped
    accept  <= active and not restart and run;

    -- room for one more burst: FIFO contents (upper bound) + outstanding beats + BURST_LEN <= DEPTH
    room <= '1' when to_integer(fifo_wused) + out_beats + BURST_LEN <= DEPTH else '0';

    fifo_we    <= r_fire and accept;
    fifo_wdata <= cur_id & sof_pend & rdata;
    err_count  <= errs;

    process (clk)
        variable ob : integer;
        variable bu : integer;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                cur_id      <= "00";
                restart     <= '0';
                active      <= '0';
                sof_pend    <= '0';
                addr        <= (others => '0');
                bursts_left <= 0;
                ar_v        <= '0';
                out_beats   <= 0;
                out_bursts  <= 0;
                errs        <= (others => '0');
            else
                -- outstanding bookkeeping
                ob := out_beats;
                bu := out_bursts;
                if ar_fire = '1' then
                    ob := ob + BURST_LEN;
                    bu := bu + 1;
                end if;
                if r_fire = '1' then
                    ob := ob - 1;
                    if rlast = '1' then
                        bu := bu - 1;
                    end if;
                    if rresp /= "00" and errs /= x"FFFF" then
                        errs <= errs + 1;
                    end if;
                end if;
                out_beats  <= ob;
                out_bursts <= bu;

                if r_fire = '1' and accept = '1' then
                    sof_pend <= '0';
                end if;

                -- address channel: a request, once valid, stays until accepted
                if ar_fire = '1' then
                    ar_v <= '0';
                    addr <= addr + BURST_BYTES;
                end if;

                if frame_id /= cur_id then
                    -- the pixel domain started a new frame
                    cur_id  <= frame_id;
                    restart <= '1';
                    active  <= '0';
                elsif restart = '1' then
                    if ar_v = '0' and bu = 0 then
                        restart     <= '0';
                        active      <= '1';
                        sof_pend    <= '1';
                        addr        <= base(31 downto 12) & x"000";
                        bursts_left <= FRAME_BURST;
                    end if;
                elsif active = '1' and run = '1' then
                    -- at most one request pending; it is counted as outstanding when accepted
                    if ar_v = '0' and bursts_left /= 0 and room = '1'
                       and out_bursts < MAX_OUTSTANDING then
                        ar_v        <= '1';
                        bursts_left <= bursts_left - 1;
                    end if;
                end if;
            end if;
        end if;
    end process;
end architecture rtl;
