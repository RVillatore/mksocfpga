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
-- scanout_pkg: helpers of the video scan-out block (scanout.vhd): Gray code, log2, and the
-- clock-domain crossing entities used by it.
--   scanout_sync  n-bit two-flop synchroniser (each bit on its own; for single bits, or Gray
--                 codes that change one bit at a time)
--   scanout_snap  multi-bit value crossing by request/acknowledge toggles: the source holds a
--                 copy stable until the destination has taken it, then takes the next copy
--   scanout_reset the reset of one clock domain (asynchronous assertion, synchronous release)
--
-- Constraint names (the display sdc uses them): the first synchroniser flop is sync_meta, the
-- held copy of scanout_snap is snap_hold and the register that takes it is snap_out, the reset
-- flops of scanout_reset are rst_meta and rst_q.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package scanout_pkg is
    function bin2gray(b : unsigned) return unsigned;
    function gray2bin(g : unsigned) return unsigned;
    function clog2(n : positive) return natural;
end package scanout_pkg;

package body scanout_pkg is
    function bin2gray(b : unsigned) return unsigned is
    begin
        return b xor shift_right(b, 1);
    end function;

    function gray2bin(g : unsigned) return unsigned is
        variable b : unsigned(g'length - 1 downto 0);
        variable x : unsigned(g'length - 1 downto 0) := g;
    begin
        b(b'high) := x(x'high);
        for i in b'high - 1 downto 0 loop
            b(i) := b(i + 1) xor x(i);
        end loop;
        return b;
    end function;

    function clog2(n : positive) return natural is
        variable r : natural := 0;
        variable v : natural := 1;
    begin
        while v < n loop
            v := v * 2;
            r := r + 1;
        end loop;
        return r;
    end function;
end package body scanout_pkg;

-------------------------------------------------------------------------------------------------
-- scanout_sync: two flip-flops per bit into clk. rst (active high, synchronous to clk) sets the
-- output to RESET_VAL.
-------------------------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity scanout_sync is
    generic (
        WIDTH     : positive  := 1;
        RESET_VAL : std_logic := '0'
    );
    port (
        clk : in  std_logic;
        rst : in  std_logic;
        d   : in  std_logic_vector(WIDTH - 1 downto 0);
        q   : out std_logic_vector(WIDTH - 1 downto 0)
    );
end entity scanout_sync;

architecture rtl of scanout_sync is
    signal sync_meta : std_logic_vector(WIDTH - 1 downto 0) := (others => RESET_VAL);
    signal sync_out  : std_logic_vector(WIDTH - 1 downto 0) := (others => RESET_VAL);
    attribute altera_attribute : string;
    attribute altera_attribute of sync_meta : signal is
        "-name SYNCHRONIZER_IDENTIFICATION ""FORCED IF ASYNCHRONOUS""";
begin
    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                sync_meta <= (others => RESET_VAL);
                sync_out  <= (others => RESET_VAL);
            else
                sync_meta <= d;
                sync_out  <= sync_meta;
            end if;
        end if;
    end process;
    q <= sync_out;
end architecture rtl;

-------------------------------------------------------------------------------------------------
-- scanout_snap: carries a WIDTH-bit value from src_clk to dst_clk. The source copies src_data
-- into snap_hold and toggles req; the destination sees req through two flops, copies snap_hold
-- to dst_data and toggles ack; the source sees ack through two flops and only then takes the
-- next copy. snap_hold is therefore stable for at least two destination clocks before it is
-- read. dst_data follows src_data with a delay of a few clocks of both domains, and every value
-- it takes is a value src_data had (no mix of old and new bits).
-------------------------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity scanout_snap is
    generic (
        WIDTH : positive
    );
    port (
        src_clk  : in  std_logic;
        src_rst  : in  std_logic;
        src_data : in  std_logic_vector(WIDTH - 1 downto 0);
        dst_clk  : in  std_logic;
        dst_rst  : in  std_logic;
        dst_data : out std_logic_vector(WIDTH - 1 downto 0)
    );
end entity scanout_snap;

architecture rtl of scanout_snap is
    signal snap_hold : std_logic_vector(WIDTH - 1 downto 0) := (others => '0');
    signal req       : std_logic := '0';
    signal ack       : std_logic := '0';
    signal req_s     : std_logic_vector(0 downto 0);
    signal ack_s     : std_logic_vector(0 downto 0);
    signal snap_out      : std_logic_vector(WIDTH - 1 downto 0) := (others => '0');
begin
    ack_sync : entity work.scanout_sync
        port map (clk => src_clk, rst => src_rst, d(0) => ack, q => ack_s);
    req_sync : entity work.scanout_sync
        port map (clk => dst_clk, rst => dst_rst, d(0) => req, q => req_s);

    src : process (src_clk)
    begin
        if rising_edge(src_clk) then
            if src_rst = '1' then
                req       <= '0';
                snap_hold <= (others => '0');
            elsif ack_s(0) = req then
                snap_hold <= src_data;
                req       <= not req;
            end if;
        end if;
    end process;

    dst : process (dst_clk)
    begin
        if rising_edge(dst_clk) then
            if dst_rst = '1' then
                ack  <= '0';
                snap_out <= (others => '0');
            elsif req_s(0) /= ack then
                snap_out <= snap_hold;
                ack  <= req_s(0);
            end if;
        end if;
    end process;
    dst_data <= snap_out;
end architecture rtl;

-------------------------------------------------------------------------------------------------
-- scanout_reset: reset for one clock domain from the asynchronous active-low reset_n: rst goes
-- to 1 at once when reset_n is 0 and back to 0 on the second clk edge after reset_n is 1.
-------------------------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity scanout_reset is
    port (
        clk     : in  std_logic;
        reset_n : in  std_logic;
        rst     : out std_logic
    );
end entity scanout_reset;

architecture rtl of scanout_reset is
    signal rst_meta : std_logic := '1';
    signal rst_q    : std_logic := '1';
begin
    process (clk, reset_n)
    begin
        if reset_n = '0' then
            rst_meta <= '1';
            rst_q    <= '1';
        elsif rising_edge(clk) then
            rst_meta <= '0';
            rst_q    <= rst_meta;
        end if;
    end process;
    rst <= rst_q;
end architecture rtl;
