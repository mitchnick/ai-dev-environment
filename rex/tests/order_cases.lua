-- Asymmetric layouts with literal expected pane slots, shared by
-- test_layout.lua (planning) and test_live.lua (a real Rex session). Ported
-- from herdr/lib/herdr-arrange/order_cases.py, plus a spanning-pane case.
--
-- A tree is a pane name or { direction, ratio, before, after }. Expected trees
-- are written out by hand, not computed: C must stay bottom-left even when D
-- starts higher.
--
-- Each case: { label, source, mode, expected, reflow, zoom }.

local H, V = "horizontal", "vertical"
local asymmetric = { H, 0.72, { V, 0.65, "A", "C" }, { V, 0.4, "B", "D" } }
local asymmetric_equal = { H, 0.5, { V, 0.65, "A", "C" }, { V, 0.4, "B", "D" } }
local partial = { H, 0.6, { V, 0.7, "A", "E" }, { H, 0.8, "B", { H, 0.3, "C", "D" } } }

return {
	{ "uneven columns: keep bottom slots", asymmetric, "laptop", asymmetric_equal, false, false },
	{ "uneven columns: wide reads A B C D", asymmetric, "wide",
		{ H, 0.5, { H, 0.5, "A", "B" }, { H, 0.5, "C", "D" } }, true, false },
	{ "nested thirds without pane moves", { H, 0.7, "A", { H, 0.3, "B", "C" } }, "wide",
		{ H, 1 / 3, "A", { H, 0.5, "B", "C" } }, false, false },
	{ "row heights remain 30/70", { V, 0.3, { H, 0.8, "A", "B" }, { H, 0.2, "C", "D" } }, "laptop",
		{ V, 0.3, { H, 0.5, "A", "B" }, { H, 0.5, "C", "D" } }, false, false },
	{ "partial columns keep spanning panes", partial, "wide",
		{ H, 0.25, { V, 0.7, "A", "E" }, { H, 1 / 3, "B", { H, 0.5, "C", "D" } } }, false, false },
	{ "partial grid reflows A B C D E", partial, "laptop",
		{ H, 0.5, { V, 1 / 3, "A", { V, 0.5, "C", "E" } }, { V, 0.5, "B", "D" } }, true, false },
	{ "spanning bottom pane reflows", { V, 0.6, { H, 0.5, "A", "B" }, "C" }, "laptop",
		{ H, 0.5, { V, 0.5, "A", "C" }, "B" }, true, false },
	{ "zoomed uneven grid keeps bottom slots", asymmetric, "laptop", asymmetric_equal, false, true },
	{ "zoomed grid reflows", asymmetric, "wide",
		{ H, 0.5, { H, 0.5, "A", "B" }, { H, 0.5, "C", "D" } }, true, true },
}
