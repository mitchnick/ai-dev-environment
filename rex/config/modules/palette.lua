-- Palette actions ported from Herdr (ai-dev-environment/herdr-app):
--   model_picker    Cmd+E             opens the model picker (Esc e for Claude/Codex/Pi; /model for Antigravity)
--   link_picker     Shift+Cmd+K       the links the focused agent mentioned; Enter opens one
--   link_copy       (palette)         the same list; Enter copies the link instead
--   pane_move_menu  Shift+Cmd+M       re-split, swap, or move the focused pane elsewhere
--   session_goto    Alt+Cmd+N, Ctrl+N the Nth session, in the sidebar's order
-- init.lua binds the keys once this module loads.
--
-- Every action that asks also takes its answers as args, plus block_id, so it runs
-- with nobody there. dry_run=true changes nothing and asks nothing: it returns the list
-- it would show, or the calls it would make and the client actions it would queue.
-- pane_move_menu's no_client=true makes the calls but returns the client actions.
--   rex do ~/.config/rex/modules/palette.lua --action link_picker block_id=BLOCK dry_run=true

local TERMINAL = "com.superlogical.terminal"
local HOME = os.getenv("HOME") or ""
local LINKS = HOME .. "/.local/bin/rex-links"

local function fail(message)
	error(message, 0)
end

-- One row that only says something, for an empty list or an error, so a key press
-- never seems to do nothing.
local function notice(args, title, text)
	if args.dry_run then
		return { notice = text }
	end
	rex.ui.pick{ title = title, items = { { id = "notice", title = text } } }
end

-- The answer to one question: from args when given, else from a pick. A dry run asks
-- nothing and returns nil plus what it would have shown.
local function ask(args, key, spec)
	local given = args[key]
	if given ~= nil then
		for _, item in ipairs(spec.items) do
			if item.id == given then
				return given
			end
		end
		fail(key .. " " .. tostring(given) .. " isn't one of the choices.")
	end
	if args.dry_run then
		return nil, { ask = key, title = spec.title, items = spec.items }
	end
	return (rex.ui.pick(spec))
end

-- A server call that fails loudly. A script run with rex do is attached only to its
-- own session, so a call on another one fails with "not attached". Attach just for the
-- call and detach after, so this connection never keeps a session or owns its blocks.
local function call(method, params, soft)
	local joined, result, err = {}, nil, nil
	for _ = 1, 3 do
		result, err = rex.call(method, params)
		local sid = result == nil and tostring(err):match("not attached to session (session:[%w%-]+)")
		if not sid or joined[sid] or rex.call("session.attach", { session_id = sid }) == nil then
			break
		end
		joined[sid] = true
	end
	for sid in pairs(joined) do
		rex.call("session.detach", { session_id = sid })
	end
	if result == nil and not soft then
		fail(method .. ": " .. tostring(err))
	end
	return result, err
end

local PROGRAMS = { claude = "Claude Code", codex = "Codex", pi = "Pi", agy = "Antigravity" }

local function basename(path)
	return (path or ""):match("([^/]+)/*$") or ""
end

local function program_name(proc)
	-- Claude's native installer names the binary after its version.
	if (proc.path or ""):find("/claude/versions/", 1, true) then
		return "claude"
	end
	local name = basename(proc.script or proc.argv0 or proc.name):gsub("^%-", ""):gsub("%.[mc]?js$", "")
	return name
end

---------------------------------------------------------------------------------------
-- Model picker

rex.action{
	name = "model_picker",
	title = "Open Agent Model Picker",
	description = "Opens the model picker in the focused terminal: Esc e for Claude, Codex and Pi, or /model for Antigravity.",
	category = "Agents",
	keywords = "model switch claude codex pi agy antigravity",
	args = { block_id = "string?", dry_run = "boolean?" },
	run = function(ctx, args)
		local block = args.block_id or ctx.block_id
		if block == nil then
			fail("No terminal has the keyboard.")
		end
		local data = "\27e"
		local proc = rex.block.call(TERMINAL, "process", { block_id = block })
		local fg = proc and (proc.foreground or proc.child)
		if fg and program_name(fg) == "agy" then
			data = "/model\r"
		end
		local write = { data = data, block_id = block }
		if args.dry_run then
			return { write = write }
		end
		local _, err = rex.block.call(TERMINAL, "write", write)
		if err ~= nil then
			fail(err)
		end
	end,
}

---------------------------------------------------------------------------------------
-- Link picker: ~/.local/bin/rex-links finds the URLs, newest first. It reads the
-- Claude or Codex transcript when there is one, so URLs hidden behind Markdown link
-- text still show, and otherwise the screen and scrollback.

local SOURCE = { transcript = "from the agent's replies", screen = "from the screen" }
local EMPTY = {
	transcript = "The agent hasn't mentioned any links.",
	screen = "No links on this terminal's screen or scrollback.",
}

local function links_for(block)
	local r, err = rex.exec({ LINKS, "--block", block }, { timeout = 20 })
	if r == nil then
		return nil, err
	end
	if not r.ok then
		local detail = r.stderr ~= "" and r.stderr or r.stdout
		return nil, (detail:gsub("%s+$", ""))
	end
	return rex.json.decode(r.stdout)
end

-- "github.com/owner/repo/pull/12" for https://www.github.com/owner/repo/pull/12/
local function link_item(url, n)
	local host, rest = url:match("^%a[%w+.-]*://([^/?#]+)(.*)$")
	host, rest = host or url, rest or ""
	local title = (host:gsub("^www%.", "")) .. rest
	title = title:gsub("/$", "")
	return { id = url, title = title, subtitle = host, icon = "link", detail = tostring(n) }
end

local function choose_link(ctx, args, copy)
	local url = args.url
	if url == nil then
		local block = args.block_id or ctx.block_id
		if block == nil then
			return notice(args, "Links", "No terminal has the keyboard.")
		end
		local found, err = links_for(block)
		if type(found) ~= "table" then
			return notice(args, "Links", "Couldn't read the links: " .. tostring(err))
		end
		local items = {}
		for i, u in ipairs(found.urls or {}) do
			items[#items + 1] = link_item(u, i)
		end
		local title = (copy and "Copy Link" or "Links") .. " · " .. (SOURCE[found.source] or tostring(found.source))
		if args.dry_run then
			return { source = found.source, title = title, items = items, notice = #items == 0 and EMPTY[found.source] or nil }
		end
		if #items == 0 then
			return notice(args, title, EMPTY[found.source] or "No links found.")
		end
		url = rex.ui.pick{ title = title, placeholder = "Filter links…", items = items }
		if url == nil then
			return
		end
	end
	if copy then
		-- pbcopy runs where the server does: this Mac, unless the session is on a remote host.
		local argv = { "/usr/bin/pbcopy" }
		if args.dry_run then
			return { exec = argv, stdin = url }
		end
		local r, err = rex.exec(argv, { stdin = url, timeout = 5 })
		if r == nil or not r.ok then
			fail("Couldn't copy the link: " .. tostring(r and r.stderr or err))
		end
		return
	end
	-- The client opens it, so a link from a remote host still opens on this Mac.
	if args.dry_run then
		return { queue = { name = "client.url.open", args = { url = url } } }
	end
	rex.client.queue("client.url.open", { url = url })
end

local LINK_ARGS = { block_id = "string?", url = "string?", dry_run = "boolean?" }

rex.action{
	name = "link_picker",
	title = "Open Link from Pane…",
	description = "Lists the links the focused terminal's agent mentioned, newest first, and opens the one you pick.",
	category = "Links",
	keywords = "url link open browser openr",
	args = LINK_ARGS,
	run = function(ctx, args)
		return choose_link(ctx, args, false)
	end,
}

rex.action{
	name = "link_copy",
	title = "Copy Link from Pane…",
	description = "Lists the links the focused terminal's agent mentioned, newest first, and copies the one you pick.",
	category = "Links",
	keywords = "url link copy clipboard openr",
	args = LINK_ARGS,
	run = function(ctx, args)
		return choose_link(ctx, args, true)
	end,
}

---------------------------------------------------------------------------------------
-- Move-pane menu (Herdr's pane-mover): re-split beside a pane of this tab, swap with a
-- neighbour, or move to another tab, another session, a new tab or a new session, or
-- move the whole tab to another session.

local DIRS = { "left", "right", "up", "down" }
local ARROW = { left = "←", right = "→", up = "↑", down = "↓" }
local BESIDE = { left = "left of", right = "right of", up = "above", down = "below" }
local WHERE = { left = "left (side by side)", right = "right (side by side)", up = "top (stacked)", down = "bottom (stacked)" }
local SPLIT = {
	left = { direction = "horizontal", side = "before" },
	right = { direction = "horizontal", side = "after" },
	up = { direction = "vertical", side = "before" },
	down = { direction = "vertical", side = "after" },
}
local EPS = 1e-6

-- "Claude Code · api", "zsh · rex": what the pane runs, and where.
local function pane_label(sid, b, cache)
	if cache and cache[b.block_id] then
		return cache[b.block_id]
	end
	local what, where = b.label, nil
	local default = (b.flavor or ""):match("([^.]+)$") or ""
	if b.creator_name == TERMINAL then
		local p = call("block.method", { session_id = sid, block_id = b.block_id, method = "process", args = {} }, true)
		local fg = p and (p.foreground or p.child)
		if fg then
			if what == nil or what == "" or what == default then
				local name = program_name(fg)
				what = PROGRAMS[name] or name
			end
			where = basename(fg.cwd)
		end
	end
	if what == nil or what == "" then
		what = default ~= "" and default or "pane"
	end
	local text = (where and where ~= "") and (what .. " · " .. where) or what
	if cache then
		cache[b.block_id] = text
	end
	return text
end

local function walk(node, rects)
	if node ~= nil then
		if node.block_id ~= nil then
			rects[node.block_id] = node.rect
		elseif node.split ~= nil then
			walk(node.split.before, rects)
			walk(node.split.after, rects)
		end
	end
	return rects
end

local function window_blocks(w)
	local out = {}
	for _, layer in ipairs(w.layers or {}) do
		for _, b in ipairs(layer.blocks or {}) do
			out[#out + 1] = { block = b, layer = layer }
		end
	end
	return out
end

-- The session, the pane's tab, and the panes it could re-split beside or swap with.
local function snapshot(sid, block)
	local view = call("session.view", { session_id = sid })
	local st = { sid = sid, block = block, view = view, labels = {}, rects = {}, siblings = {}, count = 0 }
	for _, w in ipairs(view.windows or {}) do
		for _, it in ipairs(window_blocks(w)) do
			if it.block.block_id == block then
				st.window, st.layer, st.info = w, it.layer, it.block
			end
		end
	end
	if st.window == nil then
		fail("That pane isn't in a tab of this session.")
	end
	for _, it in ipairs(window_blocks(st.window)) do
		st.count = st.count + 1
		if it.layer.kind == "tiled" and it.block.block_id ~= block then
			st.siblings[#st.siblings + 1] = it.block
		end
	end
	for _, layer in ipairs(st.window.layers or {}) do
		if layer.kind == "tiled" then
			walk(layer.layout, st.rects)
		end
	end
	st.tiled = st.layer.kind == "tiled"
	st.sessions = call("session.list", {}).sessions or {}
	for _, s in ipairs(st.sessions) do
		if s.session_id == sid then
			st.session_label = s.label
		end
	end
	return st
end

-- The pane that shares the most of this pane's edge in a direction. Rects are
-- { x, y, width, height } in the window, from 0 to 1.
local function neighbour(st, dir)
	local a = st.rects[st.block]
	if a == nil then
		return nil
	end
	local best, most
	for _, b in ipairs(st.siblings) do
		local r = st.rects[b.block_id]
		if r ~= nil then
			local gap, overlap
			if dir == "left" or dir == "right" then
				gap = dir == "left" and (r[1] + r[3] - a[1]) or (a[1] + a[3] - r[1])
				overlap = math.min(a[2] + a[4], r[2] + r[4]) - math.max(a[2], r[2])
			else
				gap = dir == "up" and (r[2] + r[4] - a[2]) or (a[2] + a[4] - r[2])
				overlap = math.min(a[1] + a[3], r[1] + r[3]) - math.max(a[1], r[1])
			end
			if math.abs(gap) < EPS and overlap > EPS and (most == nil or overlap > most + EPS) then
				best, most = b, overlap
			end
		end
	end
	return best
end

local function label_of(st, b)
	return pane_label(st.sid, b, st.labels)
end

local function root_items(st)
	local items = {}
	local function add(id, title, group, icon)
		items[#items + 1] = { id = id, title = title, subtitle = group, icon = icon }
	end
	local first = st.siblings[1]
	if first ~= nil then
		local name = label_of(st, first)
		for _, d in ipairs(DIRS) do
			add("resplit:" .. d, "Re-split " .. ARROW[d] .. " " .. BESIDE[d] .. " " .. name, "This tab", "terminal")
		end
		if #st.siblings > 1 then
			add("resplit", "Re-split beside another pane…", "This tab", "terminal")
		end
		if st.tiled then
			for _, d in ipairs(DIRS) do
				local other = neighbour(st, d)
				if other ~= nil then
					add("swap:" .. d, "Swap " .. ARROW[d] .. " with " .. label_of(st, other), "This tab", "terminal")
				end
			end
		end
	end
	local others = #st.sessions > 1
	if others or #(st.view.windows or {}) > 1 then
		add("tab", "Move to another tab…", "Elsewhere", "folder")
	end
	if others then
		add("session", "Move to another session…", "Elsewhere", "folder")
	end
	if first ~= nil then
		add("new_tab", "Move to a new tab", "Elsewhere", "plus")
	end
	add("new_session", "Move to a new session", "Elsewhere", "plus")
	if others then
		if st.count > 1 then
			add("tab_session", "Move this tab to another session…", "Whole tab", "folder")
		end
		add("tab_next_session", "Move this tab to the next session", "Whole tab")
		add("tab_prev_session", "Move this tab to the previous session", "Whole tab")
	end
	return items
end

-- A tab's own label, else (for the "Window 89abcdef" Rex makes up) its focused pane's.
local function tab_name(sid, w, anchor, cache)
	local label = w.label or ""
	if label ~= "" and not label:match("^Window %x+$") then
		return label
	end
	return anchor and pane_label(sid, anchor, cache) or label
end

-- Every other tab, this session's first, each with the pane a move lands beside.
local function tab_items(st)
	local items, dests, cache = {}, {}, {}
	local order = {}
	for _, s in ipairs(st.sessions) do
		if s.session_id == st.sid then
			table.insert(order, 1, s)
		else
			order[#order + 1] = s
		end
	end
	for _, s in ipairs(order) do
		local view = s.session_id == st.sid and st.view or call("session.view", { session_id = s.session_id }, true)
		for _, w in ipairs(view and view.windows or {}) do
			if w.window_id ~= st.window.window_id then
				local blocks, anchor = window_blocks(w), nil
				for _, it in ipairs(blocks) do
					if it.block.block_id == w.focused_block_id or (anchor == nil and it.layer.kind == "tiled") then
						anchor = it.block
					end
				end
				if anchor ~= nil then
					local name = tab_name(s.session_id, w, anchor, cache)
					local here = s.session_id == st.sid
					items[#items + 1] = {
						id = w.window_id,
						title = name,
						subtitle = here and (s.label .. " (this session)") or s.label,
						detail = #blocks > 1 and (#blocks .. " panes") or nil,
						icon = "folder",
					}
					dests[w.window_id] = { sid = s.session_id, session_label = s.label, name = name, anchor = anchor.block_id }
				end
			end
		end
	end
	return items, dests
end

local function session_items(st)
	local items = {}
	for _, s in ipairs(st.sessions) do
		if s.session_id ~= st.sid then
			items[#items + 1] = { id = s.session_id, title = s.label, icon = "folder" }
		end
	end
	return items
end

-- "← left (side by side)", or with a pane's name, "← left of zsh · rex".
local function place_items(words, name)
	local items = {}
	for _, d in ipairs(DIRS) do
		items[#items + 1] = { id = d, title = ARROW[d] .. " " .. words[d] .. (name and (" " .. name) or "") }
	end
	return items
end

-- Records what a move does. A dry run only records; no_client makes the server calls
-- but records the client actions instead of queueing them.
local function runner(args)
	local ex = { did = {} }
	local dry, no_client = args.dry_run == true, args.no_client == true
	function ex.call(method, params)
		ex.did[#ex.did + 1] = { call = method, args = params }
		if dry then
			return { session_id = "<new session>", window_id = "<new window>", block_ids = { "<new block>" } }
		end
		return call(method, params)
	end
	function ex.queue(name, params)
		if dry or no_client then
			ex.did[#ex.did + 1] = { queue = name, args = params or {} }
		else
			rex.client.queue(name, params)
		end
	end
	function ex.result()
		if dry or no_client then
			return { did = ex.did }
		end
	end
	return ex
end

local function move_beside(ex, sid, block, anchor, dir)
	local s = SPLIT[dir]
	ex.call("session.move_block", {
		session_id = sid,
		block_id = block,
		anchor_block_id = anchor,
		direction = s.direction,
		side = s.side,
	})
end

-- The pane's tab, if the pane is alone in it, else a new tab holding only the pane.
-- Rex makes windows only with new blocks, so the pane moves in beside a placeholder
-- that then closes. The placeholder runs sleep, so even a failed close can't linger.
local function own_tab(ex, st)
	if st.count == 1 then
		return st.window.window_id
	end
	local w = ex.call("session.new_window", {
		session_id = st.sid,
		focus = false,
		layout = rex.layout.block{
			flavor = TERMINAL .. ".shell",
			options = { command = { "/bin/sleep", "60" }, shell = "none" },
		},
	})
	local placeholder = w.block_ids[1]
	local ok, err = pcall(ex.call, "session.move_block", { session_id = st.sid, block_id = st.block, anchor_block_id = placeholder })
	pcall(ex.call, "block.close", { session_id = st.sid, block_id = placeholder })
	if not ok then
		fail(err)
	end
	return w.window_id
end

rex.action{
	name = "pane_move_menu",
	title = "Move Pane…",
	description = "Re-split the focused pane beside another, swap it with a neighbour, or move it to another tab or session, a new tab or a new session.",
	category = "Panes",
	keywords = "move pane resplit swap tab session herdr",
	args = {
		block_id = "string?",
		choice = "string?",
		target = "string?",
		place = "string?",
		dry_run = "boolean?",
		no_client = "boolean?",
	},
	run = function(ctx, args)
		local sid, block = ctx.session_id, args.block_id or ctx.block_id
		if sid == nil or block == nil then
			return notice(args, "Move pane", "No pane has the keyboard.")
		end
		local st = snapshot(sid, block)
		local me = label_of(st, st.info)
		local ex = runner(args)
		local choice, shown = ask(args, "choice", { title = "Move pane · " .. me, placeholder = "Move this pane…", items = root_items(st) })
		if choice == nil then
			return shown
		end

		local dir = choice:match("^resplit:(%a+)$")
		if dir ~= nil then
			move_beside(ex, sid, block, st.siblings[1].block_id, dir)
			return ex.result()
		end
		dir = choice:match("^swap:(%a+)$")
		if dir ~= nil then
			ex.call("session.swap_blocks", { session_id = sid, block_id = block, other_block_id = neighbour(st, dir).block_id })
			return ex.result()
		end

		if choice == "resplit" then
			local items, names = {}, {}
			for _, b in ipairs(st.siblings) do
				names[b.block_id] = label_of(st, b)
				items[#items + 1] = { id = b.block_id, title = names[b.block_id], icon = "terminal" }
			end
			local anchor
			anchor, shown = ask(args, "target", { title = "Re-split " .. me .. " beside…", placeholder = "Filter panes", items = items })
			if anchor == nil then
				return shown
			end
			local place
			place, shown = ask(args, "place", { title = "Re-split " .. me, items = place_items(BESIDE, names[anchor]) })
			if place == nil then
				return shown
			end
			move_beside(ex, sid, block, anchor, place)
		elseif choice == "tab" then
			local items, dests = tab_items(st)
			if #items == 0 then
				return notice(args, "Move to another tab", "No other tabs.")
			end
			local target
			target, shown = ask(args, "target", { title = "Move " .. me .. " to…", placeholder = "Filter tabs or sessions", items = items })
			if target == nil then
				return shown
			end
			local dest = dests[target]
			local place
			place, shown = ask(args, "place", {
				title = "Into " .. dest.session_label .. " / " .. dest.name,
				items = place_items(WHERE),
			})
			if place == nil then
				return shown
			end
			if dest.sid ~= sid then
				local wid = own_tab(ex, st)
				ex.call("session.transfer_window", { session_id = sid, window_id = wid, to_session_id = dest.sid, focus = false })
			end
			move_beside(ex, dest.sid, block, dest.anchor, place)
			ex.queue("session.select", { session_id = dest.sid, window_id = target })
		elseif choice == "session" or choice == "tab_session" then
			local items = session_items(st)
			local target
			target, shown = ask(args, "target", { title = "Move " .. (choice == "session" and me or "this tab") .. " to…", placeholder = "Filter sessions", items = items })
			if target == nil then
				return shown
			end
			local wid = choice == "session" and own_tab(ex, st) or st.window.window_id
			ex.call("session.transfer_window", { session_id = sid, window_id = wid, to_session_id = target, focus = true })
			ex.queue("session.select", { session_id = target, window_id = wid })
		elseif choice == "new_session" then
			local created = ex.call("session.create", {})
			local ok, err = pcall(function()
				local wid = own_tab(ex, st)
				ex.call("session.transfer_window", { session_id = sid, window_id = wid, to_session_id = created.session_id, focus = true })
				ex.queue("session.select", { session_id = created.session_id, window_id = wid })
			end)
			if not ok then
				pcall(ex.call, "session.destroy", { session_id = created.session_id })
				fail(err)
			end
		elseif choice == "new_tab" then
			ex.queue("pane.move_to_new_tab")
		elseif choice == "tab_next_session" then
			ex.queue("client.tab.move_to_next_session")
		elseif choice == "tab_prev_session" then
			ex.queue("client.tab.move_to_previous_session")
		end
		return ex.result()
	end,
}

---------------------------------------------------------------------------------------
-- Session by number. The sidebar lists sessions in session.list order: new ones go at
-- the end, and dragging one in the sidebar moves it there with session.move.

rex.action{
	name = "session_goto",
	title = "Go to Session by Number",
	description = "Shows the Nth session in the sidebar. Past the last session it does nothing.",
	category = "Sessions",
	keywords = "session space switch number",
	args = { index = "integer", dry_run = "boolean?" },
	run = function(ctx, args)
		local list = call("session.list", {})
		local s = (list.sessions or {})[args.index]
		if s == nil then
			return
		end
		local select = { session_id = s.session_id }
		if args.dry_run then
			return { queue = { name = "session.select", args = select }, label = s.label }
		end
		rex.client.queue("session.select", select)
	end,
}
