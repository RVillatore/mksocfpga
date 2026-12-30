-- SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
--
-- Copyright (C) 2026 MeLLo and contributors
--
-- Disjunctive dual licence: you may use this file under either the GNU General Public License,
-- version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
-- License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
--
-- hm2_srl16: 16-bit shift register with clock enable and a selectable tap, the function AMD
-- documents for its SRL16E primitive (UG953). With ce = 1 a rising clock edge moves d into stage 0
-- and every stage into the next one. q is stage number tap, without a clock. INIT(n) is the content
-- of stage n after configuration. There is no reset.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity hm2_srl16 is
    generic (
        INIT : bit_vector(15 downto 0) := x"0000"
    );
    port (
        clk : in  std_logic;
        ce  : in  std_logic;
        d   : in  std_logic;
        tap : in  std_logic_vector(3 downto 0);
        q   : out std_logic
    );
end entity hm2_srl16;

architecture rtl of hm2_srl16 is
    signal stage : std_logic_vector(15 downto 0) := to_stdlogicvector(INIT);
begin

    process (clk)
    begin
        if rising_edge(clk) then
            if ce = '1' then
                stage <= stage(14 downto 0) & d;
            end if;
        end if;
    end process;

    q <= stage(to_integer(unsigned(tap)));

end architecture rtl;
