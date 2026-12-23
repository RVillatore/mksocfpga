-- SPDX-License-Identifier: GPL-2.0-or-later
-- Stand-in for the Xilinx UNISIM library, compiled into library UNISIM
-- (hm2_mesa.qip: -library UNISIM).
--
-- Mesa's hostmot2.vhd, resolver.vhd and simpledsad.vhd contain
-- "library UNISIM; use UNISIM.VComponents.all;". Only simpledsad.vhd instantiates something
-- from it (IBUFDS, the differential comparator input of the DSAD module), so this package
-- declares that one component and nothing else. There is no IBUFDS entity: the declaration
-- lets Quartus analyse simpledsad.vhd unchanged, and a layout with DSAD modules would fail
-- at elaboration (none of our layouts has one). Plan: plan/g4b-plan.md 3.3 L1.
library UNISIM;
library IEEE;
use IEEE.std_logic_1164.all;

package VComponents is

	-- Xilinx IBUFDS (subset of generics used by Mesa's simpledsad.vhd).
	component IBUFDS
		generic (
			DIFF_TERM : boolean := FALSE;
			IBUF_LOW_PWR : boolean := TRUE;
			IOSTANDARD : string := "DEFAULT");
		port (
			O : out std_logic;
			I : in std_logic;
			IB : in std_logic);
	end component;

end package VComponents;
