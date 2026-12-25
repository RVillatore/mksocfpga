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
-- scanout_fifo: dual-clock FIFO of the scan-out block, 2**ADDR_BITS words of WIDTH bits.
--
-- Write side (wclk): we writes wdata. wused is the number of words in the FIFO as the write side
-- sees it: it uses a synchronised (older) copy of the read pointer, so it is never lower than
-- the true count. It is a register (every write up to the last clock counted, the read pointer
-- one clock older still), so that the Gray decoding is not in the paths of its users. The user
-- must not write when wused = 2**ADDR_BITS (a simulation assert checks it; the write is then
-- dropped).
-- Read side (rclk), show-ahead: rvalid = 1 means rdata is the oldest word; re = 1 in that clock
-- removes it, and the next word (if any) is on rdata in the next clock. re while rvalid = 0 is
-- ignored.
--
-- Pointers cross in Gray code through two flops (scanout_sync). Memory: one simple dual-port
-- RAM with a write port on wclk and a registered read port on rclk (inferred, M10K). A word is
-- read only after its write pointer has passed the read-side synchroniser, at least one rclk
-- period after the RAM write, so no read-during-write case exists.
-- wrst and rrst: active high, synchronous to their clock, asserted together (both come from
-- the same reset, see scanout.vhd).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.scanout_pkg.all;

entity scanout_fifo is
    generic (
        WIDTH     : positive := 131;
        ADDR_BITS : positive := 9
    );
    port (
        wclk   : in  std_logic;
        wrst   : in  std_logic;
        we     : in  std_logic;
        wdata  : in  std_logic_vector(WIDTH - 1 downto 0);
        wused  : out unsigned(ADDR_BITS downto 0);

        rclk   : in  std_logic;
        rrst   : in  std_logic;
        re     : in  std_logic;
        rdata  : out std_logic_vector(WIDTH - 1 downto 0);
        rvalid : out std_logic
    );
end entity scanout_fifo;

architecture rtl of scanout_fifo is
    constant DEPTH : natural := 2 ** ADDR_BITS;

    type ram_t is array (0 to DEPTH - 1) of std_logic_vector(WIDTH - 1 downto 0);
    signal ram : ram_t;
    attribute ramstyle : string;
    attribute ramstyle of ram : signal is "M10K, no_rw_check";

    -- write side
    signal wbin      : unsigned(ADDR_BITS downto 0) := (others => '0');
    signal wgray     : unsigned(ADDR_BITS downto 0) := (others => '0');
    signal rgray_w   : std_logic_vector(ADDR_BITS downto 0);
    signal wused_i   : unsigned(ADDR_BITS downto 0) := (others => '0');

    -- read side
    signal rbin      : unsigned(ADDR_BITS downto 0) := (others => '0');
    signal rgray     : unsigned(ADDR_BITS downto 0) := (others => '0');
    signal wgray_r   : std_logic_vector(ADDR_BITS downto 0);
    signal wbin_r    : unsigned(ADDR_BITS downto 0);
    signal rbin_next : unsigned(ADDR_BITS downto 0);
    signal pop       : std_logic;
    signal valid_i   : std_logic;
    signal q         : std_logic_vector(WIDTH - 1 downto 0);
begin
    ---------------------------------------------------------------------------------------------
    -- write side
    ---------------------------------------------------------------------------------------------
    rptr_sync : entity work.scanout_sync
        generic map (WIDTH => ADDR_BITS + 1)
        port map (clk => wclk, rst => wrst, d => std_logic_vector(rgray), q => rgray_w);

    wused   <= wused_i;

    wr : process (wclk)
        variable nb : unsigned(ADDR_BITS downto 0);
    begin
        if rising_edge(wclk) then
            if wrst = '1' then
                wbin    <= (others => '0');
                wgray   <= (others => '0');
                wused_i <= (others => '0');
            else
                nb := wbin;
                if we = '1' then
                    assert wused_i < DEPTH
                        report "scanout_fifo: write while full (word dropped)" severity error;
                    if wused_i < DEPTH then
                        ram(to_integer(wbin(ADDR_BITS - 1 downto 0))) <= wdata;
                        nb    := wbin + 1;
                        wbin  <= nb;
                        wgray <= bin2gray(nb);
                    end if;
                end if;
                wused_i <= nb - gray2bin(unsigned(rgray_w));
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------------------------
    -- read side
    ---------------------------------------------------------------------------------------------
    wptr_sync : entity work.scanout_sync
        generic map (WIDTH => ADDR_BITS + 1)
        port map (clk => rclk, rst => rrst, d => std_logic_vector(wgray), q => wgray_r);

    wbin_r    <= gray2bin(unsigned(wgray_r));
    valid_i   <= '1' when rbin /= wbin_r else '0';
    pop       <= re and valid_i;
    rbin_next <= rbin + 1 when pop = '1' else rbin;

    rd : process (rclk)
    begin
        if rising_edge(rclk) then
            -- registered read of the next head address (no reset: contents are don't care
            -- until valid)
            q <= ram(to_integer(rbin_next(ADDR_BITS - 1 downto 0)));
            if rrst = '1' then
                rbin  <= (others => '0');
                rgray <= (others => '0');
            else
                rbin  <= rbin_next;
                rgray <= bin2gray(rbin_next);
            end if;
        end if;
    end process;

    rdata  <= q;
    rvalid <= valid_i;
end architecture rtl;
