-- Layout actions: arrange a tab into equal columns, and float git viewers.
--
-- arrange_wide / arrange_laptop port Herdr's arrange (herdr/lib/herdr-arrange
-- and herdr-app/bin/herdr-app-arrange). The focused tab's panes go into up to
-- 4 (wide) or 2 (laptop) equal columns; more panes add rows.
--
--   * A tab whose logical columns and rows already fit, with no pane spanning
--     columns, only gets its column widths evened out (session.resize_pane).
--     Every pane keeps its slot and rows keep their heights.
--   * Otherwise the panes reflow in structural reading order (rows left to
--     right, from the split tree, not pixel positions) into stacked columns,
--     one pane wide each. A short last row fills the left columns, so the
--     columns it skips hold taller panes.
--   * Reflow moves blocks inside their own tab with session.move_block, so
--     every process, block ID, label and the tab itself survive. Nothing is
--     closed or detached, so a failure midway leaves every pane on screen.
--   * A zoomed tab is unzoomed first. Repeating an unchanged arrangement does
--     nothing.
--
-- git_graph / git_changes open a floating pane in the focused pane's git
-- repository, running rex-git-view (rex/bin in ai-dev-environment, installed
-- to ~/.local/bin). Pressing the key again closes it, or brings it back if it
-- was minimized.
--
-- Every action takes optional session_id, window_id and block_id, so it can be
-- aimed at a tab other than the focused one. From init.lua an action only
-- reaches its own session, so name another with `rex do -s SESSION`.
--
-- The planning functions are pure and returned in the module table when the
-- chunk is called with an argument, for rex/tests/test_layout.lua.
--
-- Rex's Lua loses a write to an enclosing function's local made after pcall
-- has caught an error, so nothing here assigns an upvalue after a pcall.

local M = {}

local CAPS = { wide = 4, laptop = 2 }
local EPSILON = 1e-5
local SHELL = "com.superlogical.terminal.shell"

-- ---- the split tree --------------------------------------------------------
-- A leaf is { block = id }. A split is { dir = "horizontal"|"vertical",
-- ratio = share of `before`, before = node, after = node }. Horizontal puts
-- before on the left, vertical puts it on top, as in session.view.

local function leaf(id)
	return { block = id }
end

local function split(dir, ratio, before, after)
	return { dir = dir, ratio = ratio, before = before, after = after }
end

M.leaf, M.split = leaf, split

-- Turns a session.view layout node into a tree. nil for an empty layer.
function M.from_view(node)
	if node == nil then
		return nil
	end
	if node.block_id ~= nil then
		return leaf(node.block_id)
	end
	local s = node.split
	return split(s.direction, s.ratio, M.from_view(s.before), M.from_view(s.after))
end

function M.leaves(node, out)
	out = out or {}
	if node.block ~= nil then
		out[#out + 1] = node.block
	else
		M.leaves(node.before, out)
		M.leaves(node.after, out)
	end
	return out
end

local function first_leaf(node)
	while node.block == nil do
		node = node.before
	end
	return node.block
end

-- Logical (columns, rows), independent of pixel sizes and ratios.
function M.dimensions(node)
	if node.block ~= nil then
		return 1, 1
	end
	local lc, lr = M.dimensions(node.before)
	local rc, rr = M.dimensions(node.after)
	if node.dir == "horizontal" then
		return lc + rc, math.max(lr, rr)
	end
	return math.max(lc, rc), lr + rr
end

-- Structural rows, left to right; uneven dividers can't swap slots.
function M.reading_order(root)
	local found = {}
	local function visit(node, column, row)
		if node.block ~= nil then
			found[#found + 1] = { row = row, column = column, index = #found, block = node.block }
			return
		end
		local columns, rows = M.dimensions(node.before)
		visit(node.before, column, row)
		if node.dir == "horizontal" then
			visit(node.after, column + columns, row)
		else
			visit(node.after, column, row + rows)
		end
	end
	visit(root, 0, 0)
	table.sort(found, function(a, b)
		if a.row ~= b.row then
			return a.row < b.row
		end
		if a.column ~= b.column then
			return a.column < b.column
		end
		return a.index < b.index
	end)
	local ids = {}
	for i, f in ipairs(found) do
		ids[i] = f.block
	end
	return ids
end

-- A vertical split over unequal widths means a pane below spans columns.
function M.single_column(node)
	if node.block ~= nil then
		return true
	end
	if node.dir == "vertical" and M.dimensions(node.before) ~= M.dimensions(node.after) then
		return false
	end
	return M.single_column(node.before) and M.single_column(node.after)
end

-- Keep the shape and the row heights; weight horizontal splits by columns.
function M.equal_widths(node)
	if node.block ~= nil then
		return leaf(node.block)
	end
	local before = M.equal_widths(node.before)
	local after = M.equal_widths(node.after)
	local ratio = node.ratio
	if node.dir == "horizontal" then
		local left = M.dimensions(before)
		local right = M.dimensions(after)
		ratio = left / (left + right)
	end
	return split(node.dir, ratio, before, after)
end

local function equal_splits(nodes, first, last, dir)
	if first == last then
		return nodes[first]
	end
	local count = last - first + 1
	local middle = math.floor(count / 2)
	return split(dir, middle / count,
		equal_splits(nodes, first, first + middle - 1, dir),
		equal_splits(nodes, first + middle, last, dir))
end

-- Row-major reading order, built as stacked columns. No pane spans columns.
function M.grid(ids, columns)
	local seen = {}
	for _, id in ipairs(ids) do
		if seen[id] then
			error("grid requires unique panes", 0)
		end
		seen[id] = true
	end
	if #ids == 0 or columns < 1 then
		error("grid requires panes and a positive column count", 0)
	end
	local stacks = {}
	for c = 1, math.min(columns, #ids) do
		local members = {}
		for i = c, #ids, columns do
			members[#members + 1] = leaf(ids[i])
		end
		stacks[c] = equal_splits(members, 1, #members, "vertical")
	end
	return equal_splits(stacks, 1, #stacks, "horizontal")
end

function M.same_tree(a, b)
	if (a.block ~= nil) ~= (b.block ~= nil) then
		return false
	end
	if a.block ~= nil then
		return a.block == b.block
	end
	return a.dir == b.dir
		and math.abs(a.ratio - b.ratio) < EPSILON
		and M.same_tree(a.before, b.before)
		and M.same_tree(a.after, b.after)
end

-- The tree the tab should have, and whether panes must move to reach it.
function M.desired(root, mode)
	local cap = CAPS[mode]
	if cap == nil then
		error("unknown arrange mode " .. tostring(mode), 0)
	end
	local ids = M.reading_order(root)
	local columns = math.min(cap, #ids)
	local rows = math.ceil(#ids / columns)
	local have_columns, have_rows = M.dimensions(root)
	if have_columns == columns and have_rows == rows and M.single_column(root) then
		return M.equal_widths(root), false
	end
	return M.grid(ids, columns), true
end

-- Both trees share a topology. Each changed ratio becomes one resize_pane
-- call; the first block on each side picks exactly that split's border.
function M.ratio_updates(before, after, out)
	out = out or {}
	if before.block ~= nil then
		return out
	end
	if math.abs(before.ratio - after.ratio) >= EPSILON then
		out[#out + 1] = {
			direction = before.dir,
			before_block_id = first_leaf(before.before),
			after_block_id = first_leaf(before.after),
			ratio = after.ratio,
		}
	end
	M.ratio_updates(before.before, after.before, out)
	M.ratio_updates(before.after, after.after, out)
	return out
end

-- Moves that rebuild `tree` in place, parents before children. When a split
-- is reached, its whole region is still the first block of `before`, so
-- moving the first block of `after` beside it divides exactly that region.
-- Each move takes its block out of the old arrangement, which collapses
-- around it, so once every block has moved only the new tree is left.
function M.replay(node, out)
	out = out or {}
	if node.block ~= nil then
		return out
	end
	out[#out + 1] = {
		block_id = first_leaf(node.after),
		anchor_block_id = first_leaf(node.before),
		direction = node.dir,
		ratio = node.ratio,
	}
	M.replay(node.before, out)
	M.replay(node.after, out)
	return out
end

-- ---- finding the target ----------------------------------------------------

local function check(result, err, what)
	if result == nil then
		error(what .. ": " .. tostring(err), 0)
	end
	return result
end

local function window_holds(window, block_id)
	for _, layer in ipairs(window.layers or {}) do
		for _, b in ipairs(layer.blocks or {}) do
			if b.block_id == block_id then
				return true
			end
		end
	end
	return false
end

local function find_window(view, window_id, block_id)
	for _, window in ipairs(view.windows or {}) do
		if window_id ~= nil then
			if window.window_id == window_id then
				return window
			end
		elseif block_id ~= nil then
			if window_holds(window, block_id) then
				return window
			end
		elseif window.window_id == view.active_window_id then
			return window
		end
	end
end

-- Resolves (session_id, view, window, block_id) from explicit arguments,
-- falling back to the action's own session and focused block. A window or
-- block in another session is found by searching every session.
local function resolve(ctx, args)
	local window_id = args.window_id
	local block_id = args.block_id
	if window_id == nil and block_id == nil then
		block_id = ctx.block_id
	end
	local function look(session_id)
		local view, err = rex.session.view{ session_id = session_id }
		if view == nil and tostring(err):find("not attached", 1, true) and rex.session.attach ~= nil then
			-- Calls only reach sessions the connection is attached to.
			if rex.session.attach{ session_id = session_id } ~= nil then
				view = rex.session.view{ session_id = session_id }
			end
		end
		local window = view and find_window(view, window_id, block_id)
		if window ~= nil then
			return session_id, view, window, block_id or window.focused_block_id
		end
	end
	local first = args.session_id or ctx.session_id
	if first ~= nil then
		local session_id, view, window, block = look(first)
		if session_id ~= nil then
			return session_id, view, window, block
		end
	end
	if args.session_id == nil and (window_id ~= nil or block_id ~= nil) then
		local list = rex.call("session.list")
		for _, s in ipairs((list and list.sessions) or {}) do
			if s.session_id ~= first then
				local session_id, view, window, block = look(s.session_id)
				if session_id ~= nil then
					return session_id, view, window, block
				end
			end
		end
	end
	-- An action from init.lua only reaches its own session; `rex do -s` picks it.
	error("no tab found for " .. tostring(window_id or block_id or "the active window")
		.. "; for a tab in another session, pass -s SESSION to rex do", 0)
end

local function tiled_layer(window)
	for _, layer in ipairs(window.layers or {}) do
		if layer.kind == "tiled" then
			return layer
		end
	end
end

local function read_window(session_id, window_id)
	local view = check(rex.session.view{ session_id = session_id }, nil, "session.view")
	local window = find_window(view, window_id)
	if window == nil then
		error("the tab closed while it was being arranged", 0)
	end
	return view, window
end

-- ---- arrange ---------------------------------------------------------------

local busy = {}

local function arrange(ctx, args, mode)
	local session_id, view, window = resolve(ctx, args)
	local window_id = window.window_id
	local layer = tiled_layer(window)
	local root = layer and M.from_view(layer.layout)
	if root == nil then
		return { window_id = window_id, panes = 0, mode = mode, changed = false }
	end
	local panes = #M.leaves(root)
	local tree, reflow = M.desired(root, mode)
	local zoomed = window.tiled_zoomed_block_id ~= nil
	if M.same_tree(tree, root) and not zoomed then
		return { window_id = window_id, panes = panes, mode = mode, changed = false }
	end
	if busy[window_id] then
		error("this tab is already being arranged; try again shortly", 0)
	end
	busy[window_id] = true
	local ok, err = pcall(function()
		local focused = window.focused_block_id
		local active = view.active_window_id
		if zoomed then
			-- With window_id, focus and the active window stay put.
			check(rex.session.zoom_block{ session_id = session_id, window_id = window_id, zoom = false }, nil, "zoom_block")
		end
		if not reflow then
			for _, update in ipairs(M.ratio_updates(root, tree)) do
				update.session_id = session_id
				check(rex.session.resize_pane(update), nil, "resize_pane")
			end
		else
			for _, step in ipairs(M.replay(tree)) do
				step.session_id = session_id
				step.side = "after"
				check(rex.session.move_block(step), nil, "move_block " .. step.block_id)
			end
		end
		local after_view, after = read_window(session_id, window_id)
		if active ~= window_id and after_view.active_window_id == window_id then
			-- Moving a tab's focused block makes that tab active. Show the tab
			-- the session showed before, unless something else changed it.
			rex.session.focus_window{ session_id = session_id, window_id = active }
		elseif focused ~= nil and after.focused_block_id ~= focused and after_view.active_window_id == window_id then
			-- A moved block keeps focus, but restore it if anything shifted it.
			rex.session.focus_block{ session_id = session_id, block_id = focused }
		end
		local actual = M.from_view(tiled_layer(after).layout)
		if actual == nil or not M.same_tree(actual, tree) then
			error("layout verification failed; every pane is still in the tab", 0)
		end
	end)
	busy[window_id] = nil
	if not ok then
		error("arrange " .. mode .. ": " .. tostring(err), 0)
	end
	return { window_id = window_id, panes = panes, mode = mode, changed = true, reflow = reflow }
end

local TARGET_ARGS = { session_id = "string?", window_id = "string?", block_id = "string?" }

rex.action{
	name = "arrange_wide",
	title = "Arrange Panes: Wide (4 Columns)",
	description = "Arrange the focused tab's panes into up to four equal columns, keeping every process.",
	category = "Layout",
	keywords = "arrange layout columns grid equalize balance wide",
	args = TARGET_ARGS,
	run = function(ctx, args)
		return arrange(ctx, args, "wide")
	end,
}

rex.action{
	name = "arrange_laptop",
	title = "Arrange Panes: Laptop (2 Columns)",
	description = "Arrange the focused tab's panes into up to two equal columns, keeping every process.",
	category = "Layout",
	keywords = "arrange layout columns grid equalize balance laptop",
	args = TARGET_ARGS,
	run = function(ctx, args)
		return arrange(ctx, args, "laptop")
	end,
}

-- ---- git viewers -----------------------------------------------------------

local VIEWS = {
	graph = { label = "Git Graph" },
	changes = { label = "Git Changes" },
}
local BOUNDS = { 0.06, 0.05, 0.88, 0.9 }

local function viewer_command(mode, root)
	local helper = (os.getenv("HOME") or "") .. "/.local/bin/rex-git-view"
	local file = io.open(helper, "r")
	if file ~= nil then
		file:close()
		return { helper, mode, root }
	end
	-- Plain git with a pager, for when the helper isn't installed.
	local git = mode == "graph"
		and "git log --graph --date-order --decorate --color=always --exclude=refs/stash --all"
		or "{ git -c color.status=always status --short --branch; echo; git diff HEAD --color=always; } 2>&1"
	return { "sh", "-c", git .. " | less -R -S" }
end

local function decode_file_url(url)
	local path = url:match("^file://[^/]*(/.*)$")
	if path == nil then
		return nil
	end
	return (path:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end))
end

-- The working directory of the block's foreground process, or failing that
-- the one its shell last reported.
local function block_dir(session_id, block_id)
	local call = function(method)
		return rex.call("block.method", { session_id = session_id, block_id = block_id, method = method, args = {} })
	end
	local process = call("process")
	if process ~= nil then
		for _, key in ipairs({ "foreground", "child" }) do
			local p = process[key]
			if p ~= nil and p.cwd ~= nil and p.cwd ~= "" then
				return p.cwd
			end
		end
	end
	local pwd = call("pwd")
	return pwd and pwd.pwd and decode_file_url(pwd.pwd)
end

local function git_root(dir)
	if dir == nil then
		return nil
	end
	local r = rex.exec({ "git", "-C", dir, "rev-parse", "--show-toplevel" }, { timeout = 5 })
	if r == nil or not r.ok then
		return nil
	end
	local root = r.stdout:gsub("%s+$", "")
	if root == "" then
		return nil
	end
	return root
end

local function find_viewer(window, label)
	for _, layer in ipairs(window.layers or {}) do
		if layer.kind ~= "tiled" then
			for _, b in ipairs(layer.blocks or {}) do
				if b.label == label then
					return layer
				end
			end
		end
	end
end

local function git_view(ctx, args, mode)
	local view = VIEWS[mode]
	local session_id, _, window, block_id = resolve(ctx, args)
	local existing = find_viewer(window, view.label)
	if existing ~= nil then
		if existing.state == "minimized" then
			check(rex.session.set_layer_state{
				session_id = session_id, layer_id = existing.layer_id, state = "normal", focus = true,
			}, nil, "set_layer_state")
			return { layer_id = existing.layer_id, shown = true }
		end
		check(rex.session.close_layer{ session_id = session_id, layer_id = existing.layer_id }, nil, "close_layer")
		return { layer_id = existing.layer_id, closed = true }
	end
	local dir = args.dir or (block_id and block_dir(session_id, block_id))
	local root = git_root(dir)
	if root == nil then
		error("Not in a git repository", 0)
	end
	local layer = check(rex.session.new_layer{
		session_id = session_id,
		window_id = window.window_id,
		bounds = BOUNDS,
		focus = true,
		layout = { block = {
			flavor = SHELL,
			label = view.label,
			options = { command = viewer_command(mode, root), cwd = root },
		} },
	}, nil, "new_layer")
	return { layer_id = layer.layer_id, root = root, opened = true }
end

local GIT_ARGS = { session_id = "string?", window_id = "string?", block_id = "string?", dir = "string?" }

rex.action{
	name = "git_graph",
	title = "Git Graph",
	description = "Toggle a floating commit graph for the focused pane's git repository.",
	category = "Git",
	keywords = "git graph log history commits branches",
	args = GIT_ARGS,
	run = function(ctx, args)
		return git_view(ctx, args, "graph")
	end,
}

rex.action{
	name = "git_changes",
	title = "Git Changes",
	description = "Toggle a floating view of the working tree's changes in the focused pane's git repository.",
	category = "Git",
	keywords = "git changes diff status working tree",
	args = GIT_ARGS,
	run = function(ctx, args)
		return git_view(ctx, args, "changes")
	end,
}

-- require and the tests pass an argument and get the planning functions.
-- `rex do layout.lua --action ...` passes none and prints the chunk's return
-- value, which can't hold functions.
if select("#", ...) > 0 then
	return M
end
