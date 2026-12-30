-- SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
--
-- Copyright (C) 2026 MeLLo and contributors
--
-- Disjunctive dual licence: you may use this file under either the GNU General Public License,
-- version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
-- License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
--
-- Entity SRL16E for the Cyclone V: the HostMot2 sources instantiate a component of this name, with
-- these ports and this generic. The function is in hm2_srl16.vhd.

library ieee;
use ieee.std_logic_1164.all;

entity SRL16E is
    generic (
        INIT : bit_vector(15 downto 0) := x"0000"
    );
    port (
        D   : in  std_logic;
        CE  : in  std_logic;
        CLK : in  std_logic;
        A0  : in  std_logic;
        A1  : in  std_logic;
        A2  : in  std_logic;
        A3  : in  std_logic;
        Q   : out std_logic
    );
end entity SRL16E;

architecture rtl of SRL16E is
    signal tap : std_logic_vector(3 downto 0);
begin

    tap <= A3 & A2 & A1 & A0;

    shift : entity work.hm2_srl16
        generic map (INIT => INIT)
        port map (clk => CLK, ce => CE, d => D, tap => tap, q => Q);

end architecture rtl;
