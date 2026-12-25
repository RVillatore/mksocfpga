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
-- scanout_video: sync generator and pixel output of the scan-out block (pixel clock domain).
--
-- Timing (defaults: VESA DMT 1024x768 at 60 Hz, 65.000 MHz pixel clock, both syncs negative):
-- a line is H_ACTIVE pixels, H_FP front porch, H_SYNC sync, H_BP back porch; a frame is
-- V_ACTIVE lines, V_FP, V_SYNC, V_BP. Counters: h = 0 is the first active pixel of a line,
-- v = 0 the first active line. HS is active for h in [H_ACTIVE + H_FP, H_ACTIVE + H_FP + H_SYNC).
-- VS changes together with the leading edge of HS: it becomes active at the HS leading edge
-- after V_FP lines of blanking (the HS leading edges of lines V_ACTIVE - 1 .. V_ACTIVE + V_FP - 2
-- are the V_FP front porch edges) and stays active for V_SYNC lines.
-- Outputs (de, hs, vs, r, g, b) are registered, all with the same latency of one clock after
-- the counters; r, g, b are 0 outside de.
--
-- Start and stop: with enable = 0 after reset the generator is stopped: de = 0, hs and vs
-- inactive, r = g = b = 0. enable = 1 starts it at the first line of vertical blanking
-- (v = V_ACTIVE, h = 0), which is a frame start. At every frame start the frame id (two-bit
-- Gray count, for the reader) advances and a new frame is fetched during blanking. When enable
-- is 0 at the end of the last active line of a frame, the generator stops there instead (the
-- frame in progress is completed; no blanking or sync follows).
--
-- Pixel data comes from the FIFO head (show-ahead), PPW = 128 / BPP pixels per word, pixel 0 in
-- bits BPP-1..0 (little endian, as in memory). BPP 32: XRGB8888 (R bits 23..16, G 15..8, B 7..0,
-- bits 31..24 unused). BPP 16: RGB565 (R 15..11, G 10..5, B 4..0), widened to 8 bits by repeating
-- the top bits.
-- FIFO word: bits 130..129 frame id, 128 start of frame, 127..0 data.
--   active pixel: head valid and of the current frame -> show the next pixel of it, remove the
--                 word after its last pixel; head of an older frame -> remove it; no head of the
--                 current frame -> underrun: show the last pixel again and count it
--   blanking:     remove words of older frames; during vertical blanking (and while stopped)
--                 also remove words of the current frame up to its start-of-frame word
-- An underrun therefore delays the rest of that frame by the missing pixels; the next frame
-- starts aligned again (its start-of-frame word).
-- Status: frame_count counts completed frames (active area finished), underruns counts underrun
-- pixels; both wrap at 2**32.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.scanout_pkg.all;

entity scanout_video is
    generic (
        BPP      : positive := 32;    -- 32 (XRGB8888) or 16 (RGB565)
        H_ACTIVE : positive := 1024;
        H_FP     : positive := 24;
        H_SYNC   : positive := 136;
        H_BP     : positive := 160;
        V_ACTIVE : positive := 768;
        V_FP     : positive := 3;
        V_SYNC   : positive := 6;
        V_BP     : positive := 29;
        HS_POL   : std_logic := '0';  -- active level of HS
        VS_POL   : std_logic := '0'   -- active level of VS
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        enable      : in  std_logic;                     -- synchronised

        fifo_rdata  : in  std_logic_vector(130 downto 0);
        fifo_rvalid : in  std_logic;
        fifo_re     : out std_logic;

        frame_id    : out std_logic_vector(1 downto 0);  -- Gray
        running     : out std_logic;

        r           : out std_logic_vector(7 downto 0);
        g           : out std_logic_vector(7 downto 0);
        b           : out std_logic_vector(7 downto 0);
        de          : out std_logic;
        hs          : out std_logic;
        vs          : out std_logic;

        frame_count : out unsigned(31 downto 0);
        underruns   : out unsigned(31 downto 0)
    );
end entity scanout_video;

architecture rtl of scanout_video is
    constant H_TOTAL  : positive := H_ACTIVE + H_FP + H_SYNC + H_BP;
    constant V_TOTAL  : positive := V_ACTIVE + V_FP + V_SYNC + V_BP;
    constant HS_START : natural  := H_ACTIVE + H_FP;
    constant HS_END   : natural  := H_ACTIVE + H_FP + H_SYNC;
    constant VS_START : natural  := V_ACTIVE + V_FP;
    constant VS_END   : natural  := V_ACTIVE + V_FP + V_SYNC;
    constant PPW      : positive := 128 / BPP;

    signal h        : natural range 0 to H_TOTAL - 1 := 0;
    signal v        : natural range 0 to V_TOTAL - 1 := V_ACTIVE;
    signal run_i    : std_logic := '0';
    signal id_bin   : unsigned(1 downto 0) := "00";
    signal id_gray  : unsigned(1 downto 0) := "00";  -- registered: it crosses to the reader
    signal sub      : natural range 0 to PPW - 1 := 0;
    signal last_pix : std_logic_vector(23 downto 0) := (others => '0');
    signal frames   : unsigned(31 downto 0) := (others => '0');
    signal unders   : unsigned(31 downto 0) := (others => '0');

    signal active   : std_logic;
    signal head_cur : std_logic;      -- head valid and of the current frame
    signal head_old : std_logic;      -- head valid and of an older frame
    signal head_sof : std_logic;
    signal pix      : std_logic_vector(23 downto 0);
    signal pop      : std_logic;
    signal hs_now   : std_logic;
    signal vs_now   : std_logic;
    signal v_hs     : natural range 0 to V_TOTAL - 1;  -- line number counted from HS leading edges

    function to_rgb(word : std_logic_vector(127 downto 0); idx : natural) return std_logic_vector is
        variable p   : std_logic_vector(31 downto 0) := (others => '0');
        variable res : std_logic_vector(23 downto 0);
    begin
        -- pixel idx of the word, selected with constant slices (synthesis does not take a slice
        -- whose position depends on a signal)
        for i in 0 to PPW - 1 loop
            if i = idx then
                p(BPP - 1 downto 0) := word(i * BPP + BPP - 1 downto i * BPP);
            end if;
        end loop;
        if BPP = 32 then
            res := p(23 downto 0);
        else
            res := p(15 downto 11) & p(15 downto 13)          -- R
                 & p(10 downto 5) & p(10 downto 9)            -- G
                 & p(4 downto 0) & p(4 downto 2);             -- B
        end if;
        return res;
    end function;
begin
    assert BPP = 32 or BPP = 16 report "scanout_video: BPP must be 32 or 16" severity failure;
    assert (H_ACTIVE * BPP) mod 128 = 0
        report "scanout_video: a line must be a whole number of 128-bit words" severity failure;

    active   <= '1' when run_i = '1' and h < H_ACTIVE and v < V_ACTIVE else '0';
    head_cur <= '1' when fifo_rvalid = '1'
                         and unsigned(fifo_rdata(130 downto 129)) = id_gray else '0';
    head_old <= fifo_rvalid and not head_cur;
    head_sof <= fifo_rdata(128);
    pix      <= to_rgb(fifo_rdata(127 downto 0), sub);

    pop <= '1' when (active = '1' and head_cur = '1' and sub = PPW - 1)
                 or head_old = '1'
                 or (active = '0' and head_cur = '1' and head_sof = '0'
                     and (run_i = '0' or v >= V_ACTIVE))
           else '0';
    fifo_re <= pop;

    -- HS: by pixel position; VS: by line, where a line starts at the HS leading edge
    hs_now <= '1' when run_i = '1' and h >= HS_START and h < HS_END else '0';
    v_hs   <= v when h < HS_START else (v + 1) mod V_TOTAL;
    vs_now <= '1' when run_i = '1' and v_hs >= VS_START and v_hs < VS_END else '0';

    frame_id    <= std_logic_vector(id_gray);
    running     <= run_i;
    frame_count <= frames;
    underruns   <= unders;

    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                h        <= 0;
                v        <= V_ACTIVE;
                run_i    <= '0';
                id_bin   <= "00";
                id_gray  <= "00";
                sub      <= 0;
                last_pix <= (others => '0');
                frames   <= (others => '0');
                unders   <= (others => '0');
                de       <= '0';
                hs       <= not HS_POL;
                vs       <= not VS_POL;
                r        <= (others => '0');
                g        <= (others => '0');
                b        <= (others => '0');
            else
                -- counters, start and stop
                if run_i = '0' then
                    h <= 0;
                    v <= V_ACTIVE;
                    if enable = '1' then
                        run_i   <= '1';
                        id_bin  <= id_bin + 1;
                        id_gray <= bin2gray(id_bin + 1);
                    end if;
                elsif h = H_TOTAL - 1 then
                    h <= 0;
                    if v = V_TOTAL - 1 then
                        v <= 0;
                    else
                        v <= v + 1;
                    end if;
                    if v = V_ACTIVE - 1 then
                        -- end of the active area: frame done, next frame starts (or stop)
                        frames <= frames + 1;
                        if enable = '1' then
                            id_bin  <= id_bin + 1;
                            id_gray <= bin2gray(id_bin + 1);
                        else
                            run_i <= '0';
                        end if;
                    end if;
                else
                    h <= h + 1;
                end if;

                -- pixel
                if active = '1' then
                    if head_cur = '1' then
                        last_pix <= pix;
                        if sub = PPW - 1 then
                            sub <= 0;
                        else
                            sub <= sub + 1;
                        end if;
                    else
                        unders <= unders + 1;
                    end if;
                elsif v >= V_ACTIVE or run_i = '0' then
                    sub      <= 0;
                    last_pix <= (others => '0');
                end if;

                -- outputs
                de <= active;
                if active = '1' then
                    if head_cur = '1' then
                        r <= pix(23 downto 16);
                        g <= pix(15 downto 8);
                        b <= pix(7 downto 0);
                    else
                        r <= last_pix(23 downto 16);
                        g <= last_pix(15 downto 8);
                        b <= last_pix(7 downto 0);
                    end if;
                else
                    r <= (others => '0');
                    g <= (others => '0');
                    b <= (others => '0');
                end if;
                if hs_now = '1' then hs <= HS_POL; else hs <= not HS_POL; end if;
                if vs_now = '1' then vs <= VS_POL; else vs <= not VS_POL; end if;
            end if;
        end if;
    end process;
end architecture rtl;
