-- Live tests for modules/layout.lua in a real Rex session: arrange_wide and
-- arrange_laptop on tabs of 1 to 8 panes in assorted layouts, the order cases,
-- zoom, focus, a floating layer, and the git_graph / git_changes toggles.
--
--   rex new rextest-layout --json
--   rex do -s <that session_id> ~/Projects/ai-dev-environment/rex/tests/test_live.lua
--   rex kill <that session_id>
--
-- It refuses to run unless the session's label starts with "rextest". Every
-- tab it opens, it closes. Panes run `sleep`, so a moved pane's process ID
-- proves its process survived. REX_LAYOUT_MODULE picks the module file.

local path = os.getenv("REX_LAYOUT_MODULE") or ((os.getenv("HOME") or "") .. "/.config/rex/modules/layout.lua")
local L = assert(loadfile(path))("test")
local here = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/[^/]*$") or "."
local CASES = dofile(here .. "/order_cases.lua")
local H, V = "horizontal", "vertical"
local SID = rex.session_id

local first_view = assert(rex.session.view{ session_id = SID })
if not tostring(first_view.label):match("^rextest") then
	error("run this in a scratch session labelled rextest-*, not " .. tostring(first_view.label), 0)
end

-- Counts live in a table: Rex's Lua loses writes to an enclosing local made
-- after pcall has caught an error.
local count = { passed = 0, failed = 0 }

local function test(label, fn)
	local ok, err = pcall(fn)
	if ok then
		count.passed = count.passed + 1
		print("PASS " .. label)
	else
		count.failed = count.failed + 1
		print("FAIL " .. label .. ": " .. tostring(err))
	end
end

local function show(value)
	return type(value) == "table" and (rex.json.encode(value) or "<table>") or tostring(value)
end

local function eq(a, b, what)
	if show(a) ~= show(b) then
		error((what or "values differ") .. ": got " .. show(a) .. ", want " .. show(b), 2)
	end
end

local function truthy(value, what)
	if not value then
		error(what or "expected true", 2)
	end
end

local function ok(result, err, what)
	if result == nil then
		error((what or "call") .. ": " .. tostring(err), 2)
	end
	return result
end

-- ---- building tabs ---------------------------------------------------------

local function spec_tree(s)
	if type(s) == "string" then
		return L.leaf(s)
	end
	return L.split(s[1], s[2], spec_tree(s[3]), spec_tree(s[4]))
end

local function spec_layout(s)
	if type(s) == "string" then
		return { block = {
			flavor = "com.superlogical.terminal.shell",
			label = s,
			options = { command = { "sleep", "3600" }, shell = "none" },
		} }
	end
	return { split = { direction = s[1], ratio = s[2], before = spec_layout(s[3]), after = spec_layout(s[4]) } }
end

local function window_of(view, window_id)
	for _, w in ipairs(view.windows or {}) do
		if w.window_id == window_id then
			return w
		end
	end
end

local function tiled(window)
	for _, layer in ipairs(window.layers) do
		if layer.kind == "tiled" then
			return layer
		end
	end
end

-- The tab as a tree of pane names, plus its window and view.
local function read(window_id)
	local view = ok(rex.session.view{ session_id = SID }, nil, "view")
	local window = assert(window_of(view, window_id), "tab is gone")
	local layer = tiled(window)
	local names, ids = {}, {}
	for _, b in ipairs(layer.blocks) do
		names[b.block_id] = b.label
		ids[b.label] = b.block_id
	end
	local function rename(node)
		if node.block ~= nil then
			return L.leaf(names[node.block] or node.block)
		end
		return L.split(node.dir, node.ratio, rename(node.before), rename(node.after))
	end
	return rename(L.from_view(layer.layout)), window, view, ids
end

local function pids(ids)
	local out = {}
	for name, id in pairs(ids) do
		local p = rex.call("block.method", { session_id = SID, block_id = id, method = "process", args = {} })
		out[name] = p and p.child and p.child.pid
	end
	return out
end

local function open(label, s)
	local made = ok(rex.session.new_window{ session_id = SID, window_label = label, layout = spec_layout(s) }, nil, "new_window")
	return made.window_id
end

local function close(window_id)
	rex.session.close_window{ session_id = SID, window_id = window_id }
end

local function invoke(name, args)
	local result, err = rex.invoke(name, args)
	return ok(result, err, name)
end

-- Arrange a fresh tab built from `source` and check everything that must hold.
-- `expected` is a spec, or nil to use the plan the module computes.
local function check_arrange(label, source, mode, expected, reflow, opts)
	opts = opts or {}
	local window_id = open(label, source)
	local opened = { window_id }
	local okay, err = pcall(function()
		local _, window, _, ids = read(window_id)
		local names = L.leaves(spec_tree(source))
		local focus_name = ids.C and "C" or names[#names]
		ok(rex.session.focus_block{ session_id = SID, block_id = ids[focus_name] }, nil, "focus_block")
		if opts.zoom then
			ok(rex.session.zoom_block{ session_id = SID, block_id = ids[focus_name], zoom = true }, nil, "zoom_block")
		end
		if opts.floating then
			ok(rex.session.new_layer{ session_id = SID, window_id = window_id, bounds = { 0.6, 0.6, 0.3, 0.3 },
				layout = spec_layout("F") }, nil, "new_layer")
		end
		local active_id = window_id
		if opts.inactive then
			active_id = open(label .. " (active)", "Z")
			opened[#opened + 1] = active_id
		end
		local before_tree, before_window, before_view = read(window_id)
		local before_pids = pids(ids)
		local windows_before = {}
		for i, w in ipairs(before_view.windows) do
			windows_before[i] = w.window_id
		end
		eq(before_view.active_window_id, active_id, "active tab before")
		eq(before_window.focused_block_id ~= nil, true, "focus before")
		local focused_before = before_window.focused_block_id

		local target = { session_id = SID, window_id = window_id }
		if opts.by_block then
			target = { block_id = ids[names[1]] }
		end
		local result = invoke("arrange_" .. mode, target)
		local want = expected and spec_tree(expected) or (L.desired(before_tree, mode))
		local after_tree, after_window, after_view, after_ids = read(window_id)
		truthy(L.same_tree(after_tree, want), "layout " .. show(after_tree) .. ", want " .. show(want))
		if reflow ~= nil then
			eq(result.reflow == true, reflow, "reflow")
		end
		eq(result.changed, not L.same_tree(before_tree, want) or opts.zoom == true, "changed")
		eq(after_window.focused_block_id, focused_before, "focused pane")
		eq(after_window.tiled_zoomed_block_id, nil, "zoom")
		eq(after_view.active_window_id, active_id, "active tab after")
		eq(pids(after_ids), before_pids, "processes")
		local windows_after = {}
		for i, w in ipairs(after_view.windows) do
			windows_after[i] = w.window_id
		end
		eq(windows_after, windows_before, "tab order")
		if opts.floating then
			eq(#after_window.layers, 2, "floating layer kept")
			eq(after_window.layers[2].blocks[1].label, "F", "floating pane kept")
		end
		-- Equal columns, by the server's own rectangles.
		local columns = math.min(mode == "wide" and 4 or 2, #names)
		local function widths(node)
			if node.block_id ~= nil then
				truthy(math.abs(node.rect[3] - 1 / columns) < 1e-6, "width " .. node.rect[3] .. " of " .. node.block_id)
				return
			end
			widths(node.split.before)
			widths(node.split.after)
		end
		widths(tiled(after_window).layout)
		local again = invoke("arrange_" .. mode, target)
		eq(again.changed, false, "second press")
	end)
	for _, id in ipairs(opened) do
		close(id)
	end
	if not okay then
		error(err, 0)
	end
end

-- ---- cases -----------------------------------------------------------------

for _, case in ipairs(CASES) do
	local label, source, mode, expected, reflow, zoom = case[1], case[2], case[3], case[4], case[5], case[6]
	test("order case: " .. label, function()
		check_arrange(label, source, mode, expected, reflow, { zoom = zoom })
	end)
end

local NAMES = { "A", "B", "C", "D", "E", "F", "G", "H" }

local function chain(dir, first, last, ratio)
	if first == last then
		return NAMES[first]
	end
	return { dir, ratio, NAMES[first], chain(dir, first + 1, last, ratio) }
end

-- Rows of two, any odd pane spanning the bottom.
local function pairs_grid(first, last)
	if last - first <= 1 then
		return first == last and NAMES[first] or { H, 0.5, NAMES[first], NAMES[last] }
	end
	return { V, 0.4, { H, 0.6, NAMES[first], NAMES[first + 1] }, pairs_grid(first + 2, last) }
end

-- A main pane on the left, the rest stacked on the right.
local function main_stack(n)
	if n == 1 then
		return "A"
	end
	return { H, 0.65, "A", n == 2 and "B" or chain(V, 2, n, 0.3) }
end

local rng = { seed = 4242 }
local function random(n)
	rng.seed = (rng.seed * 16807) % 2147483647
	return rng.seed % n + 1
end
local function random_spec(first, last)
	if first == last then
		return NAMES[first]
	end
	local cut = first + random(last - first) - 1
	return { random(2) == 1 and H or V, random(8) / 10 + 0.05, random_spec(first, cut), random_spec(cut + 1, last) }
end

for n = 1, 8 do
	local shapes = {
		{ "columns", chain(H, 1, n, 0.3) },
		{ "rows", chain(V, 1, n, 0.4) },
		{ "pairs", pairs_grid(1, n) },
		{ "main and stack", main_stack(n) },
		{ "random", random_spec(1, n) },
	}
	for _, shape in ipairs(shapes) do
		for _, mode in ipairs({ "wide", "laptop" }) do
			local label = n .. " panes, " .. shape[1] .. ", " .. mode
			test(label, function()
				check_arrange(label, shape[2], mode)
			end)
		end
	end
end

test("targets the tab by block_id alone", function()
	check_arrange("by block", chain(V, 1, 5, 0.5), "wide", nil, true, { by_block = true })
end)

test("a floating layer stays put", function()
	check_arrange("floating", chain(H, 1, 5, 0.3), "laptop", nil, true, { floating = true })
end)

test("arranging a tab that isn't active keeps the active tab", function()
	check_arrange("inactive", chain(V, 1, 6, 0.5), "wide", nil, true, { inactive = true })
end)

-- ---- git viewers -----------------------------------------------------------

local function sh(script)
	local r = ok(rex.exec({ "sh", "-c", script }, { timeout = 20 }), nil, "exec")
	truthy(r.ok, "sh: " .. r.stderr)
	return (r.stdout:gsub("%s+$", ""))
end

local function floats(window_id)
	local _, window = read(window_id)
	local out = {}
	for _, layer in ipairs(window.layers) do
		if layer.kind ~= "tiled" then
			out[#out + 1] = { label = layer.blocks[1].label, state = layer.state or "normal", layer_id = layer.layer_id }
		end
	end
	return out
end

test("git_graph and git_changes toggle a floating viewer", function()
	local repo = sh("d=$(mktemp -d) && cd \"$d\" && git init -q && echo one > a.txt && git add a.txt"
		.. " && git -c user.name=t -c user.email=t@example.invalid commit -qm first && echo two >> a.txt && pwd -P")
	-- A real shell, as in a person's pane: a pane started with shell = "none"
	-- runs under a root-owned login whose directory can't be read.
	local made = ok(rex.session.new_window{ session_id = SID, window_label = "git", layout = { block = {
		flavor = "com.superlogical.terminal.shell", label = "repo", options = { cwd = repo },
	} } }, nil, "new_window")
	local window_id = made.window_id
	for _ = 1, 50 do
		local p = rex.call("block.method", { session_id = SID, block_id = made.block_ids[1], method = "process", args = {} })
		if p and p.foreground and p.foreground.cwd then
			break
		end
		rex.sleep(0.1)
	end
	local plain_id = open("not git", "P")
	local okay, err = pcall(function()
		local target = { session_id = SID, window_id = window_id }
		local opened = invoke("git_graph", target)
		eq(opened.opened, true, "graph opened")
		eq(opened.root, repo, "graph root")
		eq(floats(window_id)[1].label, "Git Graph", "graph float")
		eq(invoke("git_graph", target).closed, true, "graph closed")
		eq(#floats(window_id), 0, "graph float gone")

		eq(invoke("git_changes", target).opened, true, "changes opened")
		eq(invoke("git_graph", target).opened, true, "graph beside changes")
		eq(#floats(window_id), 2, "one float each")
		local changes = floats(window_id)[1]
		eq(changes.label, "Git Changes", "changes float")
		ok(rex.session.set_layer_state{ session_id = SID, layer_id = changes.layer_id, state = "minimized" }, nil, "minimize")
		eq(invoke("git_changes", target).shown, true, "minimized float shown")
		eq(floats(window_id)[1].state, "normal", "float restored")
		eq(#floats(window_id), 2, "no second changes float")
		eq(invoke("git_changes", target).closed, true, "changes closed")
		eq(invoke("git_graph", target).closed, true, "graph closed again")
		eq(#floats(window_id), 0, "all floats gone")

		local result, failure = rex.invoke("git_graph", { session_id = SID, window_id = plain_id, dir = "/" })
		eq(result, nil, "no float outside a repository")
		truthy(tostring(failure):find("Not in a git repository", 1, true), "message: " .. tostring(failure))
		eq(#floats(plain_id), 0, "nothing opened outside a repository")
	end)
	close(window_id)
	close(plain_id)
	sh("rm -rf '" .. repo .. "'")
	if not okay then
		error(err, 0)
	end
end)

print(string.format("%d passed, %d failed", count.passed, count.failed))
if count.failed > 0 then
	rex.stop(1)
end
