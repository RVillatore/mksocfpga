-- SPDX-License-Identifier: GPL-2.0-or-later
-- Copyright (C) 2026 MeLLo and contributors
--
-- Testbench of the smart-serial clock: sserial_clk.v (with the Intel simulation models of the PLL and of the
-- clock buffer) drives HW/hm2/sserialwa.vhd, unmodified, with its real firmware (sslbprom.vhd).
-- The host side repeats the register accesses of the LinuxCNC driver. No remote card is connected: the
-- receive lines stay idle.
--
-- Checks (one PASS/FAIL line each, RESULT line at the end):
--   C1 no edge of the smart-serial clock before the PLL has been locked for LOCK_CYCLES bus clocks, then full pulses,
--      417 ps after the edges of the bus clock (the phase shift of sserial_clk.v)
--   C2 the 2048 firmware words read back through the host port equal the source file (before the commands)
--   C3 the driver's start sequence: reset, clear, firmware version, stop all; with START_ALL also the start of all
--      channels in setup mode (without cards the firmware waits for its time-outs: a very long simulation)
--   C4 COMMANDS cyclic commands: every one is cleared, exactly once
--   C5 the firmware words again, after the commands
--   C6 the ROM address meets setup and hold at every edge of the ROM clock, see below
--   C7 lock lost: the clock stops and does not come back when the lock returns
--
-- C6: an RTL simulation has no delays, so they are given as generics, taken from the timing report of
-- a compiled layout: LOW_PS and MED_PS are the arrival times of the two clocks at the registers, DMIN_PS and
-- DMAX_PS the shortest and longest delay from the clock of the command register to the ROM address inputs. A change
-- made by the asynchronous clear comes later by AMIN_PS to AMAX_PS, the delay from clkmed to the clear. TSU_PS and TH_PS the setup and hold times there. The monitor then checks every
-- change of the address that really happens, including those made by the asynchronous clear. It does not
-- replace the timing analysis, and corruption of a block RAM is not modelled.
--
-- FREE_PS > 0 replaces the PLL clock by a free-running clock of that period (the relation the block had with
-- an HPS clock). C6 is then expected to fail; it shows that the monitor sees violations. C1 and C7 are skipped.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
library modelsim_lib;
use modelsim_lib.util.all;

entity tb_sserial_clk is
    generic (
        LOW_PS   : integer := 5000;
        MED_PS   : integer := 2000;     -- without the phase shift, which is in the clock itself
        DMIN_PS  : integer := 300;
        DMAX_PS  : integer := 4000;
        AMIN_PS  : integer := 1300;
        AMAX_PS  : integer := 5000;
        TSU_PS   : integer := 200;
        TH_PS    : integer := 300;
        FREE_PS  : integer := 0;
        START_ALL : boolean := false;
        COMMANDS : integer := 2000
    );
end entity tb_sserial_clk;

architecture sim of tb_sserial_clk is
    constant PORTS       : integer := 8;
    constant LOCK_CYCLES : integer := 1024;     -- default of sserial_clk.v

    component sserial_clk is
        port (clk50 : in std_logic; clk100 : out std_logic);
    end component;

    signal pin50, clk, clk100, free100, clkmed : std_logic := '0';
    signal locked_i                            : std_logic := '0';
    signal ibus, obus                          : std_logic_vector(31 downto 0) := (others => '0');
    signal hloadcommand, hreadcommand          : std_logic := '0';
    signal hloaddata, hreaddata                : std_logic := '0';
    signal regaddr                             : std_logic_vector(2 downto 0) := "000";
    signal rx                                  : std_logic_vector(PORTS - 1 downto 0) := (others => '1');
    signal tx, txen                            : std_logic_vector(PORTS - 1 downto 0);
    signal zero_bit                            : std_logic := '0';

    signal lock_low_cycle                      : integer := 0;      -- clk50 cycle count at the last low lock
    signal cycle, med_edges, short_pulses      : integer := 0;
    signal phase                               : time := 0 ps;
    signal first_edge_cycle                    : integer := -1;
    signal addr_changes, violations, clears    : integer := 0;
    signal monitor_on, done                    : boolean := false;
begin
    pin50   <= not pin50 after 10 ns when not done;
    clk     <= transport pin50 after LOW_PS * 1 ps;
    free100 <= not free100 after (FREE_PS / 2) * 1 ps when FREE_PS > 0 and not done;
    clkmed  <= transport clk100 after MED_PS * 1 ps when FREE_PS = 0 else free100;

    u_clk : sserial_clk port map (clk50 => pin50, clk100 => clk100);

    dut : entity work.sserialwa
        generic map (Ports => PORTS, InterfaceRegs => PORTS, BaseClock => 100000000, NeedCRC8 => true)
        port map (
            clk => clk, clkmed => clkmed, ibus => ibus, obus => obus,
            hloadcommand => hloadcommand, hreadcommand => hreadcommand,
            hloaddata => hloaddata, hreaddata => hreaddata, regaddr => regaddr,
            hloadregs0 => zero_bit, hreadregs0 => zero_bit, hloadregs1 => zero_bit, hreadregs1 => zero_bit,
            hloadregs2 => zero_bit, hreadregs2 => zero_bit, hloadregs3 => zero_bit, hreadregs3 => zero_bit,
            rxserial => rx, txserial => tx, txenable => txen, testbit => open);

    spy : process
    begin
        init_signal_spy("/tb_sserial_clk/u_clk/pll_locked", "/tb_sserial_clk/locked_i");
        wait;
    end process;

    -- C1: clock start
    count50 : process (pin50)
    begin
        if rising_edge(pin50) then
            cycle <= cycle + 1;
            if locked_i /= '1' then lock_low_cycle <= cycle; end if;
        end if;
    end process;

    countmed : process (clk100)
        variable rise : time := 0 ns;
    begin
        if rising_edge(clk100) then
            rise := now;
            phase <= (now - 10 ns) mod 10 ns;            -- pin50 has its edges at multiples of 10 ns
            med_edges <= med_edges + 1;
            if first_edge_cycle < 0 then first_edge_cycle <= cycle - lock_low_cycle; end if;
        elsif falling_edge(clk100) and med_edges > 0 then
            if now - rise < 4900 ps then short_pulses <= short_pulses + 1; end if;
        end if;
    end process;

    -- C6: every change of the ROM address against every edge of the ROM clock
    monitor : process
        alias cmd is << signal dut.hcommandreg : std_logic_vector(15 downto 0) >>;
        variable t_change, t_edge : time := -1 us;
        variable dmin, dmax       : integer := 0;       -- of the last change
        variable last             : std_logic_vector(15 downto 0) := (others => '0');
        procedure violation(what : string) is
        begin
            violations <= violations + 1;
            if violations < 5 then
                report "MONITOR " & what & ": change at " & time'image(t_change) & ", clock edge at " & time'image(t_edge);
            end if;
        end procedure;
    begin
        wait on cmd, clkmed;
        if clkmed'event and clkmed = '1' then
            t_edge := now;
            if monitor_on and t_edge - t_change > (dmin - TH_PS) * 1 ps
                          and t_edge - t_change < (dmax + TSU_PS) * 1 ps then
                violation("setup/hold");
            end if;
        end if;
        if cmd'event then
            if monitor_on then
                if last /= x"0000" and cmd = x"0000" then clears <= clears + 1; end if;
                if last(10 downto 0) /= cmd(10 downto 0) then
                    addr_changes <= addr_changes + 1;
                    t_change := now;
                    dmin := DMIN_PS; dmax := DMAX_PS;
                    if cmd = x"0000" then dmin := dmin + AMIN_PS; dmax := dmax + AMAX_PS; end if;   -- the host never writes 0
                    if t_change - t_edge < (TH_PS - dmin) * 1 ps then violation("hold"); end if;
                end if;
            end if;
            last := cmd;
        end if;
    end process;

    host : process
        type rom_t is array (0 to 2047) of std_logic_vector(15 downto 0);
        variable rom                 : rom_t;
        variable d                   : std_logic_vector(31 downto 0);
        variable bad, fails, n0, sent : integer := 0;
        variable ok                  : boolean;

        procedure check(what : string; good : boolean) is
        begin
            if good then report "PASS " & what;
            else report "FAIL " & what; fails := fails + 1; end if;
        end procedure;

        -- one-clock write strobe with stable data, as the bus bridge makes it
        procedure wr(value : std_logic_vector(15 downto 0)) is
        begin
            wait until rising_edge(clk); ibus <= x"0000" & value after 1 ns; hloadcommand <= '1' after 1 ns;
            wait until rising_edge(clk); hloadcommand <= '0' after 1 ns;
            sent := sent + 1;
        end procedure;
        procedure rd(cmd_reg : boolean; value : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            if cmd_reg then hreadcommand <= '1' after 1 ns; else hreaddata <= '1' after 1 ns; end if;
            wait until rising_edge(clk); wait until rising_edge(clk);
            value := obus;
            hreadcommand <= '0' after 1 ns; hreaddata <= '0' after 1 ns;
        end procedure;
        procedure waitfor(limit : time; good : out boolean) is
            variable t0 : time := now;
            variable v  : std_logic_vector(31 downto 0);
        begin
            loop
                wait for 1 us;
                rd(true, v);
                if v = x"00000000" then good := true; return; end if;
                if now - t0 > limit then good := false; return; end if;
            end loop;
        end procedure;

        procedure load_rom is
            file f     : text open read_mode is "rom.hex";
            variable l : line;
            variable w : std_logic_vector(15 downto 0);
        begin
            for i in rom'range loop readline(f, l); hread(l, w); rom(i) := w; end loop;
        end procedure;
        procedure check_rom(what : string) is
        begin
            bad := 0;
            for i in rom'range loop
                wr(std_logic_vector(to_unsigned(16#4000# + i, 16)));
                for k in 1 to 3 loop wait until rising_edge(clk); end loop;
                rd(false, d);
                if d(15 downto 0) /= rom(i) then bad := bad + 1; end if;
            end loop;
            check(what & ": " & integer'image(bad) & " of 2048 firmware words differ", bad = 0);
        end procedure;
        procedure getlocal8(addr : integer; value : out std_logic_vector(7 downto 0); good : out boolean) is
            variable v : std_logic_vector(31 downto 0);
        begin
            wr(std_logic_vector(to_unsigned(16#2000# + addr, 16)));
            waitfor(22 ms, good);
            rd(false, v);
            value := v(7 downto 0);
        end procedure;
        variable b : std_logic_vector(7 downto 0);
    begin
        load_rom;
        wait for 1 us;                              -- power-up deposits of sim.do are done
        if FREE_PS = 0 then
            wait until med_edges > 100 for 200 us;
            check("C1 clock starts " & integer'image(first_edge_cycle) & " bus clocks after lock, phase " & time'image(phase)
                  & ", short pulses " & integer'image(short_pulses),
                  first_edge_cycle >= LOCK_CYCLES and first_edge_cycle <= LOCK_CYCLES + 6 and phase >= 416 ps and phase <= 418 ps
                  and short_pulses = 0);
        end if;
        wait for 10 us;
        monitor_on <= true;
        check_rom("C2");

        -- driver start sequence
        wr(x"4000"); wr(x"0001");
        waitfor(1007 ms, ok);
        check("C3 command 0001 after reset cleared", ok);
        for i in 1 to 1000 loop getlocal8(3, b, ok); exit when not ok or b /= x"AA"; end loop;
        check("C3 firmware minor revision " & integer'image(to_integer(unsigned(b))), ok and b /= x"AA" and b /= x"00");
        getlocal8(2, b, ok);
        check("C3 firmware major revision " & integer'image(to_integer(unsigned(b))), ok);
        wr(x"0800"); waitfor(51 ms, ok);
        check("C3 stop all cleared", ok);
        if START_ALL then
            wr(x"0FFF"); waitfor(8000 ms, ok);
            check("C3 start all channels in setup mode cleared at " & time'image(now), ok);
        end if;

        -- cyclic commands
        wait for 1 us;
        n0 := clears; sent := 0; bad := 0;
        for i in 1 to COMMANDS loop
            wr(std_logic_vector(to_unsigned(16#1000# + 1 + (i * 37) mod 255, 16)));
            waitfor(10 ms, ok);
            if not ok then bad := bad + 1; exit when bad > 3; end if;
        end loop;
        check("C4 commands sent " & integer'image(sent) & ", cleared " & integer'image(clears - n0)
              & ", timeouts " & integer'image(bad), bad = 0 and sent = COMMANDS and clears - n0 = COMMANDS);

        check_rom("C5");
        wait for 1 us;
        check("C6 ROM address: " & integer'image(addr_changes) & " changes, " & integer'image(violations)
              & " setup/hold violations", violations = 0 and addr_changes > 4000);
        monitor_on <= false;

        if FREE_PS = 0 then
            signal_force("/tb_sserial_clk/u_clk/pll_locked", "0", 0 ns, freeze, 1 us);
            wait for 500 ns;
            n0 := med_edges;
            wait for 100 us;
            check("C7 lock lost and back: " & integer'image(med_edges - n0) & " clock edges, short pulses "
                  & integer'image(short_pulses), locked_i = '1' and med_edges = n0 and short_pulses = 0);
        end if;
        if fails = 0 then report "RESULT: PASS"; else report "RESULT: FAIL (" & integer'image(fails) & ")"; end if;
        done <= true;
        wait;
    end process;
end architecture sim;

-- Behavioural SRL16E (the uarts' FIFOs); the design's own file wraps Intel LPM cells.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
entity SRL16E is
    generic (INIT : bit_vector := x"0000");
    port (D, CE, CLK, A0, A1, A2, A3 : in std_logic; Q : out std_logic);
end entity SRL16E;
architecture sim of SRL16E is
    signal r : std_logic_vector(15 downto 0) := to_stdlogicvector(INIT);
begin
    process (CLK) begin
        if rising_edge(CLK) then if CE = '1' then r <= r(14 downto 0) & D; end if; end if;
    end process;
    process (all)
        variable a : std_logic_vector(3 downto 0);
    begin
        a := A3 & A2 & A1 & A0;
        if is_x(a) then Q <= 'X'; else Q <= r(to_integer(unsigned(a))); end if;
    end process;
end architecture sim;
