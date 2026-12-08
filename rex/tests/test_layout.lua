-- Unit tests for modules/layout.lua's arrange planning. Pure: no session is
-- read or changed. Ported from herdr/lib/herdr-arrange/test_arrange.py and
-- order_cases.py.
--
--   rex do ~/Projects/ai-dev-environment/rex/tests/test_layout.lua
--
-- REX_LAYOUT_MODULE picks the module file; the default is
-- ~/.config/rex/modules/layout.lua.

local path = os.getenv("REX_LAYOUT_MODULE") or ((os.getenv("HOME") or "") .. "/.config/rex/modules/layout.lua")
local L = assert(loadfile(path))("test")
local leaf, split = L.leaf, L.split
local H, V = "horizontal", "vertical"

-- Counts live in a table: Rex's Lua loses writes to an enclosing local made
-- after pcall has caught an error.
local count = { passed = 0, failed = 0 }

local function test(label, fn)
	local ok, err = pcall(fn)
	if ok then
		count.passed = count.passed + 1
	else
		count.failed = count.failed + 1
		print("FAIL " .. label .. ": " .. tostring(err))
	end
end

local function show(value)
	if type(value) ~= "table" then
		return tostring(value)
	end
	local text = rex.json.encode(value)
	return text or "<table>"
end

local function eq(a, b, what)
	if show(a) ~= show(b) then
		error((what or "values differ") .. ": got " .. show(a) .. ", want " .. show(b), 2)
	end
end

local function near(a, b, what)
	if math.abs(a - b) > 1e-9 then
		error((what or "numbers differ") .. ": got " .. a .. ", want " .. b, 2)
	end
end

local function truthy(value, what)
	if not value then
		error(what or "expected true", 2)
	end
end

-- Builds a tree from { dir, ratio, before, after } or a leaf name.
local function spec(s)
	if type(s) == "string" then
		return leaf(s)
	end
	return split(s[1], s[2], spec(s[3]), spec(s[4]))
end

local function rectangles(tree, x, y, w, h, out)
	x, y, w, h, out = x or 0, y or 0, w or 1, h or 1, out or {}
	if tree.block ~= nil then
		out[tree.block] = { x = x, y = y, w = w, h = h }
		return out
	end
	local r = tree.ratio
	if tree.dir == H then
		rectangles(tree.before, x, y, w * r, h, out)
		rectangles(tree.after, x + w * r, y, w * (1 - r), h, out)
	else
		rectangles(tree.before, x, y, w, h * r, out)
		rectangles(tree.after, x, y + h * r, w, h * (1 - r), out)
	end
	return out
end

local function names(count)
	local ids = {}
	for i = 1, count do
		ids[i] = "p" .. i
	end
	return ids
end

-- ---- a model of the server's move_block and resize_pane -------------------

local function copy(tree)
	if tree.block ~= nil then
		return leaf(tree.block)
	end
	return split(tree.dir, tree.ratio, copy(tree.before), copy(tree.after))
end

local function contains(tree, id)
	if tree.block ~= nil then
		return tree.block == id
	end
	return contains(tree.before, id) or contains(tree.after, id)
end

-- Take a leaf out; its parent split goes and the sibling takes its place.
local function remove(tree, id)
	if tree.block ~= nil then
		return nil
	end
	if tree.before.block == id then
		return tree.after
	end
	if tree.after.block == id then
		return tree.before
	end
	if contains(tree.before, id) then
		tree.before = remove(tree.before, id)
	else
		tree.after = remove(tree.after, id)
	end
	return tree
end

local function insert(tree, anchor, id, dir, ratio)
	if tree.block ~= nil then
		if tree.block == anchor then
			return split(dir, ratio, leaf(anchor), leaf(id))
		end
		return tree
	end
	tree.before = insert(tree.before, anchor, id, dir, ratio)
	tree.after = insert(tree.after, anchor, id, dir, ratio)
	return tree
end

local function move_block(tree, step)
	assert(step.block_id ~= step.anchor_block_id, "move beside itself")
	tree = remove(tree, step.block_id)
	assert(contains(tree, step.anchor_block_id), "anchor missing")
	return insert(tree, step.anchor_block_id, step.block_id, step.direction, step.ratio)
end

-- The innermost split in the direction with one block on each side.
local function resize_pane(tree, update)
	local function visit(node)
		if node.block ~= nil then
			return false
		end
		if visit(node.before) or visit(node.after) then
			return true
		end
		if node.dir == update.direction and contains(node.before, update.before_block_id)
			and contains(node.after, update.after_block_id) then
			node.ratio = update.ratio
			return true
		end
		return false
	end
	assert(visit(tree), "no split matches the resize")
	return tree
end

-- Apply a plan the way arrange() does, against the model.
local function apply(root, mode)
	local tree, reflow = L.desired(root, mode)
	local result = copy(root)
	if reflow then
		for _, step in ipairs(L.replay(tree)) do
			result = move_block(result, step)
		end
	else
		for _, update in ipairs(L.ratio_updates(root, tree)) do
			result = resize_pane(result, update)
		end
	end
	return result, tree, reflow
end

-- Deterministic random trees.
local rng = { seed = 12345 }
local function random(n)
	rng.seed = (rng.seed * 16807) % 2147483647
	return rng.seed % n + 1
end

local function random_tree(ids, first, last)
	if first == last then
		return leaf(ids[first])
	end
	local cut = first + random(last - first) - 1
	local dir = random(2) == 1 and H or V
	return split(dir, (random(9)) / 10, random_tree(ids, first, cut), random_tree(ids, cut + 1, last))
end

-- ---- grid ------------------------------------------------------------------

test("grid counts, geometry and order", function()
	for _, columns in ipairs({ 2, 4 }) do
		for count = 1, 40 do
			local label = columns .. " columns, " .. count .. " panes"
			local ids = names(count)
			local tree = L.grid(ids, columns)
			local leaves = L.leaves(tree)
			table.sort(leaves)
			local sorted = names(count)
			table.sort(sorted)
			eq(leaves, sorted, label .. " leaves")
			eq(L.reading_order(tree), ids, label .. " order")
			truthy(L.single_column(tree), label .. " single column")
			local used = math.min(columns, count)
			local placed = rectangles(tree)
			for i, id in ipairs(ids) do
				local row, col = math.floor((i - 1) / used), (i - 1) % used
				-- Every pane is one column wide; extra rows fill the left columns.
				local column_count = 0
				for j = col + 1, count, used do
					column_count = column_count + 1
				end
				local r = placed[id]
				near(r.x, col / used, label .. " x of " .. id)
				near(r.w, 1 / used, label .. " width of " .. id)
				near(r.y, row / column_count, label .. " y of " .. id)
				near(r.h, 1 / column_count, label .. " height of " .. id)
			end
		end
	end
end)

test("invalid grid", function()
	for _, case in ipairs({ { {}, 4 }, { { "a", "a" }, 4 }, { { "a" }, 0 } }) do
		truthy(not pcall(L.grid, case[1], case[2]), "grid accepted " .. show(case))
	end
end)

test("replay splits parents before children", function()
	local steps = L.replay(L.grid({ "a", "b", "c", "d", "e" }, 4))
	local got = {}
	for i, s in ipairs(steps) do
		got[i] = { s.block_id, s.anchor_block_id, s.direction, s.ratio }
	end
	eq(got, {
		{ "c", "a", H, 0.5 }, { "b", "a", H, 0.5 },
		{ "e", "a", V, 0.5 }, { "d", "c", H, 0.5 },
	})
end)

test("comparison ignores float noise", function()
	local a = L.grid({ "a", "b" }, 2)
	local b = copy(a)
	b.ratio = b.ratio + 1e-8
	truthy(L.same_tree(a, b), "noise counted")
	b.ratio = 0.4
	truthy(not L.same_tree(a, b), "ratio change missed")
end)

test("from_view reads session.view layouts", function()
	local node = {
		rect = { 0, 0, 1, 1 },
		split = {
			split_id = "split:1", direction = H, ratio = 0.3,
			before = { rect = { 0, 0, 0.3, 1 }, block_id = "A" },
			after = { rect = { 0.3, 0, 0.7, 1 }, split = {
				split_id = "split:2", direction = V, ratio = 0.5,
				before = { block_id = "B" }, after = { block_id = "C" },
			} },
		},
	}
	truthy(L.same_tree(L.from_view(node), spec({ H, 0.3, "A", { V, 0.5, "B", "C" } })), "tree differs")
	eq(L.from_view(nil), nil)
end)

-- ---- order and slots (test_arrange.py) -------------------------------------

local function asymmetric(left, right)
	return spec({ H, 0.72, { V, left or 0.65, "A", "C" }, { V, right or 0.4, "B", "D" } })
end

test("uneven dividers don't swap bottom slots", function()
	for _, heights in ipairs({ { 0.65, 0.4 }, { 0.2, 0.8 }, { 0.9, 0.1 } }) do
		local tree = asymmetric(heights[1], heights[2])
		eq(L.reading_order(tree), { "A", "B", "C", "D" })
		eq({ L.dimensions(tree) }, { 2, 2 })
		local wide, reflow = L.desired(tree, "wide")
		truthy(reflow, "wide should reflow")
		eq(L.reading_order(wide), { "A", "B", "C", "D" })
	end
end)

test("compatible grid changes only widths in place", function()
	local tree = asymmetric()
	local result, _, reflow = apply(tree, "laptop")
	truthy(not reflow, "reflowed")
	near(result.ratio, 0.5, "root ratio")
	truthy(L.same_tree(result.before, tree.before), "left column changed")
	truthy(L.same_tree(result.after, tree.after), "right column changed")
	eq(L.ratio_updates(tree, (L.desired(tree, "laptop"))),
		{ { direction = H, before_block_id = "A", after_block_id = "B", ratio = 0.5 } })
	truthy(L.same_tree((L.desired(result, "laptop")), result), "second press changes something")
end)

test("three nested columns become thirds without moving", function()
	local tree = spec({ H, 0.7, "A", { H, 0.3, "B", "C" } })
	local result, _, reflow = apply(tree, "wide")
	truthy(not reflow, "reflowed")
	eq(L.leaves(result), { "A", "B", "C" })
	for _, r in pairs(rectangles(result)) do
		near(r.w, 1 / 3, "width")
	end
end)

test("row heights survive width equalization", function()
	local tree = spec({ V, 0.3, { H, 0.8, "A", "B" }, { H, 0.2, "C", "D" } })
	local result, reflow = L.desired(tree, "laptop")
	truthy(not reflow, "reflowed")
	eq(result.ratio, 0.3)
	eq(result.before.ratio, 0.5)
	eq(result.after.ratio, 0.5)
	eq(L.leaves(result), { "A", "B", "C", "D" })
end)

test("partial column grid keeps slots when it fits", function()
	local tree = spec({ H, 0.6, { V, 0.7, "A", "E" }, { H, 0.8, "B", { H, 0.3, "C", "D" } } })
	local result, reflow = L.desired(tree, "wide")
	truthy(not reflow, "reflowed")
	eq(L.leaves(result), { "A", "E", "B", "C", "D" })
	eq(result.before.ratio, 0.7)
	for _, r in pairs(rectangles(result)) do
		near(r.w, 0.25, "width")
	end
	local laptop, reflow2 = L.desired(tree, "laptop")
	truthy(reflow2, "laptop should reflow")
	eq(L.reading_order(laptop), { "A", "B", "C", "D", "E" })
end)

test("single pane is unchanged", function()
	for _, mode in ipairs({ "wide", "laptop" }) do
		local tree, reflow = L.desired(leaf("A"), mode)
		truthy(not reflow and L.same_tree(tree, leaf("A")), mode)
	end
end)

test("unknown mode is an error", function()
	truthy(not pcall(L.desired, leaf("A"), "huge"), "accepted")
end)

-- ---- order_cases.py: literal expected slots --------------------------------

local here = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/[^/]*$") or "."
local CASES = dofile(here .. "/order_cases.lua")

for _, case in ipairs(CASES) do
	local label, source, mode, expected, reflow = case[1], case[2], case[3], case[4], case[5]
	test("order case: " .. label, function()
		local root = spec(source)
		local result, tree, did_reflow = apply(root, mode)
		eq(did_reflow, reflow, "reflow")
		truthy(L.same_tree(tree, spec(expected)), "plan " .. show(tree))
		truthy(L.same_tree(result, spec(expected)), "result " .. show(result))
		truthy(L.same_tree((L.desired(result, mode)), result), "second press changes something")
	end)
end

-- ---- every shape, both modes -----------------------------------------------

test("random trees: order kept, columns equal, in-place moves rebuild the plan", function()
	for count = 1, 10 do
		for _ = 1, 60 do
			local ids = names(count)
			local root = random_tree(ids, 1, count)
			local order = L.reading_order(root)
			for _, mode in ipairs({ "wide", "laptop" }) do
				local label = mode .. " " .. show(root)
				local result, tree, reflow = apply(root, mode)
				truthy(L.same_tree(result, tree), label .. ": result " .. show(result) .. " plan " .. show(tree))
				eq(L.reading_order(result), order, label .. ": order")
				local columns = math.min(mode == "wide" and 4 or 2, count)
				local c, r = L.dimensions(result)
				eq({ c, r }, { columns, math.ceil(count / columns) }, label .. ": dimensions")
				truthy(L.single_column(result), label .. ": spanning pane")
				for id, rect in pairs(rectangles(result)) do
					near(rect.w, 1 / columns, label .. ": width of " .. id)
				end
				local again, reflow_again = L.desired(result, mode)
				truthy(not reflow_again and L.same_tree(again, result), label .. ": not idempotent")
				if reflow then
					eq(#L.replay(tree), count - 1, label .. ": one move per pane but the first")
				end
			end
		end
	end
end)

print(string.format("%d passed, %d failed", count.passed, count.failed))
if count.failed > 0 then
	rex.stop(1)
end
