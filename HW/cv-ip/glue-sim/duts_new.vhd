-- SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
--
-- Copyright (C) 2026 MeLLo and contributors
--
-- Disjunctive dual licence: you may use this file under either the GNU General Public License,
-- version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
-- License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
--
-- The blocks under test as tb_glue.vhd sees them: clk, a vector of inputs, a vector of outputs. To
-- run the same vectors on other implementations, write a file with these three entities around them
-- and give it to run-glue-sim.sh with --duts.

-- i = reset_n chipselect read write address(14) writedata(32) datain(32) int_in
-- o = readdata(32) irq address(14) chipsel read write dataout(32)
library ieee;
use ieee.std_logic_1164.all;
entity dut_bridge is
    port (clk : in std_logic; i : in std_logic_vector(82 downto 0); o : out std_logic_vector(81 downto 0));
end entity dut_bridge;
architecture sim of dut_bridge is
    component hm2_bus_bridge is
        generic (ADDR_WIDTH : integer := 14);
        port (
            clk, reset_n                        : in  std_logic;
            avs_address                         : in  std_logic_vector(13 downto 0);
            avs_chipselect, avs_read, avs_write : in  std_logic;
            avs_writedata                       : in  std_logic_vector(31 downto 0);
            avs_readdata                        : out std_logic_vector(31 downto 0);
            ins_irq                             : out std_logic;
            hm2_address                         : out std_logic_vector(13 downto 0);
            hm2_chipsel, hm2_read, hm2_write    : out std_logic;
            hm2_dataout                         : out std_logic_vector(31 downto 0);
            hm2_datain                          : in  std_logic_vector(31 downto 0);
            hm2_int_in                          : in  std_logic
        );
    end component hm2_bus_bridge;
begin
    u : hm2_bus_bridge
        port map (
            clk => clk, reset_n => i(82), avs_chipselect => i(81), avs_read => i(80), avs_write => i(79),
            avs_address => i(78 downto 65), avs_writedata => i(64 downto 33), hm2_datain => i(32 downto 1),
            hm2_int_in => i(0),
            avs_readdata => o(81 downto 50), ins_irq => o(49), hm2_address => o(48 downto 35),
            hm2_chipsel => o(34), hm2_read => o(33), hm2_write => o(32), hm2_dataout => o(31 downto 0));
end architecture sim;

-- i = ce d a3 a2 a1 a0; o = SRL16E INIT 0000, SRL16E INIT A5C3, hm2_srl16 INIT A5C3
-- The component is declared and used as in the HostMot2 sources, which use INIT 0000 only.
library ieee;
use ieee.std_logic_1164.all;
entity dut_srl16 is
    port (clk : in std_logic; i : in std_logic_vector(5 downto 0); o : out std_logic_vector(2 downto 0));
end entity dut_srl16;
architecture sim of dut_srl16 is
    component SRL16E
        generic (INIT : bit_vector);
        port (D, CE, CLK, A0, A1, A2, A3 : in std_logic; Q : out std_logic);
    end component;
begin
    u0 : SRL16E generic map (x"0000")
        port map (D => i(4), CE => i(5), CLK => clk, A0 => i(0), A1 => i(1), A2 => i(2), A3 => i(3), Q => o(2));
    u1 : SRL16E generic map (x"A5C3")
        port map (D => i(4), CE => i(5), CLK => clk, A0 => i(0), A1 => i(1), A2 => i(2), A3 => i(3), Q => o(1));
    u2 : entity work.hm2_srl16 generic map (INIT => x"A5C3")
        port map (clk => clk, ce => i(5), d => i(4), tap => i(3 downto 0), q => o(0));
end architecture sim;

-- i = rst_n request; o = pulse with WIDTH 32, 6, 2, 1
library ieee;
use ieee.std_logic_1164.all;
entity dut_pulse is
    port (clk : in std_logic; i : in std_logic_vector(1 downto 0); o : out std_logic_vector(3 downto 0));
end entity dut_pulse;
architecture sim of dut_pulse is
    type widths_t is array (3 downto 0) of positive;
    constant WIDTHS : widths_t := (32, 6, 2, 1);
begin
    g : for n in WIDTHS'range generate
        u : entity work.reset_pulse generic map (WIDTH => WIDTHS(n))
            port map (clk => clk, rst_n => i(1), request => i(0), pulse => o(n));
    end generate g;
end architecture sim;
