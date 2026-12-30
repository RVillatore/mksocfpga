-- SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
--
-- Copyright (C) 2026 MeLLo and contributors
--
-- Disjunctive dual licence: you may use this file under either the GNU General Public License,
-- version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
-- License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
--
-- reset_pulse: one pulse of WIDTH clocks for each rising edge of request.
--
-- Made for the reset requests to the HPS. The HPS answers a request by asserting its own reset
-- output, which is rst_n here, so:
--   - a running pulse always completes, whatever rst_n does;
--   - no pulse starts while rst_n is low (nor in the two clocks after its release, synchroniser);
--   - the level of request is followed during reset too: a request that is still high when the reset
--     ends is not a new edge. Otherwise one request would reset the HPS again and again.
-- An edge during a running pulse is ignored. A request that is high at configuration is no edge.
-- request must be synchronous to clk. pulse comes from a register and starts with the clock edge
-- that first samples request high.

library ieee;
use ieee.std_logic_1164.all;

entity reset_pulse is
    generic (
        WIDTH : positive
    );
    port (
        clk     : in  std_logic;
        rst_n   : in  std_logic;
        request : in  std_logic;
        pulse   : out std_logic
    );
end entity reset_pulse;

architecture rtl of reset_pulse is
    signal enable    : std_logic_vector(1 downto 0)    := "00";
    signal previous  : std_logic                       := '1';
    signal active    : std_logic                       := '0';
    signal remaining : natural range 0 to WIDTH - 1    := 0;
begin

    pulse <= active;

    -- asynchronous reset, released synchronously to clk
    sync_reset : process (clk, rst_n)
    begin
        if rst_n = '0' then
            enable <= "00";
        elsif rising_edge(clk) then
            enable <= enable(0) & '1';
        end if;
    end process sync_reset;

    -- no reset on purpose, see above
    generate_pulse : process (clk)
    begin
        if rising_edge(clk) then
            previous <= request;
            if active = '1' then
                if remaining = 0 then
                    active <= '0';
                else
                    remaining <= remaining - 1;
                end if;
            elsif enable(1) = '1' and request = '1' and previous = '0' then
                active    <= '1';
                remaining <= WIDTH - 1;
            end if;
        end if;
    end process generate_pulse;

end architecture rtl;
