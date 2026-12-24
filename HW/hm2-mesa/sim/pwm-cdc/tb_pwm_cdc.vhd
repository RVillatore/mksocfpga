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
-- Testbench of the clklow -> clkhigh register loads of the HostMot2 PWM entities (pwmrefh,
-- pwmpdmgenh, dpwmpdmgenh; patch P5 of HW/hm2-mesa) with unrelated clocks (VHDL-2008, Questa).
-- Not part of any Quartus project. Runner: run-pwm-cdc.sh (README.md).
--
-- Two copies of each entity run side by side on the same bus strobes: library pwm_orig (the Mesa
-- original, the reference) and library pwm_new (the copy under test; for a "before" run it is the
-- original or an older revision of the patch). Bus writes are one-clock strobes as from
-- hm2reg_io; the tests also use spacings below its minimum of 5 bus cycles.
--
-- Scenarios (in this order)
--   S3 single writes: well separated writes of every register in 10 modes; pwmouta/pwmoutb of all
--      generators, refcount and pdmrate of orig and new compared at every clkhigh falling edge
--      (identical: the load of a single, isolated write is unchanged).
--   S4 deadline of a double-buffered write before a cycle start: one write W1 strobed -4..15
--      refcounts before a cycle start; lead = cycle start - the clklow edge that takes W1. Rule
--      for the patched code (NEW_FIXED): taken by that cycle start if lead > 3 hclk, not taken
--      if lead < 3 hclk (the request must be seen by an hclk edge 3 hclk periods before the cycle
--      start); at exactly 3 hclk the clklow and hclk edges coincide and either result passes.
--      For the original: taken if lead > 0. W1 must be loaded by the cycle start after that in
--      any case.
--   S5 mode and value writes close together, strobe to strobe 1..12 clklow cycles (1 = adjacent
--      bus cycles), both orders: (i) V1 staged (double-buffered), mode -> not double-buffered,
--      then V2; (ii) V1 staged, then mode -> not double-buffered; (iii) mode not db -> db, then
--      V2; (iv) V1 (not db), then mode -> db. Final value (and mode) must be the last write.
--   S1 reachable case: double-buffered value, W1 right after a cycle start, W2 swept across the
--      next cycle start (strobe 2..13 refcounts before it). Final value must be W2.
--   S2 two writes 1..6 clklow cycles apart to the non-double-buffered value, the mode, the PWM
--      rate and the PDM rate register. Final value must be the second write.
--   S6 random bursts of 1..5 writes to one register (value not db, mode, PWM rate, PDM rate),
--      gaps 0..8 cycles or back to back. Final value must be the last write.
--   Capture monitors (all scenarios): at a clkhigh edge that takes a clklow pre-register, that
--   pre-register must not have changed within T_SU before (default one clkhigh period, the
--   set_max_delay bound of these paths in the project sdc) nor within T_H after the edge.
-- Every scenario prints "orig wrong" (the reference) and "new wrong" counts. RESULT: PASS when
-- the new copy has 0 wrong values in every scenario, 0 monitor hits and 0 lockstep differences.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity capmon is
    generic (NAME : string; T_SU : time; T_H : time);
    port (
        hclk : in std_logic;
        cond : in std_logic;
        pre  : in std_logic_vector;
        hits : out natural := 0
    );
end capmon;

architecture sim of capmon is
begin
    process
        variable t_chg : time := 0 ns;
        variable t_cap : time := -1 us;
        variable n : natural := 0;
    begin
        wait on hclk, pre;
        if hclk'event and hclk = '1' and cond = '1' then
            if now - t_chg < T_SU and now > 200 ns then
                n := n + 1;
                if n <= 5 then
                    report NAME & ": capture at " & time'image(now) & " only " &
                        time'image(now - t_chg) & " after the pre-register changed" severity note;
                end if;
            end if;
            t_cap := now;
        end if;
        if pre'event then
            if now - t_cap < T_H and now > 200 ns then
                n := n + 1;
                if n <= 5 then
                    report NAME & ": pre-register changed at " & time'image(now) & ", " &
                        time'image(now - t_cap) & " after a capture" severity note;
                end if;
            end if;
            t_chg := now;
        end if;
        hits <= n;
    end process;
end sim;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
library pwm_orig;
library pwm_new;

entity tb_pwm_cdc is
    generic (
        HCLK_PS   : natural := 7500;    -- clkhigh period (7500 = 133.33 MHz)
        PHASE_PS  : natural := 0;       -- clkhigh start offset
        CLK_PS    : natural := 20000;   -- clklow period (bus clock, 50 MHz)
        NEW_FIXED : boolean := true;    -- pwm_new has the P5 handshake (ack signals exist)
        S1_TRIALS : natural := 600;
        S2_REPS   : natural := 12;
        S4_REPS   : natural := 10;
        S5_REPS   : natural := 10;
        S6_BURSTS : natural := 300;
        SEED      : positive := 1;
        T_SU_PS   : natural := 0;       -- 0: one clkhigh period
        T_H_PS    : natural := 500
    );
end tb_pwm_cdc;

architecture sim of tb_pwm_cdc is
    constant RW : integer := 13;  -- PWMRefWidth
    constant HP : time := HCLK_PS * 1 ps;
    function pick(a, b : natural) return natural is
    begin
        if a = 0 then return b; else return a; end if;
    end function;
    constant T_SU : time := pick(T_SU_PS, HCLK_PS) * 1 ps;
    constant T_H : time := T_H_PS * 1 ps;
    -- clklow cycles that cover two complete handshakes (next... chained) at this clock ratio
    constant SETTLE : natural := 30 + (HCLK_PS * 16) / CLK_PS;

    signal clk, hclk : std_logic := '0';
    signal ibus : std_logic_vector(31 downto 0) := (others => '0');
    signal ld_val, ld_cr, ld_prate, ld_drate : std_logic := '0';

    signal ref_o, ref_n : std_logic_vector(RW-1 downto 0);
    signal pdm_o, pdm_n : std_logic;
    signal a_o, b_o, a_n, b_n, da_o, db_o, da_n, db_n : std_logic;

    signal lockstep : boolean := false;
    signal lock_diff : natural := 0;
    signal done : boolean := false;
    signal t_last_cs : time := 0 ns;

    type nat_arr is array (natural range <>) of natural;
    signal hits : nat_arr(0 to 31) := (others => 0);
    signal c_val_o, c_cr_o, c_pr_o, c_dr_o, c_dval_o, c_dcr_o : std_logic;
    signal c_val_n, c_cr_n, c_pr_n, c_dr_n, c_dval_n, c_dcr_n : std_logic;
    signal p_val_o, p_val_n, p_dval_o, p_dval_n : std_logic_vector(16 downto 0);
    signal p_cr_o, p_cr_n : std_logic_vector(5 downto 0);
    signal p_dcr_o, p_dcr_n : std_logic_vector(6 downto 0);
    signal p_pr_o, p_pr_n, p_dr_o, p_dr_n : std_logic_vector(15 downto 0);
    signal ack_val, ack_cr, ack_pr, ack_dr, ack_dval, ack_dcr : std_logic := '0';
begin
    clk <= not clk after (CLK_PS / 2) * 1 ps when not done;
    process
    begin
        wait for PHASE_PS * 1 ps;
        while not done loop
            hclk <= '1';
            wait for (HCLK_PS / 2) * 1 ps;
            hclk <= '0';
            wait for (HCLK_PS - HCLK_PS / 2) * 1 ps;
        end loop;
        wait;
    end process;

    u_ref_o : entity pwm_orig.pwmrefh generic map (buswidth => 16, refwidth => RW)
        port map (clk => clk, hclk => hclk, refcount => ref_o, ibus => ibus(15 downto 0),
                  pdmrate => pdm_o, pwmrateload => ld_prate, pdmrateload => ld_drate);
    u_ref_n : entity pwm_new.pwmrefh generic map (buswidth => 16, refwidth => RW)
        port map (clk => clk, hclk => hclk, refcount => ref_n, ibus => ibus(15 downto 0),
                  pdmrate => pdm_n, pwmrateload => ld_prate, pdmrateload => ld_drate);
    u_gen_o : entity pwm_orig.pwmpdmgenh generic map (buswidth => 32, refwidth => RW)
        port map (clk => clk, hclk => hclk, refcount => ref_o, ibus => ibus, loadpwmval => ld_val,
                  pcrloadcmd => ld_cr, pdmrate => pdm_o, pwmouta => a_o, pwmoutb => b_o);
    u_gen_n : entity pwm_new.pwmpdmgenh generic map (buswidth => 32, refwidth => RW)
        port map (clk => clk, hclk => hclk, refcount => ref_n, ibus => ibus, loadpwmval => ld_val,
                  pcrloadcmd => ld_cr, pdmrate => pdm_n, pwmouta => a_n, pwmoutb => b_n);
    u_dgen_o : entity pwm_orig.dpwmpdmgenh generic map (buswidth => 32, refwidth => RW)
        port map (clk => clk, hclk => hclk, refcount => ref_o, ibus => ibus, loadpwmval => ld_val,
                  pcrloadcmd => ld_cr, pdmrate => pdm_o, pwmouta => da_o, pwmoutb => db_o);
    u_dgen_n : entity pwm_new.dpwmpdmgenh generic map (buswidth => 32, refwidth => RW)
        port map (clk => clk, hclk => hclk, refcount => ref_n, ibus => ibus, loadpwmval => ld_val,
                  pcrloadcmd => ld_cr, pdmrate => pdm_n, pwmouta => da_n, pwmoutb => db_n);

    -- capture conditions: orig = old and older; new = old and older and not ack
    c_val_o <= <<signal u_gen_o.oldloadpwmreq : std_logic>> and <<signal u_gen_o.olderloadpwmreq : std_logic>>;
    c_cr_o <= <<signal u_gen_o.oldloadpcrreq : std_logic>> and <<signal u_gen_o.olderloadpcrreq : std_logic>>;
    c_dval_o <= <<signal u_dgen_o.oldloadpwmreq : std_logic>> and <<signal u_dgen_o.olderloadpwmreq : std_logic>>;
    c_dcr_o <= <<signal u_dgen_o.oldloadpcrreq : std_logic>> and <<signal u_dgen_o.olderloadpcrreq : std_logic>>;
    c_pr_o <= <<signal u_ref_o.oldpwmratelatchloadreq : std_logic>> and <<signal u_ref_o.olderpwmratelatchloadreq : std_logic>>;
    c_dr_o <= <<signal u_ref_o.oldpdmratelatchloadreq : std_logic>> and <<signal u_ref_o.olderpdmratelatchloadreq : std_logic>>;
    g_ack : if NEW_FIXED generate
        ack_val <= <<signal .tb_pwm_cdc.u_gen_n.loadpwmack : std_logic>>;
        ack_cr <= <<signal .tb_pwm_cdc.u_gen_n.loadpcrack : std_logic>>;
        ack_dval <= <<signal .tb_pwm_cdc.u_dgen_n.loadpwmack : std_logic>>;
        ack_dcr <= <<signal .tb_pwm_cdc.u_dgen_n.loadpcrack : std_logic>>;
        ack_pr <= <<signal .tb_pwm_cdc.u_ref_n.pwmratelatchloadack : std_logic>>;
        ack_dr <= <<signal .tb_pwm_cdc.u_ref_n.pdmratelatchloadack : std_logic>>;
    end generate;
    c_val_n <= <<signal u_gen_n.oldloadpwmreq : std_logic>> and <<signal u_gen_n.olderloadpwmreq : std_logic>> and not ack_val;
    c_cr_n <= <<signal u_gen_n.oldloadpcrreq : std_logic>> and <<signal u_gen_n.olderloadpcrreq : std_logic>> and not ack_cr;
    c_dval_n <= <<signal u_dgen_n.oldloadpwmreq : std_logic>> and <<signal u_dgen_n.olderloadpwmreq : std_logic>> and not ack_dval;
    c_dcr_n <= <<signal u_dgen_n.oldloadpcrreq : std_logic>> and <<signal u_dgen_n.olderloadpcrreq : std_logic>> and not ack_dcr;
    c_pr_n <= <<signal u_ref_n.oldpwmratelatchloadreq : std_logic>> and <<signal u_ref_n.olderpwmratelatchloadreq : std_logic>> and not ack_pr;
    c_dr_n <= <<signal u_ref_n.oldpdmratelatchloadreq : std_logic>> and <<signal u_ref_n.olderpdmratelatchloadreq : std_logic>> and not ack_dr;

    p_val_o <= <<signal u_gen_o.predir : std_logic>> & "0000" & <<signal u_gen_o.prepwmval : std_logic_vector(RW-2 downto 0)>>;
    p_val_n <= <<signal u_gen_n.predir : std_logic>> & "0000" & <<signal u_gen_n.prepwmval : std_logic_vector(RW-2 downto 0)>>;
    p_dval_o <= <<signal u_dgen_o.predir : std_logic>> & <<signal u_dgen_o.preditherval : std_logic_vector(3 downto 0)>> & <<signal u_dgen_o.prepwmval : std_logic_vector(RW-2 downto 0)>>;
    p_dval_n <= <<signal u_dgen_n.predir : std_logic>> & <<signal u_dgen_n.preditherval : std_logic_vector(3 downto 0)>> & <<signal u_dgen_n.prepwmval : std_logic_vector(RW-2 downto 0)>>;
    p_cr_o <= <<signal u_gen_o.premodereg : std_logic_vector(5 downto 0)>>;
    p_cr_n <= <<signal u_gen_n.premodereg : std_logic_vector(5 downto 0)>>;
    p_dcr_o <= <<signal u_dgen_o.premodereg : std_logic_vector(6 downto 0)>>;
    p_dcr_n <= <<signal u_dgen_n.premodereg : std_logic_vector(6 downto 0)>>;
    p_pr_o <= <<signal u_ref_o.prepwmratelatch : std_logic_vector(15 downto 0)>>;
    p_pr_n <= <<signal u_ref_n.prepwmratelatch : std_logic_vector(15 downto 0)>>;
    p_dr_o <= <<signal u_ref_o.prepdmratelatch : std_logic_vector(15 downto 0)>>;
    p_dr_n <= <<signal u_ref_n.prepdmratelatch : std_logic_vector(15 downto 0)>>;

    m00 : entity work.capmon generic map ("orig pwmpdmgenh value", T_SU, T_H) port map (hclk, c_val_o, p_val_o, hits(0));
    m01 : entity work.capmon generic map ("orig pwmpdmgenh mode", T_SU, T_H) port map (hclk, c_cr_o, p_cr_o, hits(1));
    m02 : entity work.capmon generic map ("orig dpwmpdmgenh value", T_SU, T_H) port map (hclk, c_dval_o, p_dval_o, hits(2));
    m03 : entity work.capmon generic map ("orig dpwmpdmgenh mode", T_SU, T_H) port map (hclk, c_dcr_o, p_dcr_o, hits(3));
    m04 : entity work.capmon generic map ("orig pwmrefh pwm rate", T_SU, T_H) port map (hclk, c_pr_o, p_pr_o, hits(4));
    m05 : entity work.capmon generic map ("orig pwmrefh pdm rate", T_SU, T_H) port map (hclk, c_dr_o, p_dr_o, hits(5));
    m10 : entity work.capmon generic map ("new pwmpdmgenh value", T_SU, T_H) port map (hclk, c_val_n, p_val_n, hits(16));
    m11 : entity work.capmon generic map ("new pwmpdmgenh mode", T_SU, T_H) port map (hclk, c_cr_n, p_cr_n, hits(17));
    m12 : entity work.capmon generic map ("new dpwmpdmgenh value", T_SU, T_H) port map (hclk, c_dval_n, p_dval_n, hits(18));
    m13 : entity work.capmon generic map ("new dpwmpdmgenh mode", T_SU, T_H) port map (hclk, c_dcr_n, p_dcr_n, hits(19));
    m14 : entity work.capmon generic map ("new pwmrefh pwm rate", T_SU, T_H) port map (hclk, c_pr_n, p_pr_n, hits(20));
    m15 : entity work.capmon generic map ("new pwmrefh pdm rate", T_SU, T_H) port map (hclk, c_dr_n, p_dr_n, hits(21));

    -- time of the latest PWM cycle start (clkhigh edge where orig's cyclestart is 1)
    process (hclk)
    begin
        if rising_edge(hclk) and <<signal u_gen_o.cyclestart : std_logic>> = '1' then
            t_last_cs <= now;
        end if;
    end process;

    -- S3 lockstep comparison
    process (hclk)
        variable n : natural := 0;
    begin
        if falling_edge(hclk) and lockstep then
            if a_o /= a_n or b_o /= b_n or da_o /= da_n or db_o /= db_n or ref_o /= ref_n or pdm_o /= pdm_n then
                n := n + 1;
                if n <= 10 then
                    report "LOCKSTEP difference at " & time'image(now) & ": orig a/b/da/db/pdm " &
                        std_logic'image(a_o) & std_logic'image(b_o) & std_logic'image(da_o) & std_logic'image(db_o) &
                        std_logic'image(pdm_o) & " new " & std_logic'image(a_n) & std_logic'image(b_n) &
                        std_logic'image(da_n) & std_logic'image(db_n) & std_logic'image(pdm_n) severity note;
                end if;
                lock_diff <= n;
            end if;
        end if;
    end process;

    stim : process
        alias val_o is <<signal u_gen_o.pwmval : std_logic_vector(RW-2 downto 0)>>;
        alias val_n is <<signal u_gen_n.pwmval : std_logic_vector(RW-2 downto 0)>>;
        alias dir_o is <<signal u_gen_o.dir : std_logic>>;
        alias dir_n is <<signal u_gen_n.dir : std_logic>>;
        alias dval_o is <<signal u_dgen_o.pwmval : std_logic_vector(RW-2 downto 0)>>;
        alias dval_n is <<signal u_dgen_n.pwmval : std_logic_vector(RW-2 downto 0)>>;
        alias ddir_o is <<signal u_dgen_o.dir : std_logic>>;
        alias ddir_n is <<signal u_dgen_n.dir : std_logic>>;
        alias dith_o is <<signal u_dgen_o.ditherval : std_logic_vector(3 downto 0)>>;
        alias dith_n is <<signal u_dgen_n.ditherval : std_logic_vector(3 downto 0)>>;
        alias mode_o is <<signal u_gen_o.modereg : std_logic_vector(5 downto 0)>>;
        alias mode_n is <<signal u_gen_n.modereg : std_logic_vector(5 downto 0)>>;
        alias dmode_o is <<signal u_dgen_o.modereg : std_logic_vector(6 downto 0)>>;
        alias dmode_n is <<signal u_dgen_n.modereg : std_logic_vector(6 downto 0)>>;
        alias prate_o is <<signal u_ref_o.pwmratelatch : std_logic_vector(15 downto 0)>>;
        alias prate_n is <<signal u_ref_n.pwmratelatch : std_logic_vector(15 downto 0)>>;
        alias drate_o is <<signal u_ref_o.pdmratelatch : std_logic_vector(15 downto 0)>>;
        alias drate_n is <<signal u_ref_n.pdmratelatch : std_logic_vector(15 downto 0)>>;
        alias cs_o is <<signal u_gen_o.cyclestart : std_logic>>;
        alias cs_n is <<signal u_gen_n.cyclestart : std_logic>>;

        variable s1, s2 : positive := SEED;
        variable fails_o, fails_n : natural := 0;
        variable n_o, n_n, n_t : natural := 0;
        variable s1_fail_o, s1_fail_n, n_s1 : natural := 0;
        variable s2_fail_o, s2_fail_n : nat_arr(1 to 6) := (others => 0);
        variable s2_trials : nat_arr(1 to 6) := (others => 0);
        variable s5_fail_o, s5_fail_n : nat_arr(0 to 47) := (others => 0);
        variable dmin, dmax : time;
        variable t_strobe, t_cs, t_o, t_n, lead : time;
        variable got_o, got_n, hit_o, hit_n : boolean;
        variable o_hit_min, n_hit_min : time := 1 sec;
        variable o_miss_max, n_miss_max : time := -1 sec;
        variable width : natural := 0;
        variable d1, d2, d3, last : std_logic_vector(31 downto 0);
        variable ok_o, ok_n : boolean;
        variable nfailmsg : natural := 0;
        variable reg, nw : natural;
        variable mfinal : std_logic_vector(6 downto 0);

        impure function rnd(n : natural) return natural is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return integer(trunc(r * real(n)));
        end function;
        impure function rndv return std_logic_vector is
        begin
            return std_logic_vector(to_unsigned(rnd(65536), 16)) & std_logic_vector(to_unsigned(rnd(65536), 16));
        end function;

        -- one-cycle strobe; the entities load ibus at the clklow edge after this one
        procedure strobe(which : natural; d : std_logic_vector(31 downto 0)) is
        begin
            ibus <= d;
            case which is
                when 0 => ld_val <= '1';
                when 1 => ld_cr <= '1';
                when 2 => ld_prate <= '1';
                when others => ld_drate <= '1';
            end case;
        end procedure;
        procedure unstrobe is
        begin
            ld_val <= '0'; ld_cr <= '0'; ld_prate <= '0'; ld_drate <= '0';
        end procedure;
        procedure wr(which : natural; d : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            strobe(which, d);
            wait until rising_edge(clk);
            unstrobe;
        end procedure;
        -- two writes whose strobes are g clklow cycles apart (g = 1: adjacent bus cycles)
        procedure wr2(r1 : natural; x1 : std_logic_vector(31 downto 0);
                      r2 : natural; x2 : std_logic_vector(31 downto 0); g : positive) is
        begin
            wait until rising_edge(clk);
            strobe(r1, x1);
            wait until rising_edge(clk);
            unstrobe;
            for i in 2 to g loop
                wait until rising_edge(clk);
            end loop;
            strobe(r2, x2);
            wait until rising_edge(clk);
            unstrobe;
        end procedure;
        procedure idle(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk);
            end loop;
        end procedure;
        -- wait for the hclk edge where refcount (low width+9 bits) equals v
        procedure wait_ref(v : natural) is
            variable m : natural;
        begin
            m := 2 ** (9 + width);
            loop
                wait until rising_edge(hclk);
                exit when to_integer(unsigned(ref_o)) mod m = v mod m;
            end loop;
        end procedure;
        procedure wait_cycles(n : natural) is
        begin
            for i in 1 to n loop
                wait_ref(0);
            end loop;
            wait_ref(40);
        end procedure;
        procedure check(name : string; good_o, good_n : boolean) is
        begin
            if not good_o then fails_o := fails_o + 1; end if;
            if not good_n then
                fails_n := fails_n + 1;
                if fails_n <= 40 then
                    report "FAIL new: " & name & " at " & time'image(now) severity note;
                end if;
            end if;
        end procedure;
        procedure setup(prate, drate : natural; mode : std_logic_vector(6 downto 0)) is
        begin
            wr(2, x"0000" & std_logic_vector(to_unsigned(prate, 16)));
            idle(SETTLE);
            wr(3, x"0000" & std_logic_vector(to_unsigned(drate, 16)));
            idle(SETTLE);
            wr(1, x"000000" & '0' & mode);
            idle(SETTLE);
            width := to_integer(unsigned(mode(1 downto 0)));
        end procedure;
        function val_ok(v : std_logic_vector; dir : std_logic; d : std_logic_vector(31 downto 0)) return boolean is
        begin
            return v = d(RW-2+16 downto 16) and dir = d(31);
        end function;
        procedure check_val(name : string; d : std_logic_vector(31 downto 0); variable go, gn : out boolean) is
        begin
            go := val_ok(val_o, dir_o, d) and val_ok(dval_o, ddir_o, d) and dith_o = d(15 downto 12);
            gn := val_ok(val_n, dir_n, d) and val_ok(dval_n, ddir_n, d) and dith_n = d(15 downto 12);
            check(name, go, gn);
        end procedure;
        -- a random value whose PWM bits differ from x
        impure function other(x : std_logic_vector(31 downto 0)) return std_logic_vector is
            variable y : std_logic_vector(31 downto 0);
        begin
            y := rndv;
            while y(RW-2+16 downto 16) = x(RW-2+16 downto 16) loop y := rndv; end loop;
            return y;
        end function;
    begin
        unstrobe;
        wait for 300 ns;   -- power-up deposit (sim.do) happens at 0
        report "tb_pwm_cdc: HCLK_PS " & integer'image(HCLK_PS) & " PHASE_PS " & integer'image(PHASE_PS) &
            " CLK_PS " & integer'image(CLK_PS) & " NEW_FIXED " & boolean'image(NEW_FIXED) &
            " SETTLE " & integer'image(SETTLE) & " T_SU " & time'image(T_SU) severity note;

        ------------------------------------------------------------------ S3 lockstep
        setup(16#FFFF#, 16#4000#, "0000000");
        wait_cycles(1);
        lockstep <= true;
        -- non double-buffered PWM, PDM, up/down, swapped, symmetric, dither, widths 9..12
        for m in 0 to 9 loop
            case m is
                when 0 => d1 := x"0000" & x"0000";              -- 9 bit ramp, pwm/dir, no db
                when 1 => d1 := x"0000" & x"0018";              -- PDM
                when 2 => d1 := x"0000" & x"0010";              -- up/down
                when 3 => d1 := x"0000" & x"0008";              -- swapped
                when 4 => d1 := x"0000" & x"0004";              -- symmetric
                when 5 => d1 := x"0000" & x"0020";              -- double buffered
                when 6 => d1 := x"0000" & x"0025";              -- 10 bit symmetric db
                when 7 => d1 := x"0000" & x"0062";              -- 11 bit db, dither (dpwm)
                when 8 => d1 := x"0000" & x"0023";              -- 12 bit db
                when others => d1 := x"0000" & x"0003";         -- 12 bit no db
            end case;
            wr(1, d1);
            width := to_integer(unsigned(d1(1 downto 0)));
            wait_cycles(1);
            for k in 1 to 6 loop
                d2 := rndv;
                if d1(5) = '1' then
                    wait_ref(16 + rnd(200));                    -- db: far from a cycle start
                else
                    idle(SETTLE + 20 + rnd(150));               -- no db: anywhere
                end if;
                wr(0, d2);
            end loop;
            if m = 3 then
                wr(2, x"0000C000"); wait_cycles(1);
                wr(3, x"00001234"); wait_cycles(1);
                wr(2, x"0000FFFF");
            end if;
            wait_cycles(2);
        end loop;
        lockstep <= false;
        wait until rising_edge(hclk);
        if lock_diff = 0 then
            report "PASS S3 lockstep: orig and new outputs identical at every clkhigh edge for single writes" severity note;
        else
            report "FAIL S3 lockstep: " & integer'image(lock_diff) & " clkhigh edges with different outputs" severity note;
        end if;

        ------------------------------------------------------------------ S4 deadline before a cycle start
        setup(16#FFFF#, 16#4000#, "0100000");    -- 9 bit, db, pwm/dir
        wait_cycles(1);
        n_o := 0; n_n := 0; n_t := 0;
        for rep in 1 to S4_REPS loop
            for n in -4 to 15 loop
                d1 := rndv; d2 := other(d1);
                wait_ref(20); wr(0, d1); wait_cycles(1);             -- d1 loaded, nothing pending
                wait_ref(512 + 512 - n);
                wait until rising_edge(clk); strobe(0, d2);
                wait until rising_edge(clk); t_strobe := now; unstrobe;
                got_o := false; got_n := false;
                while not (got_o and got_n) loop
                    wait until rising_edge(hclk);
                    if cs_o = '1' and not got_o and now > t_strobe then got_o := true; t_o := now; end if;
                    if cs_n = '1' and not got_n and now > t_strobe then got_n := true; t_n := now; end if;
                end loop;
                for i in 1 to 6 loop wait until rising_edge(hclk); end loop;
                hit_o := val_ok(val_o, dir_o, d2) and val_ok(dval_o, ddir_o, d2);
                hit_n := val_ok(val_n, dir_n, d2) and val_ok(dval_n, ddir_n, d2);
                lead := t_o - t_strobe;
                if hit_o then if lead < o_hit_min then o_hit_min := lead; end if;
                else if lead > o_miss_max then o_miss_max := lead; end if; end if;
                ok_o := hit_o = (lead > 0 ps);
                lead := t_n - t_strobe;
                if hit_n then if lead < n_hit_min then n_hit_min := lead; end if;
                else if lead > n_miss_max then n_miss_max := lead; end if; end if;
                if NEW_FIXED then
                    -- the first hclk edge that sees the request is 0..1 hclk after the clklow edge
                    -- (0 when the edges coincide: in this zero-delay model hclk sees the new request),
                    -- so a lead above 3 hclk must be taken and one below 3 hclk must not; exactly
                    -- 3 hclk is the coincident-edge case, where either result passes
                    ok_n := (lead <= 3 * HP or hit_n) and (lead >= 3 * HP or not hit_n);
                else
                    ok_n := hit_n = (lead > 0 ps);
                end if;
                wait_cycles(1);                                      -- taken by the next one at the latest
                ok_o := ok_o and val_ok(val_o, dir_o, d2) and val_ok(dval_o, ddir_o, d2);
                ok_n := ok_n and val_ok(val_n, dir_n, d2) and val_ok(dval_n, ddir_n, d2);
                check("S4 deadline lead " & time'image(lead), ok_o, ok_n);
                n_t := n_t + 1;
                if not ok_o then n_o := n_o + 1; end if;
                if not ok_n then n_n := n_n + 1; end if;
            end loop;
        end loop;
        report "S4 orig: taken at this cycle start for lead >= " & time'image(o_hit_min) &
            ", not taken for lead <= " & time'image(o_miss_max) severity note;
        report "S4 new: taken at this cycle start for lead >= " & time'image(n_hit_min) &
            ", not taken for lead <= " & time'image(n_miss_max) & " (3 hclk = " & time'image(3 * HP) & ")" severity note;
        report "S4 deadline before a cycle start: " & integer'image(n_t) & " trials, orig wrong " &
            integer'image(n_o) & ", new wrong " & integer'image(n_n) severity note;

        ------------------------------------------------------------------ S5 mode and value close together
        width := 0;
        for c in 0 to 3 loop
            for g in 1 to 12 loop
                for rep in 1 to S5_REPS loop
                    d1 := rndv; d2 := other(d1);
                    case c is
                        when 0 =>   -- (i) V1 staged, mode -> no db, V2 g cycles after the mode
                            wr(1, x"00000020"); idle(SETTLE);
                            wait_ref(0); wait_ref(30);
                            wr(0, d1); idle(SETTLE / 2 + rnd(4));
                            wr2(1, x"00000000", 0, d2, g);
                            last := d2; mfinal := "0000000";
                        when 1 =>   -- (ii) V1 staged, mode -> no db g cycles after it
                            wr(1, x"00000020"); idle(SETTLE);
                            wait_ref(0); wait_ref(30);
                            wr(0, d2); idle(SETTLE / 2 + rnd(4));     -- an older staged value
                            wr2(0, d1, 1, x"00000000", g);
                            last := d1; mfinal := "0000000";
                        when 2 =>   -- (iii) mode no db -> db, V2 g cycles after the mode
                            wr(1, x"00000000"); idle(SETTLE);
                            wr(0, d1); idle(SETTLE);
                            wait_ref(0); wait_ref(30);
                            wr2(1, x"00000020", 0, d2, g);
                            last := d2; mfinal := "0100000";
                        when others =>   -- (iv) V1 no db, mode -> db g cycles after it
                            wr(1, x"00000000"); idle(SETTLE);
                            wr(0, d2); idle(SETTLE);
                            wait_ref(0); wait_ref(30);
                            wr2(0, d1, 1, x"00000020", g);
                            last := d1; mfinal := "0100000";
                    end case;
                    idle(SETTLE);
                    wait_cycles(2);
                    ok_o := val_ok(val_o, dir_o, last) and val_ok(dval_o, ddir_o, last) and
                            mode_o = mfinal(5 downto 0) and dmode_o = mfinal;
                    ok_n := val_ok(val_n, dir_n, last) and val_ok(dval_n, ddir_n, last) and
                            mode_n = mfinal(5 downto 0) and dmode_n = mfinal;
                    check("S5 case " & integer'image(c) & " gap " & integer'image(g), ok_o, ok_n);
                    if not ok_o then s5_fail_o(c * 12 + g - 1) := s5_fail_o(c * 12 + g - 1) + 1; end if;
                    if not ok_n then s5_fail_n(c * 12 + g - 1) := s5_fail_n(c * 12 + g - 1) + 1; end if;
                end loop;
            end loop;
        end loop;
        for c in 0 to 3 loop
            n_o := 0; n_n := 0;
            for g in 1 to 12 loop
                n_o := n_o + s5_fail_o(c * 12 + g - 1); n_n := n_n + s5_fail_n(c * 12 + g - 1);
                if s5_fail_o(c * 12 + g - 1) + s5_fail_n(c * 12 + g - 1) > 0 then
                    report "S5 case " & integer'image(c) & " gap " & integer'image(g) & ": " &
                        integer'image(S5_REPS) & " trials, orig wrong " & integer'image(s5_fail_o(c * 12 + g - 1)) &
                        ", new wrong " & integer'image(s5_fail_n(c * 12 + g - 1)) severity note;
                end if;
            end loop;
            case c is
                when 0 => report "S5 (i) V1 staged, mode db->no db, then V2: " & integer'image(12 * S5_REPS) &
                              " trials, orig wrong " & integer'image(n_o) & ", new wrong " & integer'image(n_n) severity note;
                when 1 => report "S5 (ii) V1 staged, then mode db->no db: " & integer'image(12 * S5_REPS) &
                              " trials, orig wrong " & integer'image(n_o) & ", new wrong " & integer'image(n_n) severity note;
                when 2 => report "S5 (iii) mode no db->db, then V2: " & integer'image(12 * S5_REPS) &
                              " trials, orig wrong " & integer'image(n_o) & ", new wrong " & integer'image(n_n) severity note;
                when others => report "S5 (iv) V1 no db, then mode no db->db: " & integer'image(12 * S5_REPS) &
                              " trials, orig wrong " & integer'image(n_o) & ", new wrong " & integer'image(n_n) severity note;
            end case;
        end loop;

        ------------------------------------------------------------------ S1 double-buffered value
        setup(16#FFFF#, 16#4000#, "0100000");    -- 9 bit, db, pwm/dir; dither off
        wait_cycles(1);
        dmin := 1 sec; dmax := -1 sec;
        for t in 0 to S1_TRIALS - 1 loop
            d1 := rndv;
            d2 := rndv;
            if t mod 4 = 0 then   -- carry and direction cases
                d1 := '0' & d1(30 downto 28) & x"7FF" & d1(15 downto 0);
                d2 := '1' & d2(30 downto 28) & x"800" & d2(15 downto 0);
            end if;
            wait_ref(20);
            wr(0, d1);                               -- W1, pending until the next cycle start
            wait_ref(512 - 2 - (t mod 12));          -- 2..13 refcounts before the cycle start
            wait until rising_edge(clk);
            strobe(0, d2);
            wait until rising_edge(clk);
            t_strobe := now;                         -- the edge where W2 is loaded into the pre-register
            unstrobe;
            wait for 20 * HP;
            t_cs := t_last_cs;                       -- the cycle start next to t_strobe (before or after it)
            wait_cycles(2);
            check_val("S1", d2, ok_o, ok_n);
            n_s1 := n_s1 + 1;
            if not ok_o then
                s1_fail_o := s1_fail_o + 1;
                if nfailmsg < 10 then
                    nfailmsg := nfailmsg + 1;
                    report "S1 orig wrong value: W2 loaded at " & time'image(t_strobe) & ", cycle start edge at " &
                        time'image(t_cs) & " (t_W2 - cycle start = " & time'image(t_strobe - t_cs) & ")" severity note;
                end if;
                if t_strobe - t_cs < dmin then dmin := t_strobe - t_cs; end if;
                if t_strobe - t_cs > dmax then dmax := t_strobe - t_cs; end if;
            end if;
            if not ok_n then s1_fail_n := s1_fail_n + 1; end if;
        end loop;
        report "S1 double-buffered value, W2 swept across the cycle start: " & integer'image(n_s1) &
            " trials, orig wrong " & integer'image(s1_fail_o) & ", new wrong " & integer'image(s1_fail_n) severity note;
        if s1_fail_o > 0 then
            report "S1 orig failures had t_W2 - cycle start in [" &
                time'image(dmin) & ", " & time'image(dmax) & "]" severity note;
        end if;

        ------------------------------------------------------------------ S2 close writes (no db)
        setup(16#FFFF#, 16#4000#, "0000000");
        wait_cycles(1);
        for rep in 1 to S2_REPS loop
            for m in 1 to 6 loop
                for reg in 0 to 3 loop
                    d1 := rndv; d2 := rndv;
                    if reg = 1 then   -- mode: keep db off, dither off; vary width and output mode
                        d1 := x"000000" & "000" & d1(4 downto 0);
                        d2 := x"000000" & "000" & d2(4 downto 0);
                    elsif reg >= 2 then  -- rates: keep the PWM rate high so the test stays short
                        d1 := x"0000" & '1' & d1(14 downto 0);
                        d2 := x"0000" & '1' & d2(14 downto 0);
                    end if;
                    idle(rnd(3));
                    wr2(reg, d1, reg, d2, m);
                    idle(SETTLE);
                    case reg is
                        when 0 => check_val("S2 value m=" & integer'image(m), d2, ok_o, ok_n);
                        when 1 =>
                            ok_o := mode_o = d2(5 downto 0) and dmode_o = d2(6 downto 0);
                            ok_n := mode_n = d2(5 downto 0) and dmode_n = d2(6 downto 0);
                            check("S2 mode m=" & integer'image(m), ok_o, ok_n);
                        when 2 =>
                            ok_o := prate_o = d2(15 downto 0); ok_n := prate_n = d2(15 downto 0);
                            check("S2 pwm rate m=" & integer'image(m), ok_o, ok_n);
                        when others =>
                            ok_o := drate_o = d2(15 downto 0); ok_n := drate_n = d2(15 downto 0);
                            check("S2 pdm rate m=" & integer'image(m), ok_o, ok_n);
                    end case;
                    s2_trials(m) := s2_trials(m) + 1;
                    if not ok_o then s2_fail_o(m) := s2_fail_o(m) + 1; end if;
                    if not ok_n then s2_fail_n(m) := s2_fail_n(m) + 1; end if;
                    if reg = 1 then   -- restore 9 bit pwm/dir no db for the next trials
                        wr(1, x"00000000"); idle(SETTLE);
                    end if;
                end loop;
            end loop;
        end loop;
        for m in 1 to 6 loop
            report "S2 two writes " & integer'image(m) & " clklow cycle(s) apart: " & integer'image(s2_trials(m)) &
                " trials, orig wrong " & integer'image(s2_fail_o(m)) & ", new wrong " & integer'image(s2_fail_n(m)) severity note;
        end loop;

        ------------------------------------------------------------------ S6 random bursts
        setup(16#FFFF#, 16#4000#, "0000000");
        n_o := 0; n_n := 0;
        for b in 1 to S6_BURSTS loop
            reg := rnd(4); nw := 1 + rnd(5);
            for i in 1 to nw loop
                case reg is
                    when 0 => last := rndv;
                    when 1 => last := x"000000" & "000" & std_logic_vector(to_unsigned(rnd(32), 5));
                    when others => last := x"0000" & '1' & std_logic_vector(to_unsigned(rnd(32768), 15));
                end case;
                wait until rising_edge(clk); strobe(reg, last);
                if rnd(3) /= 0 then wait until rising_edge(clk); unstrobe; idle(rnd(8)); end if;
            end loop;
            wait until rising_edge(clk); unstrobe;
            idle(2 * SETTLE);
            case reg is
                when 0 =>
                    ok_o := val_ok(val_o, dir_o, last) and val_ok(dval_o, ddir_o, last) and dith_o = last(15 downto 12);
                    ok_n := val_ok(val_n, dir_n, last) and val_ok(dval_n, ddir_n, last) and dith_n = last(15 downto 12);
                when 1 =>
                    ok_o := mode_o = last(5 downto 0) and dmode_o = last(6 downto 0);
                    ok_n := mode_n = last(5 downto 0) and dmode_n = last(6 downto 0);
                when 2 => ok_o := prate_o = last(15 downto 0); ok_n := prate_n = last(15 downto 0);
                when others => ok_o := drate_o = last(15 downto 0); ok_n := drate_n = last(15 downto 0);
            end case;
            check("S6 burst reg " & integer'image(reg) & " writes " & integer'image(nw), ok_o, ok_n);
            if not ok_o then n_o := n_o + 1; end if;
            if not ok_n then n_n := n_n + 1; end if;
            if reg = 1 then wr(1, x"00000000"); idle(SETTLE); end if;
        end loop;
        report "S6 random bursts: " & integer'image(S6_BURSTS) & " bursts, orig wrong " & integer'image(n_o) &
            ", new wrong " & integer'image(n_n) severity note;

        ------------------------------------------------------------------ summary
        wait for 1 us;
        report "MONITOR orig: value " & integer'image(hits(0)) & ", mode " & integer'image(hits(1)) &
            ", dpwm value " & integer'image(hits(2)) & ", dpwm mode " & integer'image(hits(3)) &
            ", pwm rate " & integer'image(hits(4)) & ", pdm rate " & integer'image(hits(5)) &
            " captures within T_SU/T_H of a pre-register change" severity note;
        report "MONITOR new: value " & integer'image(hits(16)) & ", mode " & integer'image(hits(17)) &
            ", dpwm value " & integer'image(hits(18)) & ", dpwm mode " & integer'image(hits(19)) &
            ", pwm rate " & integer'image(hits(20)) & ", pdm rate " & integer'image(hits(21)) severity note;
        report "REPRO orig: " & integer'image(fails_o) & " wrong final values, " &
            integer'image(hits(0) + hits(1) + hits(2) + hits(3) + hits(4) + hits(5)) & " monitor hits" severity note;
        if fails_n = 0 and lock_diff = 0 and
           hits(16) + hits(17) + hits(18) + hits(19) + hits(20) + hits(21) = 0 then
            report "RESULT: PASS (new: 0 wrong values, 0 monitor hits, 0 lockstep differences; HCLK_PS " &
                integer'image(HCLK_PS) & " PHASE_PS " & integer'image(PHASE_PS) & ")" severity note;
        else
            report "RESULT: FAIL (new: " & integer'image(fails_n) & " wrong values, lockstep " &
                integer'image(lock_diff) & ", monitor " &
                integer'image(hits(16) + hits(17) + hits(18) + hits(19) + hits(20) + hits(21)) &
                "; HCLK_PS " & integer'image(HCLK_PS) & " PHASE_PS " & integer'image(PHASE_PS) & ")" severity note;
        end if;
        done <= true;
        wait;
    end process;
end sim;
