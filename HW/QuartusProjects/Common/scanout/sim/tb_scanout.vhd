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
-- Self-checking testbench of the video scan-out block scanout.vhd (VHDL-2008, Questa). Not part
-- of any Quartus project. Runner: run-scanout.sh (README.md).
--
-- Parts
--   * AXI3 memory model on the read port (mem_clk): accepts reads with random ARREADY gaps,
--     returns each burst after MEM_LAT clocks with random RVALID gaps. The content of byte
--     address a is a fixed hash of a (mem_byte), so every pixel of every frame buffer is known.
--     RID is the ARID of the burst; bursts are answered in request order.
--     Checks: ARSIZE 16 bytes, INCR, ARLEN = BURST_LEN - 1, ARID, address aligned to the burst
--     size and inside one of the frame buffers used, no 4 KiB crossing, ARVALID held and ARADDR
--     stable until ARREADY (not checked across the block reset of S10), at most MAX_OUTSTANDING
--     bursts outstanding per ARID (each epoch has its own ID), no write channel
--     activity, no read request before the first enable and none while stopped.
--   * Video checker (pix_clk): timing against the mode generics (with VESA_CHECK the generics
--     must be the VESA DMT 1024x768 at 60 Hz numbers and pix_clk 65 MHz +-0.5 %): DE run length,
--     HS front porch, width and period, DE back porch, active lines per frame, VS width, VS edges
--     together with HS leading edges, front/back porch lines, frame period, sync polarity, RGB 0
--     outside DE, idle outputs while stopped. Pixels: exact comparison with the expected frame
--     buffer of each frame; in the frame with the injected stall a pixel may instead repeat the
--     previous one (underrun), and the repeats are counted.
--   * Scenario (csr_clk, Avalon register accesses):
--       S0 reset: outputs idle, no bus traffic until enabled; ID/CONFIG/MODE registers; FB_BASE
--          low 12 bits read as 0
--       S1 enable with base B0: frames 1, 2, 3 exact (B0)
--       S2 base B1 written in the active area of frame 3: frame 3 entirely B0, frame 4 entirely B1
--       S3 underrun: in frame 5 the memory model holds ARREADY low for longer than the FIFO lasts;
--          frame 5 may repeat pixels, frame 6 exact again
--       S4 disable in the active area of frame 7: frame 7 complete and exact, then outputs idle and
--          no new read requests for IDLE_LINES lines
--       S5 base B2 written while stopped, enable: frames 8, 9 exact (B2)
--       S6 one read response with SLVERR in frame 9: data still used, STATUS error count 1
--       S7 registers: FRAMES = completed frames, UNDERRUNS = repeats seen by the checker,
--          RUNNING; disable again, outputs idle
--       S8 enable (B0); from frame 11 line V/3 the memory model accepts reads and never answers
--          them; disable in frame 11 (frame completed, repeats allowed), answers back to normal,
--          enable: the reader must give up on the lost reads (flush) and frame 12 is exact
--       S9 from frame 13 line LATE_LINE two reads are answered LATE_CYC memory clocks late (all
--          later answers wait behind them): frame 13 may repeat pixels, the reader flushes at
--          the next frame start and must drop the late answers (old ID); frame 14 exact; STATUS
--          shows 2 flushes, UNDERRUNS = repeats seen
--       S10 block reset (reset_n) in the middle of a read burst in frame 15 while the memory
--          model holds back the answers to the reads issued before it: registers back to reset
--          values, outputs idle, no requests; enable with B1; 4 lines later the held answers
--          (old ID) come, before those for frame 16; frame 16 exact, no flush, FRAMES 1
--       A watchdog ends the run with FAIL after 40 frame times if the scenario has not finished.
--       The reader's outstanding counters are natural subtypes: a count below 0 would stop the
--       simulation with a range error.
-- Result line: "RESULT: PASS" when every check passed, else "RESULT: FAIL (<n> errors)".
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity tb_scanout is
    generic (
        BPP             : positive := 32;
        BURST_LEN       : positive := 16;
        MAX_OUTSTANDING : positive := 4;
        FIFO_ADDR_BITS  : positive := 9;
        H_ACTIVE        : positive := 1024;
        H_FP            : positive := 24;
        H_SYNC          : positive := 136;
        H_BP            : positive := 160;
        V_ACTIVE        : positive := 768;
        V_FP            : positive := 3;
        V_SYNC          : positive := 6;
        V_BP            : positive := 29;
        VESA_CHECK      : boolean  := true;
        CSR_PS          : positive := 20000;    -- 50 MHz
        MEM_PS          : positive := 7692;     -- 130 MHz
        PIX_PS          : positive := 15384;    -- 65 MHz
        PIX_PHASE_PS    : natural  := 1300;
        MEM_LAT         : positive := 24;       -- memory clocks from AR accept to first beat
        FLUSH_TIMEOUT   : positive := 16384;    -- DUT generic (mem clocks)
        SEED            : positive := 7
    );
end entity tb_scanout;

architecture sim of tb_scanout is
    constant H_TOTAL     : positive := H_ACTIVE + H_FP + H_SYNC + H_BP;
    constant V_TOTAL     : positive := V_ACTIVE + V_FP + V_SYNC + V_BP;
    constant PIXELS      : positive := H_ACTIVE * V_ACTIVE;
    constant FRAME_BYTES : positive := PIXELS * BPP / 8;
    constant DEPTH       : positive := 2 ** FIFO_ADDR_BITS;
    constant LINE_WORDS  : positive := H_ACTIVE * BPP / 128;
    -- stall longer than the FIFO lasts: twice the FIFO in lines plus two lines
    constant STALL_LINES : positive := 2 * ((DEPTH + LINE_WORDS - 1) / LINE_WORDS) + 2;
    constant IDLE_LINES  : positive := 12;

    constant B0 : unsigned(31 downto 0) := x"3F000000";
    constant B1 : unsigned(31 downto 0) := x"3E400000";
    constant B2 : unsigned(31 downto 0) := x"20001000";

    signal reset_n   : std_logic := '0';
    signal csr_clk   : std_logic := '0';
    signal mem_clk   : std_logic := '0';
    signal pix_clk   : std_logic := '0';
    signal done      : boolean := false;

    signal csr_address       : std_logic_vector(4 downto 0) := (others => '0');
    signal csr_read          : std_logic := '0';
    signal csr_write         : std_logic := '0';
    signal csr_writedata     : std_logic_vector(31 downto 0) := (others => '0');
    signal csr_byteenable    : std_logic_vector(3 downto 0) := "1111";
    signal csr_readdata      : std_logic_vector(31 downto 0);
    signal csr_readdatavalid : std_logic;
    signal csr_waitrequest   : std_logic;

    signal arid    : std_logic_vector(7 downto 0);
    signal araddr  : std_logic_vector(31 downto 0);
    signal arlen   : std_logic_vector(3 downto 0);
    signal arsize  : std_logic_vector(2 downto 0);
    signal arburst : std_logic_vector(1 downto 0);
    signal arlock  : std_logic_vector(1 downto 0);
    signal arcache : std_logic_vector(3 downto 0);
    signal arprot  : std_logic_vector(2 downto 0);
    signal arvalid : std_logic;
    signal arready : std_logic := '0';
    signal rid     : std_logic_vector(7 downto 0) := (others => '0');
    signal rdata   : std_logic_vector(127 downto 0) := (others => '0');
    signal rresp   : std_logic_vector(1 downto 0) := "00";
    signal rlast   : std_logic := '0';
    signal rvalid  : std_logic := '0';
    signal rready  : std_logic;
    signal awid    : std_logic_vector(7 downto 0);
    signal awaddr  : std_logic_vector(31 downto 0);
    signal awlen   : std_logic_vector(3 downto 0);
    signal awsize  : std_logic_vector(2 downto 0);
    signal awburst : std_logic_vector(1 downto 0);
    signal awlock  : std_logic_vector(1 downto 0);
    signal awcache : std_logic_vector(3 downto 0);
    signal awprot  : std_logic_vector(2 downto 0);
    signal awvalid : std_logic;
    signal wid     : std_logic_vector(7 downto 0);
    signal wdata   : std_logic_vector(127 downto 0);
    signal wstrb   : std_logic_vector(15 downto 0);
    signal wlast   : std_logic;
    signal wvalid  : std_logic;
    signal bready  : std_logic;

    signal vid_r, vid_g, vid_b : std_logic_vector(7 downto 0);
    signal vid_de, vid_hs, vid_vs : std_logic;

    -- scenario <-> models
    signal exp_base_next : unsigned(31 downto 0) := B0;   -- base of the next frame to start
    -- lines the reader runs ahead of the output (FIFO contents)
    constant FIFO_LINES  : positive := (DEPTH + LINE_WORDS - 1) / LINE_WORDS;
    -- S9: late responses come this many memory clocks after the request: more than the rest of
    -- the frame after the late window (FIFO_LINES + 2 lines) plus FLUSH_TIMEOUT
    constant LATE_CYC    : positive := (FIFO_LINES + 3) * H_TOTAL * PIX_PS / MEM_PS
                                       + FLUSH_TIMEOUT + FLUSH_TIMEOUT / 2;
    constant LATE_LINE   : natural := V_ACTIVE - FIFO_LINES - 2;   -- S9 late window start
    constant LATE_BURSTS : positive := 2;
    function is_tol(n : natural) return boolean is   -- frames in which repeats are allowed
    begin
        return n = 5 or n = 11 or n = 13;
    end function;
    signal stall         : boolean := false;              -- memory model: ARREADY held low
    signal err_inject    : boolean := false;              -- memory model: next beat SLVERR
    signal err_done      : boolean := false;
    signal ar_allowed    : boolean := false;              -- read requests may appear
    signal blackhole     : boolean := false;              -- S8: accepted reads never answered
    signal late_req      : boolean := false;              -- S9: next reads answered late
    signal late_done     : boolean := false;
    signal mid_burst     : boolean := false;              -- S10: a burst is half delivered
    signal r_hold        : boolean := false;              -- S10: no new R beats meanwhile
    signal reset_window  : boolean := false;              -- S10: block reset in progress
    signal ignore_vid    : boolean := false;              -- S10: video checks off
    signal expect_idle   : boolean := true;               -- video outputs must be idle

    -- checker -> scenario
    signal cur_frame     : natural := 0;    -- frames started (first DE)
    signal cur_line      : natural := 0;    -- DE lines in the current frame
    signal frames_done   : natural := 0;    -- frames with all V_ACTIVE lines
    signal repeats_total : natural := 0;
    signal ar_count      : natural := 0;

    -- error counters, one per process (summed at the end)
    signal err_csr, err_mem, err_vid : natural := 0;

    -- content of byte address a
    function mem_byte(a : unsigned(31 downto 0)) return std_logic_vector is
        variable x : unsigned(63 downto 0);
    begin
        x := a * unsigned'(x"9E3779B1");
        return std_logic_vector(x(31 downto 24) xor x(15 downto 8) xor x(7 downto 0));
    end function;

    function mem_word(a : unsigned(31 downto 0)) return std_logic_vector is
        variable w : std_logic_vector(127 downto 0);
    begin
        for i in 0 to 15 loop
            w(8 * i + 7 downto 8 * i) := mem_byte(a + i);
        end loop;
        return w;
    end function;

    -- expected 24-bit RGB of pixel n of the frame buffer at base
    function exp_pixel(base : unsigned(31 downto 0); n : natural) return std_logic_vector is
        variable a : unsigned(31 downto 0);
        variable p : std_logic_vector(15 downto 0);
    begin
        if BPP = 32 then
            a := base + to_unsigned(4 * n, 32);
            return mem_byte(a + 2) & mem_byte(a + 1) & mem_byte(a);
        else
            a := base + to_unsigned(2 * n, 32);
            p := mem_byte(a + 1) & mem_byte(a);
            return p(15 downto 11) & p(15 downto 13) & p(10 downto 5) & p(10 downto 9)
                 & p(4 downto 0) & p(4 downto 2);
        end if;
    end function;

    function in_frame(a : unsigned(31 downto 0); base : unsigned(31 downto 0)) return boolean is
    begin
        return a >= base and a < base + FRAME_BYTES;
    end function;
begin
    csr_clk <= not csr_clk after (CSR_PS / 2) * 1 ps when not done;
    mem_clk <= not mem_clk after (MEM_PS / 2) * 1 ps when not done;
    pix_gen : process
    begin
        wait for PIX_PHASE_PS * 1 ps;
        while not done loop
            pix_clk <= '1';
            wait for (PIX_PS / 2) * 1 ps;
            pix_clk <= '0';
            wait for (PIX_PS - PIX_PS / 2) * 1 ps;
        end loop;
        wait;
    end process;

    dut : entity work.scanout
        generic map (
            BPP => BPP, BURST_LEN => BURST_LEN, MAX_OUTSTANDING => MAX_OUTSTANDING,
            FIFO_ADDR_BITS => FIFO_ADDR_BITS, AXI_ID => 5, FLUSH_TIMEOUT => FLUSH_TIMEOUT,
            H_ACTIVE => H_ACTIVE, H_FP => H_FP, H_SYNC => H_SYNC, H_BP => H_BP,
            V_ACTIVE => V_ACTIVE, V_FP => V_FP, V_SYNC => V_SYNC, V_BP => V_BP,
            HS_POL => '0', VS_POL => '0'
        )
        port map (
            reset_n => reset_n,
            csr_clk => csr_clk, csr_address => csr_address, csr_read => csr_read,
            csr_write => csr_write, csr_writedata => csr_writedata,
            csr_byteenable => csr_byteenable, csr_readdata => csr_readdata,
            csr_readdatavalid => csr_readdatavalid, csr_waitrequest => csr_waitrequest,
            mem_clk => mem_clk,
            axi_arid => arid, axi_araddr => araddr, axi_arlen => arlen, axi_arsize => arsize,
            axi_arburst => arburst, axi_arlock => arlock, axi_arcache => arcache,
            axi_arprot => arprot, axi_arvalid => arvalid, axi_arready => arready,
            axi_rid => rid, axi_rdata => rdata, axi_rresp => rresp, axi_rlast => rlast,
            axi_rvalid => rvalid, axi_rready => rready,
            axi_awid => awid, axi_awaddr => awaddr, axi_awlen => awlen, axi_awsize => awsize,
            axi_awburst => awburst, axi_awlock => awlock, axi_awcache => awcache,
            axi_awprot => awprot, axi_awvalid => awvalid, axi_awready => '0',
            axi_wid => wid, axi_wdata => wdata, axi_wstrb => wstrb, axi_wlast => wlast,
            axi_wvalid => wvalid, axi_wready => '0',
            axi_bid => (others => '0'), axi_bresp => "00", axi_bvalid => '0', axi_bready => bready,
            pix_clk => pix_clk,
            vid_r => vid_r, vid_g => vid_g, vid_b => vid_b,
            vid_de => vid_de, vid_hs => vid_hs, vid_vs => vid_vs
        );

    ---------------------------------------------------------------------------------------------
    -- AXI3 memory model
    ---------------------------------------------------------------------------------------------
    mem : process
        constant QN : positive := 64;
        type addr_arr is array (0 to QN - 1) of unsigned(31 downto 0);
        type time_arr is array (0 to QN - 1) of natural;
        variable q_addr  : addr_arr;
        variable q_time  : time_arr;
        type id_arr is array (0 to QN - 1) of std_logic_vector(7 downto 0);
        type cnt_arr is array (0 to 255) of natural;
        variable q_id    : id_arr;
        variable id_out  : cnt_arr := (others => 0);   -- outstanding bursts per ARID
        variable late_n  : natural := 0;
        variable q_head, q_tail, q_n : natural := 0;
        variable beat    : natural := 0;
        variable cyc     : natural := 0;
        variable s1, s2  : positive := SEED;
        variable rnd     : real;
        variable prev_v  : std_logic := '0';
        variable prev_r  : std_logic := '0';
        variable prev_a  : std_logic_vector(31 downto 0) := (others => '0');
        variable a       : unsigned(31 downto 0);
        variable errs    : natural := 0;
        variable ar_cnt  : natural := 0;
        variable rv      : std_logic := '0';
        variable err_pending : boolean := false;
        procedure fail(msg : string) is
        begin
            errs := errs + 1;
            if errs <= 20 then
                report "MEM: " & msg severity error;
            end if;
            err_mem <= errs;
        end procedure;
    begin
        s1 := SEED; s2 := SEED * 3 + 1;
        loop
            wait until rising_edge(mem_clk);
            exit when done;
            cyc := cyc + 1;

            -- checks on the values the DUT drives in this clock (sampled before our update)
            if awvalid /= '0' or wvalid /= '0' then
                fail("write channel active");
            end if;
            if bready /= '1' then
                fail("BREADY not 1");
            end if;
            if prev_v = '1' and prev_r = '0' and not reset_window then
                if arvalid /= '1' then
                    fail("ARVALID dropped before ARREADY");
                elsif araddr /= prev_a then
                    fail("ARADDR changed while waiting for ARREADY");
                end if;
            end if;
            if arvalid = '1' and not ar_allowed and not (prev_v = '1' and prev_r = '0') then
                fail("read request while not allowed (reset, before enable or stopped)");
            end if;
            if rvalid = '1' and rready /= '1' then
                fail("RREADY low (the reader must always accept)");
            end if;

            -- R channel: beat handed over in this clock
            if rv = '1' and rready = '1' then
                beat := beat + 1;
                if beat = BURST_LEN then
                    beat   := 0;
                    q_n    := q_n - 1;
                    id_out(to_integer(unsigned(q_id(q_head)))) :=
                        id_out(to_integer(unsigned(q_id(q_head)))) - 1;
                    q_head := (q_head + 1) mod QN;
                end if;
                rv := '0';
            end if;

            -- AR channel: request accepted in this clock
            if arvalid = '1' and arready = '1' then
                a := unsigned(araddr);
                ar_cnt := ar_cnt + 1;
                ar_count <= ar_cnt;
                if arsize /= "100" then fail("ARSIZE not 16 bytes"); end if;
                if arburst /= "01" then fail("ARBURST not INCR"); end if;
                if to_integer(unsigned(arlen)) /= BURST_LEN - 1 then fail("ARLEN wrong"); end if;
                if arid(7 downto 4) /= x"5" then fail("ARID wrong"); end if;
                if arlock /= "00" then fail("ARLOCK not normal"); end if;
                if to_integer(a(11 downto 0)) mod (16 * BURST_LEN) /= 0 then fail("address not burst aligned"); end if;
                if (to_integer(a(11 downto 0)) + 16 * BURST_LEN) > 4096 then fail("burst crosses 4 KiB"); end if;
                if not (in_frame(a, B0) or in_frame(a, B1) or in_frame(a, B2)) then
                    fail("address outside the frame buffers: " & to_hstring(a));
                end if;
                if blackhole then
                    null;              -- S8: accepted and never answered
                else
                    q_addr(q_tail) := a;
                    q_time(q_tail) := cyc + MEM_LAT;
                    if late_req and late_n < LATE_BURSTS then
                        -- S9: answered late; the queue is in order, so everything after waits
                        q_time(q_tail) := cyc + LATE_CYC;
                        late_n := late_n + 1;
                        if late_n = LATE_BURSTS then
                            late_done <= true;
                        end if;
                    end if;
                    q_id(q_tail) := arid;
                    q_tail := (q_tail + 1) mod QN;
                    q_n    := q_n + 1;
                    if q_n > QN - 1 then
                        fail("memory model queue overflow");
                    end if;
                    id_out(to_integer(unsigned(arid))) := id_out(to_integer(unsigned(arid))) + 1;
                    -- the limit holds per ID: after a flush the reader uses a new epoch (ID)
                    -- while old reads may still be outstanding
                    if id_out(to_integer(unsigned(arid))) > MAX_OUTSTANDING then
                        fail("more than MAX_OUTSTANDING bursts outstanding with one ID");
                    end if;
                end if;
            end if;
            prev_v := arvalid;
            prev_r := arready;
            prev_a := araddr;

            -- next ARREADY: random gaps, none while stalled
            uniform(s1, s2, rnd);
            if stall or rnd < 0.25 then
                arready <= '0';
            else
                arready <= '1';
            end if;

            -- next R beat
            if rv = '0' and q_n > 0 and cyc >= q_time(q_head) and not r_hold then
                uniform(s1, s2, rnd);
                if rnd >= 0.2 then
                    rv := '1';
                end if;
            end if;
            if rv = '1' then
                rdata <= mem_word(q_addr(q_head) + to_unsigned(16 * beat, 32));
                rid   <= q_id(q_head);
                if beat = BURST_LEN - 1 then rlast <= '1'; else rlast <= '0'; end if;
                if err_inject and not err_done and not err_pending then
                    rresp <= "10";       -- SLVERR, once
                    err_pending := true;
                    err_done <= true;
                else
                    rresp <= "00";
                end if;
            else
                rlast <= '0';
                rresp <= "00";
            end if;
            rvalid <= rv;
            mid_burst <= rv = '1' and (BURST_LEN < 3 or (beat >= 1 and beat <= BURST_LEN - 2));
        end loop;
        err_mem <= errs;
        wait;
    end process;

    ---------------------------------------------------------------------------------------------
    -- video checker
    ---------------------------------------------------------------------------------------------
    vid : process
        variable errs       : natural := 0;
        variable t          : natural := 0;          -- pixel clocks
        variable de_p : std_logic := '0';
        variable hs_p, vs_p : std_logic := '1';
        variable de_rise, de_fall, hs_lead, hs_trail, vs_lead, vs_trail : integer := -1;
        variable hs_lead_prev : integer := -1;
        variable vs_lead_prev : integer := -1;
        variable de_run     : natural := 0;
        variable lines      : natural := 0;          -- DE lines in the current frame
        variable in_frm     : boolean := false;
        variable frame_no   : natural := 0;
        variable fdone      : natural := 0;
        variable base       : unsigned(31 downto 0) := B0;
        variable tol        : boolean := false;
        variable n          : natural := 0;          -- next expected pixel index
        variable last_out   : std_logic_vector(23 downto 0) := (others => '0');
        variable outp, e    : std_logic_vector(23 downto 0);
        variable reps, reps_total : natural := 0;
        variable mism       : natural := 0;
        variable hs_since_de, hs_since_vs : natural := 0;
        variable vs_seen_after_de : boolean := false;
        variable have_prev_frame : boolean := false;
        variable sync_active : boolean := false;
        procedure fail(msg : string) is
        begin
            errs := errs + 1;
            if errs <= 30 then
                report "VID: " & msg & " (frame " & integer'image(frame_no) & ", line "
                    & integer'image(lines) & ")" severity error;
            end if;
            err_vid <= errs;
        end procedure;
    begin
        if VESA_CHECK then
            assert H_ACTIVE = 1024 and H_FP = 24 and H_SYNC = 136 and H_BP = 160
               and V_ACTIVE = 768 and V_FP = 3 and V_SYNC = 6 and V_BP = 29
                report "VID: VESA_CHECK with non-VESA mode generics" severity failure;
            -- 65.000 MHz +- 0.5 % (VESA DMT pixel clock tolerance)
            assert real(PIX_PS) >= 1.0e6 / 65.0 * 0.995 and real(PIX_PS) <= 1.0e6 / 65.0 * 1.005
                report "VID: VESA_CHECK with pixel clock not 65 MHz" severity failure;
            report "VID: checking VESA DMT 1024x768@60: H 1024/24/136/160, V 768/3/6/29, -hsync -vsync, pixel clock "
                & real'image(1.0e6 / real(PIX_PS)) & " MHz";
        end if;
        loop
            wait until rising_edge(pix_clk);
            exit when done;
            t := t + 1;
            if t <= 4 or ignore_vid then
                -- before the first clocks of the DUT's reset (outputs not yet defined), or
                -- around a block reset in the middle of a frame (S10): no checks, frame state
                -- forgotten
                if ignore_vid then
                    in_frm := false;
                    lines := 0;
                    have_prev_frame := false;
                    sync_active := false;
                    hs_since_de := 0;
                    vs_seen_after_de := false;
                    vs_lead := -1;
                end if;
                de_p := vid_de; hs_p := vid_hs; vs_p := vid_vs;
                next;
            end if;

            -- idle outputs
            if vid_de = '0' and (vid_r /= x"00" or vid_g /= x"00" or vid_b /= x"00") then
                fail("RGB not 0 outside DE");
            end if;
            if expect_idle and (vid_de /= '0' or vid_hs /= '1' or vid_vs /= '1') then
                fail("outputs not idle");
            end if;

            -- HS edges (active low)
            if hs_p = '1' and vid_hs = '0' then
                hs_lead_prev := hs_lead;
                hs_lead := t;
                if hs_lead_prev >= 0 and sync_active and hs_lead - hs_lead_prev /= H_TOTAL then
                    fail("HS period " & integer'image(hs_lead - hs_lead_prev));
                end if;
                sync_active := true;
                if de_fall >= 0 and de_fall > hs_trail and hs_lead - de_fall /= H_FP
                   and lines > 0 and hs_since_de = 0 then
                    fail("HS front porch " & integer'image(hs_lead - de_fall));
                end if;
                hs_since_de := hs_since_de + 1;
                hs_since_vs := hs_since_vs + 1;
            end if;
            if hs_p = '0' and vid_hs = '1' then
                hs_trail := t;
                if hs_trail - hs_lead /= H_SYNC then
                    fail("HS width " & integer'image(hs_trail - hs_lead));
                end if;
            end if;

            -- VS edges (active low)
            if vs_p = '1' and vid_vs = '0' then
                vs_lead_prev := vs_lead;
                vs_lead := t;
                if vid_hs /= '0' or hs_p /= '1' then
                    fail("VS leading edge not with an HS leading edge");
                end if;
                if have_prev_frame then
                    -- HS leading edges after the last DE and before this VS (this one excluded)
                    if hs_since_de - 1 /= V_FP then
                        fail("vertical front porch " & integer'image(hs_since_de - 1) & " lines");
                    end if;
                    if vs_lead_prev >= 0 and vs_lead - vs_lead_prev /= H_TOTAL * V_TOTAL then
                        fail("frame period " & integer'image(vs_lead - vs_lead_prev));
                    end if;
                end if;
                if in_frm then
                    fail("VS inside the active area");
                end if;
            end if;
            if vs_p = '0' and vid_vs = '1' then
                vs_trail := t;
                if vid_hs /= '0' or hs_p /= '1' then
                    fail("VS trailing edge not with an HS leading edge");
                end if;
                if vs_trail - vs_lead /= V_SYNC * H_TOTAL then
                    fail("VS width " & integer'image(vs_trail - vs_lead));
                end if;
                hs_since_vs := 0;
                vs_seen_after_de := true;
            end if;

            -- DE
            if de_p = '0' and vid_de = '1' then
                de_rise := t;
                if hs_trail >= 0 and lines > 0 and de_rise - hs_trail /= H_BP then
                    fail("HS back porch " & integer'image(de_rise - hs_trail));
                end if;
                if not in_frm then
                    -- first line of a frame
                    if not vs_seen_after_de then
                        fail("frame without VS");
                    elsif hs_since_vs /= V_BP then
                        fail("vertical back porch " & integer'image(hs_since_vs) & " lines");
                    end if;
                    if hs_trail >= 0 and de_rise - hs_trail /= H_BP then
                        fail("HS back porch " & integer'image(de_rise - hs_trail));
                    end if;
                    in_frm   := true;
                    frame_no := frame_no + 1;
                    cur_frame <= frame_no;
                    lines    := 0;
                    cur_line <= 0;
                    base     := exp_base_next;
                    tol      := is_tol(frame_no);
                    n        := 0;
                    last_out := (others => '0');
                    reps     := 0;
                    mism     := 0;
                end if;
                de_run := 0;
            end if;
            if vid_de = '1' then
                if not in_frm then
                    fail("DE outside a frame");
                end if;
                de_run := de_run + 1;
                outp := vid_r & vid_g & vid_b;
                e := exp_pixel(base, n);
                if not tol then
                    if outp /= e then
                        mism := mism + 1;
                        if mism <= 5 then
                            fail("pixel " & integer'image(n) & " is " & to_hstring(outp)
                                 & ", expected " & to_hstring(e));
                        else
                            errs := errs + 1;
                            err_vid <= errs;
                        end if;
                    end if;
                    n := n + 1;
                else
                    if outp = e then
                        n := n + 1;
                    elsif outp = last_out then
                        reps := reps + 1;
                    else
                        mism := mism + 1;
                        if mism <= 5 then
                            fail("pixel " & integer'image(n) & " is " & to_hstring(outp)
                                 & ", expected " & to_hstring(e) & " or a repeat of "
                                 & to_hstring(last_out));
                        else
                            errs := errs + 1;
                            err_vid <= errs;
                        end if;
                    end if;
                end if;
                last_out := outp;
            end if;
            if de_p = '1' and vid_de = '0' then
                de_fall := t;
                if de_run /= H_ACTIVE then
                    fail("DE run " & integer'image(de_run));
                end if;
                lines := lines + 1;
                cur_line <= lines;
                hs_since_de := 0;
                if lines = V_ACTIVE then
                    in_frm := false;
                    fdone  := fdone + 1;
                    frames_done <= fdone;
                    have_prev_frame := true;
                    vs_seen_after_de := false;
                    if tol then
                        reps_total := reps_total + reps;
                        repeats_total <= reps_total;
                        report "VID: frame " & integer'image(frame_no) & " (stall frame): "
                            & integer'image(reps) & " repeated pixels, " & integer'image(n)
                            & " of " & integer'image(PIXELS) & " frame pixels shown";
                        if reps = 0 then
                            fail("stall frame without underrun (the stall did not reach the output)");
                        end if;
                    else
                        report "VID: frame " & integer'image(frame_no) & " base " & to_hstring(base)
                            & ": " & integer'image(PIXELS - mism) & "/" & integer'image(PIXELS)
                            & " pixels exact";
                    end if;
                end if;
            end if;
            if lines > V_ACTIVE then
                fail("more than V_ACTIVE lines");
            end if;

            -- stopped: no sync; forget the previous frame's porch state
            if expect_idle then
                have_prev_frame := false;
                sync_active := false;
                hs_since_de := 0;
                vs_seen_after_de := false;
                in_frm := false;
                vs_lead := -1;
            end if;

            de_p := vid_de; hs_p := vid_hs; vs_p := vid_vs;
        end loop;
        err_vid <= errs;
        wait;
    end process;

    ---------------------------------------------------------------------------------------------
    -- scenario
    ---------------------------------------------------------------------------------------------
    -- watchdog: the scenario needs about 20 frame times; a design that never reaches a frame
    -- count the scenario waits for would otherwise run for ever
    watchdog : process
        constant LIMIT : time := (40 * H_TOTAL * V_TOTAL) * (PIX_PS * 1 ps);
    begin
        wait for LIMIT;
        if not done then
            report "TB: time limit of 40 frame times reached, scenario not finished" severity error;
            report "RESULT: FAIL (time limit)";
            std.env.stop;
        end if;
        wait;
    end process;

    scen : process
        variable errs : natural := 0;
        variable d    : std_logic_vector(31 downto 0);
        variable n0   : natural;
        variable t0   : time;

        procedure fail(msg : string) is
        begin
            errs := errs + 1;
            report "CSR: " & msg severity error;
            err_csr <= errs;
        end procedure;

        procedure wr(addr : natural; val : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(csr_clk);
            csr_address   <= std_logic_vector(to_unsigned(addr, 5));
            csr_writedata <= val;
            csr_write     <= '1';
            wait until rising_edge(csr_clk);
            csr_write     <= '0';
        end procedure;

        procedure rd(addr : natural; val : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(csr_clk);
            csr_address <= std_logic_vector(to_unsigned(addr, 5));
            csr_read    <= '1';
            wait until rising_edge(csr_clk);
            csr_read    <= '0';
            loop
                wait until rising_edge(csr_clk);
                exit when csr_readdatavalid = '1';
            end loop;
            val := csr_readdata;
        end procedure;

        procedure expect(addr : natural; val : std_logic_vector(31 downto 0); name : string) is
            variable v : std_logic_vector(31 downto 0);
        begin
            rd(addr, v);
            if v /= val then
                fail(name & " = " & to_hstring(v) & ", expected " & to_hstring(val));
            else
                report "CSR: " & name & " = " & to_hstring(v) & " ok";
            end if;
        end procedure;

        procedure wait_pos(frame, line : natural) is
        begin
            if not (cur_frame > frame or (cur_frame = frame and cur_line >= line)) then
                wait until cur_frame > frame or (cur_frame = frame and cur_line >= line);
            end if;
        end procedure;

        procedure pix_wait(npix : natural) is
        begin
            for i in 1 to npix loop
                wait until rising_edge(pix_clk);
            end loop;
        end procedure;
    begin
        report "TB: BPP " & integer'image(BPP) & ", BURST_LEN " & integer'image(BURST_LEN)
            & ", MAX_OUTSTANDING " & integer'image(MAX_OUTSTANDING) & ", FIFO "
            & integer'image(DEPTH) & " words, mode " & integer'image(H_ACTIVE) & "x"
            & integer'image(V_ACTIVE) & " total " & integer'image(H_TOTAL) & "x"
            & integer'image(V_TOTAL) & ", clocks csr/mem/pix " & integer'image(CSR_PS) & "/"
            & integer'image(MEM_PS) & "/" & integer'image(PIX_PS) & " ps, stall "
            & integer'image(STALL_LINES) & " lines, flush timeout " & integer'image(FLUSH_TIMEOUT)
            & ", late answers " & integer'image(LATE_CYC) & " memory clocks";

        -- S0 reset
        reset_n <= '0';
        wait for 500 ns;
        reset_n <= '1';
        wait for 200 ns;
        expect(16#00#, x"53434E31", "ID");
        expect(16#04#, std_logic_vector(to_unsigned(FIFO_ADDR_BITS, 8))
                       & std_logic_vector(to_unsigned(MAX_OUTSTANDING, 8))
                       & std_logic_vector(to_unsigned(BURST_LEN, 8))
                       & std_logic_vector(to_unsigned(BPP, 8)), "CONFIG");
        expect(16#08#, std_logic_vector(to_unsigned(V_ACTIVE, 16))
                       & std_logic_vector(to_unsigned(H_ACTIVE, 16)), "MODE");
        expect(16#0C#, x"00000000", "CTRL after reset");
        expect(16#14#, x"00000000", "STATUS after reset");
        wr(16#10#, std_logic_vector(B0 + 16#123#));
        expect(16#10#, std_logic_vector(B0), "FB_BASE (low 12 bits ignored)");
        -- outputs stay idle and no read request appears for a while (checked by the models)
        pix_wait(4 * H_TOTAL);
        if ar_count /= 0 then fail("read requests before enable"); end if;

        -- S1 enable with B0
        report "TB: S1 enable, base " & to_hstring(B0);
        exp_base_next <= B0;
        ar_allowed  <= true;
        expect_idle <= false;
        wr(16#0C#, x"00000001");

        -- S2 base change inside frame 3
        wait_pos(3, V_ACTIVE / 8);
        report "TB: S2 FB_BASE <= " & to_hstring(B1) & " in frame 3";
        wr(16#10#, std_logic_vector(B1));
        exp_base_next <= B1;

        -- S3 underrun in frame 5
        wait_pos(5, V_ACTIVE / 3);
        report "TB: S3 memory stall of " & integer'image(STALL_LINES) & " lines in frame 5";
        stall <= true;
        pix_wait(STALL_LINES * H_TOTAL);
        stall <= false;

        -- S4 disable inside frame 7
        wait_pos(7, V_ACTIVE / 2);
        report "TB: S4 disable in frame 7";
        wr(16#0C#, x"00000000");
        wait until frames_done = 7;
        -- the generator stops at the end of the last active line (after its HS pulse), plus one
        -- clock of the output stage
        pix_wait(H_TOTAL - H_ACTIVE + 2);
        ar_allowed  <= false;
        expect_idle <= true;
        n0 := ar_count;
        pix_wait(IDLE_LINES * H_TOTAL);
        if ar_count /= n0 then fail("read requests while stopped"); end if;
        rd(16#14#, d);
        if d(0) /= '0' then fail("STATUS.RUNNING still 1 after disable"); end if;
        expect(16#1C#, std_logic_vector(to_unsigned(7, 32)), "FRAMES after disable");

        -- S5 new base while stopped, enable again
        report "TB: S5 FB_BASE <= " & to_hstring(B2) & " while stopped, enable";
        wr(16#10#, std_logic_vector(B2));
        exp_base_next <= B2;
        ar_allowed  <= true;
        expect_idle <= false;
        wr(16#0C#, x"00000001");

        -- S6 one SLVERR response in frame 9
        wait_pos(9, V_ACTIVE / 4);
        report "TB: S6 one SLVERR read response in frame 9";
        err_inject <= true;

        -- S7 registers after frame 9
        wait until frames_done = 9;
        pix_wait(4 * H_TOTAL);
        if not err_done then fail("SLVERR was not injected"); end if;
        rd(16#14#, d);
        if d(0) /= '1' then fail("STATUS.RUNNING not 1"); end if;
        if unsigned(d(31 downto 16)) /= 1 then
            fail("STATUS error count " & integer'image(to_integer(unsigned(d(31 downto 16)))) & ", expected 1");
        else
            report "CSR: STATUS error count 1 ok";
        end if;
        expect(16#1C#, std_logic_vector(to_unsigned(9, 32)), "FRAMES");
        expect(16#18#, std_logic_vector(to_unsigned(repeats_total, 32)), "UNDERRUNS (= repeats seen)");

        wr(16#0C#, x"00000000");
        wait until frames_done = 10;
        pix_wait(H_TOTAL - H_ACTIVE + 2);
        ar_allowed  <= false;
        expect_idle <= true;
        pix_wait(4 * H_TOTAL);
        expect(16#1C#, std_logic_vector(to_unsigned(10, 32)), "FRAMES after frame 10");

        -- S8 responses withheld for good, then disable and enable
        report "TB: S8 responses withheld for good in frame 11, disable, enable";
        wr(16#10#, std_logic_vector(B0));
        exp_base_next <= B0;
        ar_allowed  <= true;
        expect_idle <= false;
        wr(16#0C#, x"00000001");
        wait_pos(11, V_ACTIVE / 3);
        blackhole <= true;
        wait_pos(11, V_ACTIVE / 2);
        wr(16#0C#, x"00000000");
        wait until frames_done = 11;
        pix_wait(H_TOTAL - H_ACTIVE + 2);
        ar_allowed  <= false;
        expect_idle <= true;
        pix_wait(4 * H_TOTAL);
        blackhole <= false;
        ar_allowed  <= true;
        expect_idle <= false;
        wr(16#0C#, x"00000001");          -- frame 12 must be exact again

        -- S9 late responses: answered after the reader has given up on them and restarted
        wait_pos(13, LATE_LINE);
        report "TB: S9 " & integer'image(LATE_BURSTS) & " reads answered " & integer'image(LATE_CYC)
            & " memory clocks late, frame 13 line " & integer'image(LATE_LINE);
        late_req <= true;
        wait until late_done;
        late_req <= false;
        wait until frames_done = 14;
        pix_wait(4 * H_TOTAL);
        rd(16#14#, d);
        if d(15 downto 8) /= x"02" or d(0) /= '1' then
            fail("STATUS " & to_hstring(d) & ": expected RUNNING 1 and 2 flushes (S8, S9)");
        else
            report "CSR: STATUS flush count 2 ok";
        end if;
        expect(16#1C#, std_logic_vector(to_unsigned(14, 32)), "FRAMES after frame 14");
        expect(16#18#, std_logic_vector(to_unsigned(repeats_total, 32)), "UNDERRUNS after frame 14 (= repeats seen)");

        -- S10 block reset in the middle of a burst, responses keep coming after it
        wait_pos(15, V_ACTIVE / 2);
        report "TB: S10 block reset in the middle of a read burst in frame 15";
        ignore_vid   <= true;
        reset_window <= true;
        wait until rising_edge(mem_clk) and mid_burst;
        reset_n <= '0';
        r_hold  <= true;          -- answers to the reads from before the reset come only later
        wait for 200 ns;
        ar_allowed   <= false;
        reset_n <= '1';
        pix_wait(4);
        expect_idle <= true;
        ignore_vid  <= false;
        wait for 1 us;
        reset_window <= false;
        expect(16#0C#, x"00000000", "CTRL after block reset");
        expect(16#10#, x"00000000", "FB_BASE after block reset");
        expect(16#14#, x"00000000", "STATUS after block reset");
        expect(16#18#, x"00000000", "UNDERRUNS after block reset");
        expect(16#1C#, x"00000000", "FRAMES after block reset");
        pix_wait(4 * H_TOTAL);
        wr(16#10#, std_logic_vector(B1));
        exp_base_next <= B1;
        ar_allowed  <= true;
        expect_idle <= false;
        wr(16#0C#, x"00000001");          -- frame 16 must be exact
        -- release the held answers in the vertical blanking before frame 16: the rest of the
        -- interrupted burst and the other reads from before the reset come first (old ID) and
        -- must be dropped, then the answers for frame 16
        pix_wait(4 * H_TOTAL);
        r_hold <= false;
        wait until frames_done = 15;
        pix_wait(4 * H_TOTAL);
        expect(16#14#, x"00000001", "STATUS after frame 16 (RUNNING, no flush, no error)");
        expect(16#1C#, x"00000001", "FRAMES after frame 16");
        wr(16#0C#, x"00000000");
        wait until frames_done = 16;
        pix_wait(H_TOTAL - H_ACTIVE + 2);
        ar_allowed  <= false;
        expect_idle <= true;
        pix_wait(4 * H_TOTAL);
        expect(16#1C#, x"00000002", "FRAMES at end");

        done <= true;
        wait for 100 ns;
        report "TB: requests " & integer'image(ar_count) & ", frames " & integer'image(frames_done)
            & ", repeats " & integer'image(repeats_total) & ", errors csr/mem/vid "
            & integer'image(err_csr) & "/" & integer'image(err_mem) & "/" & integer'image(err_vid);
        if err_csr + err_mem + err_vid = 0 then
            report "RESULT: PASS";
        else
            report "RESULT: FAIL (" & integer'image(err_csr + err_mem + err_vid) & " errors)";
        end if;
        std.env.stop;
        wait;
    end process;
end architecture sim;
