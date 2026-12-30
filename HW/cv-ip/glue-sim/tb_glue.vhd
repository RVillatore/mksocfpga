-- SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
--
-- Copyright (C) 2026 MeLLo and contributors
--
-- Disjunctive dual licence: you may use this file under either the GNU General Public License,
-- version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
-- License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
--
-- Applies a vector file of gen_vectors.py to one of the blocks of duts_new.vhd and compares.
-- Each line: inputs applied 2 ns after a rising edge of the 50 MHz clock, outputs compared 1 ns
-- before the next one. Last message: "RESULT: PASS" or "RESULT: FAIL".

library ieee;
use ieee.std_logic_1164.all;
use std.env.all;
use std.textio.all;

entity tb_glue is
    generic (
        BLOCK_NAME : string;            -- bridge, srl16 or pulse; reads <BLOCK_NAME>.vec
        STRICT     : boolean := true    -- false: compare only the bits the system uses (MASK 1)
    );
end entity tb_glue;

architecture sim of tb_glue is
    function pick(bridge, srl16, pulse : natural) return natural is
    begin
        if BLOCK_NAME = "bridge" then return bridge; end if;
        if BLOCK_NAME = "srl16" then return srl16; end if;
        if BLOCK_NAME = "pulse" then return pulse; end if;
        report "unknown block " & BLOCK_NAME severity failure;
        return 0;
    end function pick;

    constant N_IN  : natural := pick(83, 6, 2);
    constant N_OUT : natural := pick(82, 3, 4);

    signal clk : std_logic := '0';
    signal i   : std_logic_vector(N_IN - 1 downto 0) := (others => '1');
    signal o   : std_logic_vector(N_OUT - 1 downto 0);
begin

    b : if BLOCK_NAME = "bridge" generate
        u : entity work.dut_bridge port map (clk, i, o);
    end generate b;
    s : if BLOCK_NAME = "srl16" generate
        u : entity work.dut_srl16 port map (clk, i, o);
    end generate s;
    p : if BLOCK_NAME = "pulse" generate
        u : entity work.dut_pulse port map (clk, i, o);
    end generate p;

    main : process
        file f            : text open read_mode is BLOCK_NAME & ".vec";
        variable l        : line;
        variable inp      : string(1 to N_IN);
        variable exp, msk : string(1 to N_OUT);
        variable sep      : character;
        variable n, checked, bad_lines : natural := 0;
        variable bad      : boolean;

        function to_sl(c : character) return std_logic is
        begin
            if c = '1' then return '1'; end if;
            assert c = '0' report "bad character in vector file" severity failure;
            return '0';
        end function to_sl;
    begin
        while not endfile(f) loop
            readline(f, l);
            if l(l'left) = '#' then
                report l.all;
                next;
            end if;
            n := n + 1;
            read(l, inp); read(l, sep); read(l, exp); read(l, sep); read(l, msk);
            wait for 2 ns;
            for k in inp'range loop
                i(N_IN - k) <= to_sl(inp(k));
            end loop;
            wait for 17 ns;
            bad := false;
            for k in exp'range loop
                if exp(k) /= '-' and (STRICT or msk(k) = '1') then
                    checked := checked + 1;
                    if o(N_OUT - k) /= to_sl(exp(k)) then
                        bad := true;
                        if bad_lines < 10 then
                            report "FAIL line " & integer'image(n) & " output bit " & integer'image(N_OUT - k)
                                & ": " & std_logic'image(o(N_OUT - k)) & ", expected " & exp(k);
                        end if;
                    end if;
                end if;
            end loop;
            if bad then bad_lines := bad_lines + 1; end if;
            wait for 1 ns;
            clk <= '1', '0' after 10 ns;
        end loop;
        report BLOCK_NAME & ": " & integer'image(n) & " clocks, " & integer'image(checked) & " bits compared, "
            & integer'image(bad_lines) & " clocks wrong, strict " & boolean'image(STRICT);
        if n > 0 and checked > 0 and bad_lines = 0 then
            report "RESULT: PASS";
        else
            report "RESULT: FAIL";
        end if;
        finish;
    end process main;

end architecture sim;
