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
-- soc_adc_ltc2308: the onboard LTC2308 ADC of the DE10-Nano as a two-register block on the
-- hm2reg bus (the register contract of the LinuxCNC hm2_soc_ol driver, adc=1).
--
-- Written for this repository from the LTC2308 serial interface (CONVST, SCK, SDI, SDO; 6-bit
-- input word S/D O/S S1 S0 UNI SLP; 12-bit result MSB first) and from the LinuxCNC driver
-- hm2_soc_ol_adc.c/.h, which defines the registers.
--
-- Registers (32 bit, word address addr; the block answers in the page addr(13 downto 6) = PAGE,
-- addr(0) selects the register, addr(5 downto 1) are not decoded):
--
--   addr(0) = 0  control / status
--     write: bit 0 start (a 0 -> 1 edge against the last written value starts a run),
--            bits 6:4 channel (used when auto = 0), bit 8 auto (channels 0, 1, .., 7, 0, ..)
--     read:  bit 0 done, bits 6:4 channel as written, bits 27:16 num as written, others 0
--   addr(0) = 1  num / data
--     write: bits 11:0 num, samples per run
--     read:  bits 30:28 channel tag, bits 11:0 code, others 0. Each read returns the oldest
--            sample not yet read and then moves on; when all samples are read, a read returns the
--            last sample again. Show-ahead: the first read of a run is already its first sample.
--
-- A run: the start edge clears the sample buffer (not the last-word register), drops done and
-- converts num samples; done rises when the last one is stored. A start edge during a run
-- abandons it and begins a complete new run. Writing start = 0 does not abort a run (a run is
-- finite and then the converter idles). num = 0: done at once, no samples. The buffer holds 8
-- samples: while 8 unread samples are in it, further samples are converted and dropped. Reading
-- during a run makes room again, so the samples can then have a gap; the channel tags stay correct.
-- After reset: done = 1, num = 0, empty buffer, last word 0.
--
-- LTC2308 frame (one per sample, clk = 50 MHz, default generics):
--   CONVST high CONVST_HIGH clocks (40 ns), then low; the rising edge starts the conversion.
--   Datasheet: CONVST high >= 20 ns (tWHCONV), and for best performance CONVST returns low
--   within 40 ns after the conversion starts; with CONVST low at the end of the conversion the
--   part stays powered up (no nap) and puts the MSB on SDO.
--   CONV_WAIT clocks (1.8 us) after the rising edge, the 12 SCK periods begin (SCK idles low,
--   2 * SCK_HALF clocks per period, 12.5 MHz). SDI changes with SCK falling and is latched by the
--   ADC on SCK rising; it carries the input word for the NEXT conversion in the first 6 periods,
--   then 0. SDO bit b(11-j) is sampled (through a two-stage synchroniser) at the last clock of
--   period j, one clock before the next SCK falling edge.
--   ACQ_WAIT + 1 clocks (340 ns) after the 12th SCK falling edge the next CONVST rises
--   (tHCONVST >= 20 ns; tACQ, 7th SCK rising to CONVST rising, = 780 ns >= 240 ns).
--   Because the input word applies to the next conversion, a run of num samples takes num + 1
--   frames; the first result of a run is not used. Frame = 155 clocks = 3.1 us; a run of 8
--   samples takes about 28 us.
--
-- Bus timing (hm2reg_io): rd is high for the 3 clocks of one read and the address is valid
-- before it; wr is one clock wide with din and addr valid in that clock. dout and sel are
-- registered. A data read takes its word and the decision to advance in its first rd clock,
-- holds dout for the rest of the read, and advances when rd falls: one advance per read.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity soc_adc_ltc2308 is
    generic (
        PAGE        : std_logic_vector(7 downto 0) := x"03";  -- addr(13 downto 6) of the block
        CLK_HZ      : positive := 50_000_000;  -- frequency of clk; only for the timing asserts
        SCK_HALF    : positive := 2;     -- clocks per SCK half period, >= 2 (2: 12.5 MHz)
        CONVST_HIGH : positive := 2;     -- clocks CONVST is high (2: 40 ns, see above)
        CONV_WAIT   : positive := 90;    -- clocks from CONVST rising to the first SCK period
        ACQ_WAIT    : positive := 16     -- clocks after the 12th SCK falling edge, then 1 idle
    );
    port (
        clk        : in  std_logic;                      -- FPGA_CLK1_50, the hm2reg bus clock
        reset_n    : in  std_logic;                      -- low = reset (see reset_sync)
        -- hm2reg bus
        addr       : in  std_logic_vector(13 downto 0);  -- word address
        rd         : in  std_logic;
        wr         : in  std_logic;
        din        : in  std_logic_vector(31 downto 0);
        dout       : out std_logic_vector(31 downto 0);  -- 0 when the page is not addressed
        sel        : out std_logic;                      -- 1 when the page is addressed (mux select)
        -- LTC2308
        adc_convst : out std_logic;
        adc_sck    : out std_logic;
        adc_sdi    : out std_logic;
        adc_sdo    : in  std_logic
    );
end entity soc_adc_ltc2308;

architecture rtl of soc_adc_ltc2308 is

    constant DEPTH : natural := 8;
    constant CLK_PS : positive := 1_000_000_000 / (CLK_HZ / 1000);   -- clock period, ps
    -- clocks per frame: 1 idle + CONV_WAIT + 12 SCK periods + ACQ_WAIT
    constant FRAME_CLKS : positive := 1 + CONV_WAIT + 24 * SCK_HALF + ACQ_WAIT;

    type word_array is array (0 to DEPTH - 1) of std_logic_vector(14 downto 0);  -- tag & code
    type engine_t is (E_IDLE, E_CNV, E_XFER, E_ACQ);

    -- LTC2308 input word for a single-ended, unipolar conversion of channel ch, awake:
    -- S/D = 1, O/S = ch(0), S1 = ch(2), S0 = ch(1), UNI = 1, SLP = 0
    function input_word(ch : unsigned(2 downto 0)) return std_logic_vector is
        variable w : std_logic_vector(5 downto 0);
    begin
        w := '1' & ch(0) & ch(2) & ch(1) & '1' & '0';
        return w;
    end function;

    function data_word(w : std_logic_vector(14 downto 0)) return std_logic_vector is
        variable r : std_logic_vector(31 downto 0) := (others => '0');
    begin
        r(30 downto 28) := w(14 downto 12);
        r(11 downto 0)  := w(11 downto 0);
        return r;
    end function;

    -- reset synchroniser
    signal rst_sync   : std_logic_vector(1 downto 0) := "00";
    signal rst        : std_logic;

    -- SDO synchroniser
    signal sdo_meta   : std_logic := '0';
    signal sdo_sync   : std_logic := '0';

    -- registers as written
    signal ctrl_start : std_logic := '0';
    signal ctrl_chan  : unsigned(2 downto 0) := (others => '0');
    signal num        : unsigned(11 downto 0) := (others => '0');

    -- run state
    signal done       : std_logic := '1';
    signal running    : std_logic := '0';
    signal run_auto   : std_logic := '0';
    signal to_send    : unsigned(11 downto 0) := (others => '0');  -- input words still to send
    signal remaining  : unsigned(11 downto 0) := (others => '0');  -- samples still to convert
    signal next_ch    : unsigned(2 downto 0) := (others => '0');
    signal cur_ok     : std_logic := '0';  -- the input word of the frame in progress is of this run
    signal cur_ch     : unsigned(2 downto 0) := (others => '0');
    signal prev_ok    : std_logic := '0';  -- the frame in progress converts a sample of this run
    signal prev_ch    : unsigned(2 downto 0) := (others => '0');

    -- sample buffer and last word
    signal buf        : word_array := (others => (others => '0'));
    -- 8 x 15 bits: keep it in registers (no MLAB inference with a power-up value)
    attribute ramstyle : string;
    attribute ramstyle of buf : signal is "logic";
    signal wr_ptr     : unsigned(2 downto 0) := (others => '0');
    signal rd_ptr     : unsigned(2 downto 0) := (others => '0');
    signal count      : unsigned(3 downto 0) := (others => '0');
    signal last_word  : std_logic_vector(14 downto 0) := (others => '0');

    -- bus side
    signal rd_pend    : std_logic := '0';
    signal pop_ok     : std_logic := '0';
    signal dout_r     : std_logic_vector(31 downto 0) := (others => '0');
    signal sel_r      : std_logic := '0';

    -- SPI engine
    signal engine     : engine_t := E_IDLE;
    signal tick       : natural range 0 to CONV_WAIT + ACQ_WAIT := 0;
    signal ph         : natural range 0 to 2 * SCK_HALF - 1 := 0;
    signal bitn       : natural range 0 to 11 := 0;
    signal cfg        : std_logic_vector(5 downto 0) := (others => '0');
    signal sh         : std_logic_vector(11 downto 0) := (others => '0');
    signal samp       : std_logic := '0';
    signal convst_r   : std_logic := '0';
    signal sck_r      : std_logic := '0';
    signal sdi_r      : std_logic := '0';

begin

    assert SCK_HALF >= 2
        report "soc_adc_ltc2308: SCK_HALF must be >= 2 (SDO goes through a 2-stage synchroniser)"
        severity failure;
    assert CONVST_HIGH < CONV_WAIT
        report "soc_adc_ltc2308: CONVST must fall before the transfer" severity failure;
    assert ACQ_WAIT >= 4
        report "soc_adc_ltc2308: ACQ_WAIT must be >= 4" severity failure;

    -- clock counts against the LTC2308 datasheet (rev C, Timing Characteristics), in ps
    assert CONVST_HIGH * CLK_PS >= 20_000
        report "soc_adc_ltc2308: CONVST high < tWHCONV 20 ns" severity failure;
    assert CONVST_HIGH * CLK_PS <= 40_000
        report "soc_adc_ltc2308: CONVST high > 40 ns (datasheet: back low within 40 ns for best performance)"
        severity warning;
    assert CONV_WAIT * CLK_PS >= 1_600_000
        report "soc_adc_ltc2308: CONV_WAIT < tCONV max 1.6 us" severity failure;
    assert (11 * SCK_HALF + ACQ_WAIT + 1) * CLK_PS >= 240_000
        report "soc_adc_ltc2308: tACQ (7th SCK rising to CONVST rising) < 240 ns" severity failure;
    assert (ACQ_WAIT + 1) * CLK_PS >= 20_000
        report "soc_adc_ltc2308: tHCONVST < 20 ns" severity failure;
    assert 2 * SCK_HALF * CLK_PS >= 25_000 and SCK_HALF * CLK_PS >= 10_000
        report "soc_adc_ltc2308: SCK > 40 MHz or SCK high/low < 10 ns" severity failure;
    assert (2 * SCK_HALF - 1) * CLK_PS >= 32_500
        report "soc_adc_ltc2308: SDO sample point < tdDO 12.5 ns + 20 ns I/O allowance after SCK falling"
        severity failure;
    assert FRAME_CLKS * CLK_PS >= 2_000_000
        report "soc_adc_ltc2308: frame < tCYC 2 us" severity failure;
    assert (FRAME_CLKS - CONVST_HIGH) * CLK_PS >= 410_000
        report "soc_adc_ltc2308: CONVST low < tWLCONVST 410 ns" severity failure;

    dout       <= dout_r;
    sel        <= sel_r;
    adc_convst <= convst_r;
    adc_sck    <= sck_r;
    adc_sdi    <= sdi_r;

    -- reset_n low clears the synchroniser at once (asynchronous); the rest of the block, and so
    -- the ADC pins, take their reset values (all low) at the next clock edge, <= 1 clock later.
    -- Release is synchronous (2 clocks).
    reset_sync : process (clk, reset_n)
    begin
        if reset_n = '0' then
            rst_sync <= "00";
        elsif rising_edge(clk) then
            rst_sync <= rst_sync(0) & '1';
        end if;
    end process;
    rst <= not rst_sync(1);

    sdo_in : process (clk)
    begin
        if rising_edge(clk) then
            sdo_meta <= adc_sdo;
            sdo_sync <= sdo_meta;
        end if;
    end process;

    main : process (clk)
        variable hit     : boolean;
        variable v_push  : boolean;
        variable v_pop   : boolean;
        variable v_count : unsigned(3 downto 0);
        variable v_head  : std_logic_vector(14 downto 0);
        variable v_stat  : std_logic_vector(31 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                ctrl_start <= '0';
                ctrl_chan  <= (others => '0');
                num        <= (others => '0');
                done       <= '1';
                running    <= '0';
                run_auto   <= '0';
                to_send    <= (others => '0');
                remaining  <= (others => '0');
                next_ch    <= (others => '0');
                cur_ok     <= '0';
                cur_ch     <= (others => '0');
                prev_ok    <= '0';
                prev_ch    <= (others => '0');
                wr_ptr     <= (others => '0');
                rd_ptr     <= (others => '0');
                count      <= (others => '0');
                last_word  <= (others => '0');
                rd_pend    <= '0';
                pop_ok     <= '0';
                dout_r     <= (others => '0');
                sel_r      <= '0';
                engine     <= E_IDLE;
                tick       <= 0;
                ph         <= 0;
                bitn       <= 0;
                cfg        <= (others => '0');
                sh         <= (others => '0');
                samp       <= '0';
                convst_r   <= '0';
                sck_r      <= '0';
                sdi_r      <= '0';
            else
                v_push := false;
                v_pop  := false;

                ---------------------------------------------------------------- SPI engine
                samp <= '0';
                if samp = '1' then
                    sh <= sh(10 downto 0) & sdo_sync;
                end if;

                case engine is
                    when E_IDLE =>
                        convst_r <= '0';
                        sck_r    <= '0';
                        sdi_r    <= '0';
                        if running = '1' and (to_send /= 0 or remaining /= 0) then
                            -- start a frame: CONVST rises, choose the input word it sends
                            convst_r <= '1';
                            tick     <= 0;
                            cfg      <= input_word(next_ch);
                            cur_ch   <= next_ch;
                            if to_send /= 0 then
                                cur_ok  <= '1';
                                to_send <= to_send - 1;
                                if run_auto = '1' then
                                    next_ch <= next_ch + 1;
                                end if;
                            else
                                cur_ok <= '0';
                            end if;
                            engine <= E_CNV;
                        end if;

                    when E_CNV =>
                        if tick = CONVST_HIGH - 1 then
                            convst_r <= '0';
                        end if;
                        if tick = CONV_WAIT - 1 then
                            engine <= E_XFER;
                            bitn   <= 0;
                            ph     <= 0;
                            sck_r  <= '0';
                            sdi_r  <= cfg(5);
                            cfg    <= cfg(4 downto 0) & '0';
                        else
                            tick <= tick + 1;
                        end if;

                    when E_XFER =>
                        if ph = SCK_HALF - 1 then
                            sck_r <= '1';
                        end if;
                        if ph = 2 * SCK_HALF - 1 then
                            -- the pin was sampled into sdo_meta at the start of this clock
                            samp  <= '1';
                            sck_r <= '0';
                            ph    <= 0;
                            if bitn = 11 then
                                engine <= E_ACQ;
                                tick   <= 0;
                                sdi_r  <= '0';
                            else
                                -- next input word bit; 0 after the sixth
                                bitn  <= bitn + 1;
                                sdi_r <= cfg(5);
                                cfg   <= cfg(4 downto 0) & '0';
                            end if;
                        else
                            ph <= ph + 1;
                        end if;

                    when E_ACQ =>
                        if tick = ACQ_WAIT - 1 then
                            -- sh holds the result (last bit shifted in at the end of tick 0)
                            if prev_ok = '1' and running = '1' then
                                if count /= DEPTH then
                                    v_push := true;
                                end if;
                                remaining <= remaining - 1;
                                if remaining = 1 then
                                    running <= '0';
                                    done    <= '1';
                                end if;
                            end if;
                            prev_ok <= cur_ok;
                            prev_ch <= cur_ch;
                            engine  <= E_IDLE;
                        else
                            tick <= tick + 1;
                        end if;
                end case;

                ---------------------------------------------------------------- bus read side
                hit := addr(13 downto 6) = PAGE;
                sel_r <= '0';
                if hit then
                    sel_r <= '1';
                end if;

                if count /= 0 then
                    v_head := buf(to_integer(rd_ptr));
                else
                    v_head := last_word;
                end if;
                v_stat := (others => '0');
                v_stat(0)            := done;
                v_stat(6 downto 4)   := std_logic_vector(ctrl_chan);
                v_stat(27 downto 16) := std_logic_vector(num);

                if rd = '1' then
                    if rd_pend = '0' and hit and addr(0) = '1' then
                        -- first clock of a data read: take the word and the advance decision
                        rd_pend <= '1';
                        if count /= 0 then
                            pop_ok <= '1';
                        else
                            pop_ok <= '0';
                        end if;
                        dout_r <= data_word(v_head);
                    elsif rd_pend = '1' then
                        null;  -- hold dout for the rest of the read
                    elsif hit then
                        dout_r <= v_stat;
                    else
                        dout_r <= (others => '0');
                    end if;
                else
                    if rd_pend = '1' then
                        -- end of a data read: advance once
                        rd_pend <= '0';
                        if pop_ok = '1' and count /= 0 then
                            v_pop := true;
                        end if;
                    end if;
                    if hit and addr(0) = '1' then
                        dout_r <= data_word(v_head);
                    elsif hit then
                        dout_r <= v_stat;
                    else
                        dout_r <= (others => '0');
                    end if;
                end if;

                ---------------------------------------------------------------- buffer
                v_count := count;
                if v_push then
                    buf(to_integer(wr_ptr)) <= std_logic_vector(prev_ch) & sh;
                    wr_ptr  <= wr_ptr + 1;
                    v_count := v_count + 1;
                end if;
                if v_pop then
                    last_word <= buf(to_integer(rd_ptr));
                    rd_ptr    <= rd_ptr + 1;
                    v_count   := v_count - 1;
                end if;
                count <= v_count;

                ---------------------------------------------------------------- bus write side
                -- last in the process: a start overrides what the engine did in this clock
                if wr = '1' and hit then
                    if addr(0) = '1' then
                        num <= unsigned(din(11 downto 0));
                    else
                        ctrl_chan  <= unsigned(din(6 downto 4));
                        ctrl_start <= din(0);
                        if din(0) = '1' and ctrl_start = '0' then
                            count     <= (others => '0');
                            wr_ptr    <= (others => '0');
                            rd_ptr    <= (others => '0');
                            remaining <= num;
                            to_send   <= num;
                            run_auto  <= din(8);
                            if din(8) = '1' then
                                next_ch <= (others => '0');
                            else
                                next_ch <= unsigned(din(6 downto 4));
                            end if;
                            prev_ok <= '0';
                            cur_ok  <= '0';
                            if num = 0 then
                                running <= '0';
                                done    <= '1';
                            else
                                running <= '1';
                                done    <= '0';
                            end if;
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
