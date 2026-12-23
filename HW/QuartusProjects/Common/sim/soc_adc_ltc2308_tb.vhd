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
-- Self-check testbench of soc_adc_ltc2308 (VHDL-2008). Not part of any Quartus project.
--
-- - An LTC2308 behavioural model with the timing of the LTC2308 datasheet (rev C, Timing
--   Characteristics p.4-5, Timing and Control p.15, Figures 8/9): tCONV 1.6 us (max, the model
--   always takes it), tACQ >= 240 ns from the 7th SCK rising edge to CONVST rising, tWHCONV
--   >= 20 ns, CONVST back low within 40 ns of its rising edge ("for best performance", p.15),
--   tWLCONVST >= 410 ns, tHCONVST >= 20 ns, no CONVST edge or SCK during a conversion, CONVST
--   low when the conversion ends (else nap), tWHCLK/tWLCLK >= 10 ns, 12 SCK per frame, tCYC
--   >= 2 us, tSUDI 0 / tHD 2.5 ns, SDO high-Z ('Z') while converting, MSB 15 ns (ten) after the
--   conversion ends, undefined ('X') from thDO 4 ns to tdDO 12.5 ns after each SCK falling edge.
--   The 6-bit input word applies to the next conversion (p.11); anything but single-ended
--   unipolar awake is an error; channel decode per Table 1 (p.11). Every conversion is logged
--   (channel, code) so the checker knows which code each word must carry.
-- - A bus master with hm2reg_io timing: address 2 clocks before the strobe; read strobe 3
--   clocks, the read value is the block output in read clock 2 (hm2reg_io registers it there);
--   a data word must not change in clocks 2..3 (a status word may: done can rise); write strobe
--   1 clock, one clock after slave_write, address held. Burst reads with rd low for only 1 or 2
--   clocks between reads.
-- - Driver sequences: power-up status, probe (num echo), kick (0x100, 0x101), poll done,
--   9 data reads routed by tag, 20 back-to-back runs, fixed channel, restart during a run,
--   start without an edge, num = 0, num > 8 (12, 16), teardown write 0, other pages read 0 with
--   sel 0, writes and reads to other pages change nothing, aliased addresses in the page, data
--   reads during a run (no sample lost or repeated), and a restart sweep: the second start edge
--   at every clock over two frames of the first run and around its end, each run checked against
--   the conversion log (no old-run sample, no wrong tag), with coverage counters for the two
--   same-clock races (start edge as the engine starts a frame / as the last sample is stored).
-- Prints "ADC2A_TB PASS" or "ADC2A_TB FAIL <n>".

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity soc_adc_ltc2308_tb is
    generic (
        -- initial value of the ADC pins as the testbench sees them before the block drives them:
        -- 'U' (default) or '0'; the block must give clean low idle levels either way
        SIG_INIT : std_logic := 'U'
    );
end entity;

architecture sim of soc_adc_ltc2308_tb is

    constant TCLK      : time := 20 ns;
    constant T_CONV    : time := 1600 ns;
    constant T_ACQ     : time := 240 ns;
    constant T_WHCONV  : time := 20 ns;
    constant T_SCKHL   : time := 10 ns;
    constant T_CNVLOW  : time := 40 ns;    -- CONVST back low within 40 ns (best performance)
    constant T_WLCNV   : time := 410 ns;
    constant T_HCNV    : time := 20 ns;
    constant T_EN      : time := 15 ns;
    constant T_CYC     : time := 2000 ns;
    constant T_HDO     : time := 4 ns;
    constant T_DDO     : time := 12.5 ns;
    constant T_HD      : time := 2.5 ns;

    constant A_CTRL    : natural := 16#00C0#;
    constant A_DATA    : natural := 16#00C1#;
    constant A_OTHER   : natural := 16#0100#;   -- page 0x04: not the block
    constant RESERVED  : std_logic_vector(31 downto 0) := x"8FFFF000";

    signal clk     : std_logic := '0';
    signal reset_n : std_logic := '0';
    signal addr    : std_logic_vector(13 downto 0) := std_logic_vector(to_unsigned(A_OTHER, 14));
    signal rd, wr  : std_logic := '0';
    signal din     : std_logic_vector(31 downto 0) := (others => '0');
    signal dout    : std_logic_vector(31 downto 0);
    signal sel     : std_logic;
    signal convst, sck, sdi : std_logic := SIG_INIT;
    signal sdo     : std_logic := 'X';

    -- conversion log of the model
    type int_array is array (0 to 32767) of integer;
    signal hist_ch   : int_array := (others => -1);
    signal hist_code : int_array := (others => -1);
    signal conv_n    : natural := 0;
    signal last_code : int_array := (others => -1);   -- index = channel 0..7
    signal model_err : natural := 0;
    signal pin_err   : natural := 0;
    -- restart sweep coverage
    signal sweep_on   : boolean := false;
    signal second_edge : boolean := false;  -- the write in progress is the sweep's second edge
    signal sweep_d    : integer := 0;       -- d, plus 1000 in the end-of-run pass
    signal cov_fs     : natural := 0;   -- start edge in the clock CONVST rises (engine leaves idle)
    signal cov_before : natural := 0;   -- start edge while the old run is not done
    signal cov_after  : natural := 0;   -- start edge after the old run is done
    signal cov_race_d : integer := -1;  -- sweep index of the last edge before the old run's done

    signal tb_done   : boolean := false;
    signal relax     : boolean := false;   -- reset test: a cut frame is a note, not an error

begin

    clk <= not clk after TCLK / 2 when not tb_done;

    dut : entity work.soc_adc_ltc2308
        port map (
            clk => clk, reset_n => reset_n,
            addr => addr, rd => rd, wr => wr, din => din, dout => dout, sel => sel,
            adc_convst => convst, adc_sck => sck, adc_sdi => sdi, adc_sdo => sdo);

    ------------------------------------------------------------------------ LTC2308 model
    model : process
        variable converting  : boolean := false;
        variable conv_start  : time := 0 ns;
        variable t_rise      : time := -1 ms;   -- last CONVST rising
        variable t_mux       : time := -1 ms;   -- last change of the input selection
        variable t_sck_rise  : time := -1 ms;
        variable t_sck_fall  : time := -1 ms;
        variable t_sck7      : time := -1 ms;   -- 7th SCK rising of the last frame
        variable t_fall      : time := -1 ms;   -- last CONVST falling
        variable framed      : boolean := false;
        variable nsck        : natural := 0;     -- SCK rising edges in this frame
        variable inword      : std_logic_vector(5 downto 0) := (others => '0');
        variable pending     : std_logic_vector(5 downto 0) := "000000";
        variable active      : std_logic_vector(5 downto 0) := "000000";  -- power-up: not valid
        variable result      : std_logic_vector(11 downto 0) := (others => '0');
        variable ch, code, n : integer;
        variable errs        : natural := 0;

        procedure err(msg : string) is
        begin
            errs := errs + 1;
            model_err <= errs;
            report "MODEL ERROR at " & time'image(now) & ": " & msg severity error;
        end procedure;
    begin
        if converting then
            wait on convst, sck, sdi for T_CONV - (now - conv_start);
        else
            wait on convst, sck, sdi;
        end if;

        -- end of conversion (the wait timed out, or an edge came at the same time)
        if converting and now - conv_start >= T_CONV then
            converting := false;
            if convst = '1' then
                err("CONVST still high at the end of the conversion (nap mode)");
            end if;
            sdo <= 'X';                         -- bus enabled
            sdo <= transport result(11) after T_EN;   -- MSB, the next bits follow SCK falling edges
        end if;

        -- CONVST
        if rising_edge(convst) then          -- a real 0 -> 1 edge, not U -> 1 at time 0
            if converting then
                err("CONVST rising during a conversion");
            end if;
            if framed and nsck /= 12 then
                if relax then
                    report "model note: frame cut short by the reset test (" & integer'image(nsck)
                           & " SCK edges)";
                else
                    err("frame had " & integer'image(nsck) & " SCK edges, not 12");
                end if;
            end if;
            if now - t_sck7 < T_ACQ then
                err("tACQ (7th SCK rising to CONVST rising) " & time'image(now - t_sck7) & " < 240 ns");
            end if;
            if now - t_sck_fall < T_HCNV then
                err("tHCONVST " & time'image(now - t_sck_fall) & " < 20 ns");
            end if;
            if framed and now - t_fall < T_WLCNV then
                err("tWLCONVST " & time'image(now - t_fall) & " < 410 ns");
            end if;
            if now - t_rise < T_CYC then
                err("throughput: frame " & time'image(now - t_rise) & " < 2 us");
            end if;
            if sck /= '0' then
                err("SCK high at CONVST rising");
            end if;
            -- convert with the selection made by the previous frame
            if active(5) = '1' and active(1) = '1' and active(0) = '0' then
                ch := to_integer(unsigned'(active(3) & active(2) & active(4)));  -- S1 S0 O/S = ch(2 downto 0)
                n := conv_n;
                code := (ch * 16#123# + n * 16#05B# + 16#801#) mod 4096;
            else
                if conv_n > 0 then
                    err("input word " & to_string(active) & " is not single-ended unipolar awake");
                end if;
                ch := -1;   -- power-up selection, result must be discarded by the block
                n := conv_n;
                code := 16#EEE#;
            end if;
            hist_ch(n) <= ch;
            hist_code(n) <= code;
            if ch >= 0 then
                last_code(ch) <= code;
            end if;
            conv_n <= n + 1;
            result := std_logic_vector(to_unsigned(code, 12));
            converting := true;
            conv_start := now;
            t_rise := now;
            framed := true;
            nsck := 0;
            sdo <= 'Z';
        elsif falling_edge(convst) then
            if now - t_rise < T_WHCONV then
                err("CONVST high " & time'image(now - t_rise) & " < 20 ns");
            end if;
            if now - t_rise > T_CNVLOW then
                err("CONVST high " & time'image(now - t_rise) & " > 40 ns (datasheet: back low within 40 ns)");
            end if;
            t_fall := now;
        end if;

        -- SCK
        if rising_edge(sck) then
            if converting then
                err("SCK rising during a conversion");
            end if;
            if now - t_sck_fall < T_SCKHL then
                err("SCK low time too short");
            end if;
            if sdi'event then
                err("SDI changed at SCK rising (tSUDI 0)");
            end if;
            t_sck_rise := now;
            if nsck = 6 then
                t_sck7 := now;
            end if;
            if nsck < 6 then
                inword := inword(4 downto 0) & sdi;
                if nsck = 5 then
                    pending := inword;
                end if;
            end if;
            nsck := nsck + 1;
        elsif falling_edge(sck) then
            if now - t_sck_rise < T_SCKHL then
                err("SCK high time too short");
            end if;
            t_sck_fall := now;
            if nsck >= 1 and nsck <= 11 then
                sdo <= transport 'X' after T_HDO;
                sdo <= transport result(11 - nsck) after T_DDO;
            elsif nsck = 12 then
                sdo <= transport 'Z' after T_HDO;
                active := pending;   -- the input word selects the next conversion
                t_mux := now;
            end if;
        end if;

        -- SDI hold after SCK rising
        if sdi'event and now - t_sck_rise < T_HD then
            err("SDI changed " & time'image(now - t_sck_rise) & " after SCK rising");
        end if;
    end process;

    ------------------------------------------------------------------------ stimulus / checker
    stim : process
        variable fails : natural := 0;
        variable v, w  : std_logic_vector(31 downto 0);
        variable words : int_array;
        variable n0    : natural;
        variable t0    : time;
        variable k     : natural;

        procedure fail(msg : string) is
        begin
            fails := fails + 1;
            report "FAIL: " & msg severity error;
        end procedure;

        procedure check(ok : boolean; name : string; msg : string := "") is
        begin
            if ok then
                report "ok " & name;
            else
                fail(name & " " & msg);
            end if;
        end procedure;

        procedure idle(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk);
            end loop;
        end procedure;

        procedure bus_write(a : natural; d : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            addr <= std_logic_vector(to_unsigned(a, 14));
            idle(2);                 -- setup 2
            idle(1);                 -- slave_write clock (hm2reg_io registers it)
            wr  <= '1';              -- con_write_out and con_dataout, one clock later
            din <= d;
            wait until rising_edge(clk);
            wr  <= '0';
            din <= x"DEADBEEF";
            idle(1);                 -- rest of hold 2
            addr <= std_logic_vector(to_unsigned(A_OTHER, 14));
        end procedure;

        procedure bus_read(a : natural; d : out std_logic_vector(31 downto 0)) is
            variable c2 : std_logic_vector(31 downto 0);
        begin
            wait until rising_edge(clk);
            addr <= std_logic_vector(to_unsigned(a, 14));
            idle(2);                 -- setup 2
            rd <= '1';
            wait until rising_edge(clk);   -- end of read clock 1
            wait until rising_edge(clk);   -- end of read clock 2
            c2 := dout;                    -- what hm2reg_io captures
            wait until rising_edge(clk);   -- end of read clock 3
            d := c2;
            if a mod 2 = 1 and c2 /= dout then
                fail("data word changed inside the read window at " & time'image(now));
            end if;
            rd <= '0';
            idle(2);                 -- hold
            addr <= std_logic_vector(to_unsigned(A_OTHER, 14));
        end procedure;

        procedure kick(num : natural; ctrl : std_logic_vector(31 downto 0)) is
        begin
            bus_write(A_DATA, std_logic_vector(to_unsigned(num, 32)));
            bus_write(A_CTRL, ctrl and x"FFFFFFFE");
            bus_write(A_CTRL, ctrl or x"00000001");
        end procedure;

        procedure wait_done(name : string; limit : time; took : out time) is
            variable s : std_logic_vector(31 downto 0);
            variable t : time := now;
        begin
            loop
                bus_read(A_CTRL, s);
                exit when s(0) = '1';
                if now - t > limit then
                    fail(name & " done not set within " & time'image(limit));
                    exit;
                end if;
                wait for 1 us;
            end loop;
            took := now - t;
        end procedure;

        function wtag(w : std_logic_vector(31 downto 0)) return integer is
        begin
            return to_integer(unsigned(w(30 downto 28)));
        end function;

        function wcode(w : std_logic_vector(31 downto 0)) return integer is
        begin
            return to_integer(unsigned(w(11 downto 0)));
        end function;

        function wok(w : std_logic_vector(31 downto 0)) return boolean is
        begin
            return not is_x(w) and (w and RESERVED) = x"00000000";
        end function;

        -- read nreads words; word i (i < nsamp) must be tag ch(i), code hist(n0 + 1 + i); the
        -- reads after the last sample repeat the last word
        procedure read_run(name : string; nsamp, nreads : natural; first : natural;
                           auto : boolean; fixed_ch : natural; by_last : boolean;
                           ra : natural := A_DATA; verbose : boolean := true) is
            variable w   : std_logic_vector(31 downto 0);
            variable ech : integer;
            variable ecode : integer;
            variable ok  : boolean := true;
            variable prev : std_logic_vector(31 downto 0) := (others => '0');
        begin
            for i in 0 to nreads - 1 loop
                bus_read(ra, w);
                if i < nsamp then
                    if auto then ech := i mod 8; else ech := fixed_ch; end if;
                    if by_last then
                        ecode := last_code(ech);
                    else
                        ecode := hist_code(first + i);
                        if hist_ch(first + i) /= ech then
                            fail(name & ": model converted channel " & integer'image(hist_ch(first + i))
                                 & " for sample " & integer'image(i));
                            ok := false;
                        end if;
                    end if;
                    if not wok(w) or wtag(w) /= ech or wcode(w) /= ecode then
                        fail(name & ": read " & integer'image(i) & " = 0x" & to_hstring(w)
                             & ", want tag " & integer'image(ech) & " code 0x"
                             & to_hstring(to_unsigned(ecode, 12)));
                        ok := false;
                    end if;
                    prev := w;
                else
                    if w /= prev or w = x"00000000" then
                        fail(name & ": extra read " & integer'image(i) & " = 0x" & to_hstring(w)
                             & ", want the last word 0x" & to_hstring(prev));
                        ok := false;
                    end if;
                end if;
            end loop;
            if verbose or not ok then
                check(ok, name);
            end if;
        end procedure;

        -- n data reads at the same address with rd low for only gap clocks between them;
        -- word i must be sample i of the run just done (conversion log from first)
        procedure burst(name : string; gap, n : natural; first : natural) is
            variable w, prev : std_logic_vector(31 downto 0) := (others => '0');
            variable ok : boolean := true;
        begin
            wait until rising_edge(clk);
            addr <= std_logic_vector(to_unsigned(A_DATA, 14));
            idle(2);
            for i in 0 to n - 1 loop
                rd <= '1';
                wait until rising_edge(clk);
                wait until rising_edge(clk);
                w := dout;
                wait until rising_edge(clk);
                if w /= dout then
                    ok := false;
                    fail(name & ": data word changed inside the read window");
                end if;
                rd <= '0';
                idle(gap);
                if i < 8 then
                    if not wok(w) or wtag(w) /= i or wcode(w) /= hist_code(first + i) then
                        ok := false;
                        fail(name & ": read " & integer'image(i) & " = 0x" & to_hstring(w));
                    end if;
                    prev := w;
                elsif w /= prev then
                    ok := false;
                    fail(name & ": extra read " & integer'image(i) & " = 0x" & to_hstring(w));
                end if;
            end loop;
            idle(2);
            addr <= std_logic_vector(to_unsigned(A_OTHER, 14));
            check(ok, name);
        end procedure;

        variable took : time;
        variable got  : int_array;
        variable ngot : natural;
        variable prevw : std_logic_vector(31 downto 0);
        variable okv  : boolean;
        variable s0   : std_logic_vector(31 downto 0);
        variable f0   : natural;
        variable tmax : time := 0 ns;
    begin
        reset_n <= '0';
        idle(5);
        reset_n <= '1';
        idle(5);

        -- power-up state and decode
        bus_read(A_CTRL, v);
        check(v = x"00000001", "reset-status", "0x" & to_hstring(v));
        bus_read(A_DATA, v);
        check(v = x"00000000", "reset-data-0", "0x" & to_hstring(v));
        bus_read(A_OTHER, v);
        check(v = x"00000000", "other-page-reads-0", "0x" & to_hstring(v));
        wait until rising_edge(clk);
        check(sel = '0', "other-page-sel-0");
        check(conv_n = 0 and convst = '0' and sck = '0', "idle-after-reset");

        -- probe: num echo
        bus_write(A_DATA, x"00000008");
        bus_read(A_CTRL, v);
        check(v = x"00080001", "probe-echo", "0x" & to_hstring(v));
        check(((unsigned(v) srl 16) and x"00000FFF") = 8, "probe-num-field");

        -- kick: done drops at once
        n0 := conv_n;
        kick(8, x"00000100");
        bus_read(A_CTRL, v);
        check(v = x"00080000", "kick-busy", "0x" & to_hstring(v));
        wait_done("run1", 100 us, took);
        report "run1: done after " & time'image(took);
        check(conv_n = n0 + 9, "run1-9-conversions", integer'image(conv_n - n0));
        read_run("run1-9-reads", 8, 9, n0 + 1, true, 0, false);

        -- 20 back-to-back runs as the driver does them
        for r in 1 to 20 loop
            n0 := conv_n;
            t0 := now;
            kick(8, x"00000100");
            wait_done("loop", 100 us, took);
            if took > tmax then tmax := took; end if;
            read_run("loop-run-" & integer'image(r), 8, 9, n0 + 1, true, 0, false);
        end loop;
        report "longest kick-to-done seen by polling: " & time'image(tmax);

        -- run time measured without polling gaps: wait on the done bit directly
        kick(8, x"00000100");
        t0 := now;
        loop
            bus_read(A_CTRL, v);
            exit when v(0) = '1';
            exit when now - t0 > 100 us;
        end loop;
        report "RUN_TIME 8 samples: " & time'image(now - t0) & " (kick write to done read)";
        check(now - t0 < 32 us, "run-time-under-32us", time'image(now - t0));
        read_run("timed-run", 8, 9, conv_n - 8, true, 0, false);

        -- fixed channel
        n0 := conv_n;
        kick(3, x"00000050");
        bus_read(A_CTRL, v);
        check(v = x"00030050", "fixed-busy-status", "0x" & to_hstring(v));
        wait_done("fixed", 100 us, took);
        check(conv_n = n0 + 4, "fixed-4-conversions", integer'image(conv_n - n0));
        read_run("fixed-ch5", 3, 5, n0 + 1, false, 5, false);

        -- restart during a run (timeout re-kick)
        kick(8, x"00000100");
        wait for 7 us;
        kick(8, x"00000100");
        wait_done("restart", 100 us, took);
        read_run("restart", 8, 9, 0, true, 0, true);

        -- restart in the middle of a transfer, many offsets
        for off in 0 to 15 loop
            kick(8, x"00000100");
            wait for 1.8 us + off * 220 ns;
            kick(8, x"00000100");
            wait_done("restart-off", 100 us, took);
            read_run("restart-off-" & integer'image(off), 8, 9, 0, true, 0, true);
        end loop;

        -- start written as 1 again: no edge, no run
        n0 := conv_n;
        bus_write(A_CTRL, x"00000101");
        wait for 10 us;
        bus_read(A_CTRL, v);
        check(v(0) = '1' and conv_n = n0, "no-edge-no-run");

        -- num = 0: done at once, no conversions, data repeats the last word
        bus_read(A_DATA, w);
        n0 := conv_n;
        kick(0, x"00000100");
        bus_read(A_CTRL, v);
        check(v = x"00000001", "num0-done", "0x" & to_hstring(v));
        wait for 10 us;
        bus_read(A_DATA, v);
        check(conv_n = n0 and v = w and v /= x"00000000", "num0-no-run", "0x" & to_hstring(v));

        -- num = 12: 13 frames, the first 8 samples stored
        n0 := conv_n;
        kick(12, x"00000100");
        wait_done("num12", 100 us, took);
        check(conv_n = n0 + 13, "num12-13-conversions", integer'image(conv_n - n0));
        read_run("num12", 8, 10, n0 + 1, true, 0, false);

        -- num = 16: 17 frames, the first 8 samples stored, reads past them repeat sample 7
        n0 := conv_n;
        kick(16, x"00000100");
        wait_done("num16", 200 us, took);
        check(conv_n = n0 + 17, "num16-17-conversions", integer'image(conv_n - n0));
        read_run("num16", 8, 12, n0 + 1, true, 0, false);
        bus_write(A_DATA, x"00000008");

        -- teardown write 0: nothing starts, status keeps num, done stays
        n0 := conv_n;
        bus_write(A_CTRL, x"00000000");
        wait for 10 us;
        bus_read(A_CTRL, v);
        check(v = x"00080001" and conv_n = n0, "teardown", "0x" & to_hstring(v));

        -- after teardown the driver can load again: probe, kick, run
        bus_write(A_DATA, x"00000008");
        bus_read(A_CTRL, v);
        check(v = x"00080001", "reload-probe", "0x" & to_hstring(v));
        n0 := conv_n;
        kick(8, x"00000100");
        wait_done("reload", 100 us, took);
        read_run("reload-run", 8, 9, n0 + 1, true, 0, false);

        -- reset in the middle of a run
        kick(8, x"00000100");
        wait for 5 us;
        relax <= true;
        reset_n <= '0';
        idle(3);
        reset_n <= '1';
        idle(3);
        bus_read(A_CTRL, v);
        check(v = x"00000001", "reset-mid-run-status", "0x" & to_hstring(v));
        wait for 10 us;
        n0 := conv_n;
        bus_write(A_DATA, x"00000008");
        kick(8, x"00000100");
        wait_done("after-reset", 100 us, took);
        read_run("after-reset-run", 8, 9, 0, true, 0, true);
        relax <= false;

        -- burst reads with the minimal gap (rd low 1 clock, then 2 clocks)
        for gap in 1 to 2 loop
            n0 := conv_n;
            kick(8, x"00000100");
            wait_done("burst", 100 us, took);
            burst("burst-gap-" & integer'image(gap), gap, 10, n0 + 1);
        end loop;

        -- writes and reads to other pages change nothing (no kick, no pop, num kept)
        n0 := conv_n;
        kick(8, x"00000100");
        wait_done("other-pages", 100 us, took);
        f0 := n0 + 1;
        bus_read(A_DATA, w);
        bus_read(A_DATA, v);
        check(wok(w) and wtag(w) = 0 and wtag(v) = 1, "other-pages-first-2");
        bus_read(A_CTRL, s0);
        okv := true;
        for pg in 0 to 255 loop
            if pg /= 3 and (pg < 8 or pg mod 37 = 0 or pg = 255) then
                bus_write(pg * 64 + 1, x"00000005");
                bus_write(pg * 64, x"00000100");
                bus_write(pg * 64, x"00000101");
                bus_write(pg * 64 + 63, x"00000101");
                bus_read(pg * 64 + 1, v);
                if v /= x"00000000" then okv := false; end if;
                bus_read(pg * 64 + 33, v);
                if v /= x"00000000" then okv := false; end if;
            end if;
        end loop;
        bus_read(A_CTRL, v);
        check(okv and v = s0 and conv_n = n0 + 9, "other-pages-no-effect",
              "status 0x" & to_hstring(v) & " was 0x" & to_hstring(s0));
        okv := true;
        for i in 2 to 8 loop
            bus_read(A_DATA, w);
            if i <= 7 and (wtag(w) /= i or wcode(w) /= hist_code(f0 + i)) then okv := false; end if;
            if i = 8 and (wtag(w) /= 7 or wcode(w) /= hist_code(f0 + 7)) then okv := false; end if;
        end loop;
        check(okv, "other-pages-no-pop");

        -- aliased addresses: addr(5 downto 1) is not decoded, the page holds 32 copies of the pair
        bus_write(16#00FF#, x"00000005");                  -- num through a data alias
        bus_read(16#00FE#, v);                             -- status through a control alias
        check(v = x"00050001", "alias-num-status", "0x" & to_hstring(v));
        n0 := conv_n;
        bus_write(16#00C3#, x"00000008");
        bus_write(16#00E2#, x"00000100");
        bus_write(16#00DC#, x"00000101");
        wait_done("alias", 100 us, took);
        check(conv_n = n0 + 9, "alias-kick", integer'image(conv_n - n0));
        read_run("alias-reads", 8, 9, n0 + 1, true, 0, false, 16#00E5#);

        -- data reads during a run: every sample exactly once, in order, then the last repeats
        bus_read(A_DATA, prevw);                          -- buffer empty: the last word, no pop
        n0 := conv_n;
        kick(8, x"00000100");
        ngot := 0;
        okv := true;
        loop
            bus_read(A_DATA, w);
            if not wok(w) then okv := false; end if;
            if wok(w) and ((ngot = 0 and w /= prevw) or (ngot > 0 and w /= std_logic_vector(to_unsigned(got(ngot - 1), 32)))) then
                got(ngot) := to_integer(unsigned(w));
                ngot := ngot + 1;
            end if;
            bus_read(A_CTRL, v);
            exit when v(0) = '1' or ngot > 8;
            wait for 1.3 us;
        end loop;
        for i in 1 to 9 loop
            bus_read(A_DATA, w);
            if not wok(w) then okv := false; end if;
            if wok(w) and ((ngot = 0 and w /= prevw) or (ngot > 0 and w /= std_logic_vector(to_unsigned(got(ngot - 1), 32)))) then
                got(ngot) := to_integer(unsigned(w));
                ngot := ngot + 1;
            end if;
        end loop;
        if ngot /= 8 then
            okv := false;
        else
            for i in 0 to 7 loop
                w := std_logic_vector(to_unsigned(got(i), 32));
                if wtag(w) /= i or wcode(w) /= hist_code(n0 + 1 + i) then okv := false; end if;
            end loop;
        end if;
        check(okv, "reads-during-run", integer'image(ngot) & " distinct words");

        -- M1: restart sweep. First run started, start written back to 0 (no abort), then the
        -- second start edge d clocks later: d over two frames of the first run, then around its
        -- end. Each second run is checked against the conversion log: its 8 samples are the last
        -- 8 conversions, channels 0..7 (no old-run sample, no wrong tag).
        f0 := fails;
        sweep_on <= true;
        for pass in 0 to 1 loop
            for dd in 0 to 2 * 155 + 4 loop
                if pass = 0 or dd <= 70 then
                    kick(8, x"00000100");
                    bus_write(A_CTRL, x"00000100");
                    if pass = 0 then idle(dd); else idle(1355 + dd); end if;
                    n0 := conv_n;
                    sweep_d <= dd + 1000 * pass;
                    second_edge <= true;
                    bus_write(A_CTRL, x"00000101");
                    second_edge <= false;
                    wait_done("sweep", 100 us, took);
                    if conv_n - n0 > 11 then
                        fail("sweep d=" & integer'image(dd) & ": " & integer'image(conv_n - n0) & " conversions");
                    end if;
                    read_run("sweep-" & integer'image(pass) & "-" & integer'image(dd), 8, 9, conv_n - 8,
                             true, 0, false, A_DATA, false);
                end if;
            end loop;
        end loop;
        sweep_on <= false;
        wait until rising_edge(clk);
        report "sweep coverage: start edge as a frame starts " & integer'image(cov_fs)
               & ", with the old run not done " & integer'image(cov_before)
               & ", after it was done " & integer'image(cov_after)
               & ", last clock before done " & integer'image(cov_race_d);
        check(fails = f0, "restart-sweep-all-clocks", integer'image(fails - f0) & " failures");
        check(cov_fs >= 2, "sweep-covers-frame-start-race", integer'image(cov_fs));
        check(cov_before > 0 and cov_after > 0, "sweep-covers-end-of-run-race");

        check(model_err = 0, "model-timing-checks", integer'image(model_err) & " model errors");
        check(pin_err = 0, "pins-low-in-reset-and-defined", integer'image(pin_err) & " pin errors");

        if fails = 0 and model_err = 0 then
            report "ADC2A_TB PASS";
        else
            report "ADC2A_TB FAIL " & integer'image(fails + model_err) severity error;
        end if;
        tb_done <= true;
        wait for 100 ns;
        finish;
    end process;

    -- coverage of the restart sweep: classify each second start edge
    cov : process
        alias dut_done is <<signal .soc_adc_ltc2308_tb.dut.done : std_logic>>;
    begin
        wait until rising_edge(clk);
        if sweep_on and wr = '1' and addr = std_logic_vector(to_unsigned(A_CTRL, 14)) and din(0) = '1'
           and second_edge then
            if dut_done = '1' then
                cov_after <= cov_after + 1;
            else
                cov_before <= cov_before + 1;
                if sweep_d >= 1000 then
                    cov_race_d <= sweep_d - 1000;
                end if;
            end if;
            wait for 1 ns;
            if convst = '1' and convst'last_event <= 1 ns then
                cov_fs <= cov_fs + 1;
            end if;
        end if;
    end process;

    -- CONVST and SCK idle low during reset and from the first clock on (no nap at power-up)
    idle_low : process (clk)
        variable seen_clk : boolean := false;
        variable low_n    : natural := 0;   -- clock edges seen with reset_n low
    begin
        if rising_edge(clk) then
            if reset_n = '0' then low_n := low_n + 1; else low_n := 0; end if;
            -- from the 2nd edge in reset on: the 1st edge with reset_n low loads the reset values
            if seen_clk and low_n >= 2 and (convst /= '0' or sck /= '0' or sdi /= '0') then
                report "FAIL: ADC pins not low during reset at " & time'image(now) severity error;
                pin_err <= pin_err + 1;
            end if;
            if now > 0 ns and (is_x(convst) or is_x(sck) or is_x(sdi)) then
                report "FAIL: ADC pins undefined at " & time'image(now) severity error;
                pin_err <= pin_err + 1;
            end if;
            seen_clk := true;
        end if;
    end process;

    watchdog : process
    begin
        wait for 200 ms;
        report "ADC2A_TB FAIL watchdog" severity failure;
    end process;

end architecture sim;
