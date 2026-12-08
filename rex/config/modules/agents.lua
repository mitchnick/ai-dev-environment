-- Agents: cycle reasoning effort, step between agent panes, and resume Pi.
--
--   effort_cycle    Shift+Cmd+E          advance the focused agent's reasoning effort a level
--   agent_next      Alt+Shift+Cmd+Down   focus the next pane running claude, codex, pi or agy
--   agent_previous  Alt+Shift+Cmd+Up     focus the previous one
-- init.lua binds the keys once this module loads.
--
-- effort_cycle ports Herdr's effort-cycle mod (herdr-app/home/mods/effort-cycle). It
-- starts ~/.local/bin/rex-cycle-effort (ai-dev-environment/rex/bin) detached, with the
-- focused block and its session, so a slow Claude picker never holds the action open.
-- The router sends Codex and Pi their own key and hands Claude to
-- claude-cycle-effort-rex, which steps Claude Code's model picker. Their output goes
-- to $TMPDIR/rex-cycle-effort.log.
--
-- agent_next and agent_previous port Herdr's agent.next and agent.prev. They walk every
-- terminal in sidebar order (session.list), then tab order, then each tab's split tree
-- (left or top first, floating layers after), and wrap around. A pane in another
-- session is shown with the client action session.select.
--
-- Every action takes block_id, and session_id, to aim it at a pane other than the
-- focused one. dry_run=true returns what it would do and changes nothing:
--   rex do ~/.config/rex/modules/agents.lua --action agent_next block_id=BLOCK dry_run=true
--
-- The pure functions are returned in the module table when the chunk is called with
-- an argument, for rex/tests/test_agents.lua.

local M = {}

local TERMINAL = "com.superlogical.terminal"
local HOME = os.getenv("HOME") or ""
local ROUTER = HOME .. "/.local/bin/rex-cycle-effort"
local AGENTS = { claude = true, codex = true, pi = true, agy = true }
-- An agent run by an interpreter shows up as its script, as in node .../codex.js.
local SCRIPT_SUFFIXES = { ".js", ".mjs", ".cjs", ".ts" }

-- Pi reports `pi --session <uuid>` through the Program Resume Protocol (OSC 7577)
-- from 1.6.1 on. Newer Rex servers ship this rule; this one ships only claude, codex
-- and opencode. A rule set in full is kept over a built-in one with the same name.
-- No flags, as upstream: a Pi started with --tools or another restriction reports it,
-- and then isn't resumed rather than coming back without it.
rex.set("resume.trust.pi", { command = { "pi", "--session", rex.match.uuid } })

local function fail(message)
	error(message, 0)
end

local function basename(path)
	local trimmed = tostring(path):gsub("/+$", "")
	return trimmed:match("[^/]*$")
end

---------------------------------------------------------------------------------------
-- Which agent a terminal runs. Rex never returns argv past argv0, so this reads the
-- names it does give: script (for an interpreter), argv0, name, invoked_path. Claude
-- Code's executable is named for its version; its argv0 is claude.

function M.agent_kind(process)
	local fg = type(process) == "table" and process.foreground
	if type(fg) ~= "table" then
		return nil
	end
	for _, key in ipairs({ "script", "argv0", "name", "invoked_path" }) do
		local value = fg[key]
		if type(value) == "string" and value ~= "" then
			local name = (basename(value):gsub("^%-+", ""))
			if AGENTS[name] then
				return name
			end
			for _, suffix in ipairs(SCRIPT_SUFFIXES) do
				local stem = name:sub(1, #name - #suffix)
				if #name > #suffix and name:sub(-#suffix) == suffix and AGENTS[stem] then
					return stem
				end
			end
		end
	end
	return nil
end

---------------------------------------------------------------------------------------
-- Pane order. session.view gives a layer's split tree: a leaf has block_id, a split has
-- split.before (left or top) and split.after.

local function walk(node, out)
	if type(node) ~= "table" then
		return
	end
	if node.block_id then
		out[#out + 1] = node.block_id
	elseif type(node.split) == "table" then
		walk(node.split.before, out)
		walk(node.split.after, out)
	end
end

-- Appends one session view's terminals to `out`, in order: tabs, each tab's layers,
-- each layer's split tree. A block the tree doesn't reach goes last in its layer.
function M.view_panes(view, out)
	out = out or {}
	for _, window in ipairs(view.windows or {}) do
		for _, layer in ipairs(window.layers or {}) do
			local terminal, order, seen = {}, {}, {}
			for _, block in ipairs(layer.blocks or {}) do
				if block.creator_name == TERMINAL then
					terminal[block.block_id] = true
				end
			end
			walk(layer.layout, order)
			for _, block in ipairs(layer.blocks or {}) do
				order[#order + 1] = block.block_id
			end
			for _, id in ipairs(order) do
				if terminal[id] and not seen[id] then
					seen[id] = true
					out[#out + 1] = {
						session_id = view.session_id,
						window_id = window.window_id,
						block_id = id,
						session = view.label,
						tab = window.label,
					}
				end
			end
		end
	end
	return out
end

-- The index of the next (step 1) or previous (step -1) pane after `current` that
-- kind_of(pane) names an agent, wrapping around, and the agent. `current` itself is
-- never the answer. When `current` isn't listed, the walk starts before the first pane
-- (going forward) or after the last (going back). kind_of is only called until a match.
function M.step(panes, current, step, kind_of)
	local n = #panes
	local index
	for i, pane in ipairs(panes) do
		if pane.block_id == current then
			index = i
			break
		end
	end
	local from = index or (step > 0 and 0 or n + 1)
	local tries = index and n - 1 or n
	for offset = 1, tries do
		local i = (from - 1 + step * offset) % n + 1
		local kind = kind_of(panes[i])
		if kind then
			return i, kind
		end
	end
	return nil
end

---------------------------------------------------------------------------------------
-- Reading the server.

-- Every session's view, in sidebar order: session.list order, which the sidebar shows
-- and dragging a session changes (session.move).
local function views()
	local list, err = rex.call("session.list", {})
	if list == nil then
		fail("session.list: " .. tostring(err))
	end
	local out, attached = {}, false
	for _, s in ipairs(list.sessions or {}) do
		local view, verr = rex.session.view({ session_id = s.session_id })
		-- A script (rex do) reaches only its own session until it attaches to all.
		if view == nil and not attached and tostring(verr):find("not attached", 1, true) then
			attached = true
			rex.call("session.attach_all", { event_scope = "session" })
			view = rex.session.view({ session_id = s.session_id })
		end
		if view then
			view.session_id = view.session_id or s.session_id
			view.label = view.label or s.label
			out[#out + 1] = view
		end
	end
	return out
end

local function all_panes()
	local panes = {}
	for _, view in ipairs(views()) do
		M.view_panes(view, panes)
	end
	return panes
end

local function find(panes, block_id)
	for _, pane in ipairs(panes) do
		if pane.block_id == block_id then
			return pane
		end
	end
	return nil
end

local function kind_of(pane)
	local process = rex.block.call(TERMINAL, "process", {
		session_id = pane.session_id,
		block_id = pane.block_id,
	})
	return M.agent_kind(process)
end

---------------------------------------------------------------------------------------
-- effort_cycle

rex.action{
	name = "effort_cycle",
	title = "Cycle Reasoning Effort",
	description = "Advance the focused agent's reasoning effort one level: Claude Code and Antigravity through their pickers, Codex and Pi with their own key.",
	category = "Agents",
	keywords = "effort thinking reasoning level claude codex pi agy antigravity",
	args = { block_id = "string?", session_id = "string?", dry_run = "boolean?" },
	run = function(ctx, args)
		local block_id = args.block_id or ctx.block_id
		if block_id == nil then
			fail("No pane has focus.")
		end
		local session_id = args.session_id
		if session_id == nil and args.block_id ~= nil then
			local pane = find(all_panes(), block_id)
			session_id = pane and pane.session_id
		end
		session_id = session_id or ctx.session_id
		local argv = { ROUTER, "--block", block_id }
		if session_id then
			argv[#argv + 1] = "--session"
			argv[#argv + 1] = session_id
		end
		if args.dry_run then
			argv[#argv + 1] = "--dry-run"
			local r, err = rex.exec(argv, { timeout = 10 })
			if r == nil then
				fail(tostring(err))
			end
			if not r.ok then
				fail(r.stderr ~= "" and r.stderr or ("rex-cycle-effort exited " .. tostring(r.code)))
			end
			return rex.json.decode(r.stdout)
		end
		-- The router waits on Claude's picker for a few seconds, and the Claude adapter
		-- must finish its own cleanup, so it outlives the action.
		local h, err = rex.exec.start({
			"/bin/sh", "-c", 'exec "$0" "$@" >>"${TMPDIR:-/tmp}/rex-cycle-effort.log" 2>&1 </dev/null',
			unpack(argv),
		}, { detach = true, stdout = false, stderr = false })
		if h == nil then
			fail(tostring(err))
		end
	end,
}

---------------------------------------------------------------------------------------
-- agent_next, agent_previous

local AGENT_ARGS = { block_id = "string?", session_id = "string?", dry_run = "boolean?" }

local function agent_step(ctx, args, step)
	local current = args.block_id or ctx.block_id
	local panes = all_panes()
	local i, kind = M.step(panes, current, step, kind_of)
	if i == nil then
		return nil
	end
	local target = panes[i]
	local here = find(panes, current)
	local here_session = here and here.session_id or args.session_id or ctx.session_id
	local result = {
		block_id = target.block_id,
		window_id = target.window_id,
		session_id = target.session_id,
		session = target.session,
		tab = target.tab,
		kind = kind,
	}
	local show
	if target.session_id ~= here_session then
		show = { session_id = target.session_id, window_id = target.window_id }
		result.queue = { name = "session.select", args = show }
	end
	if args.dry_run then
		return result
	end
	-- Focus first: it makes the block's tab that session's active one, which
	-- session.select then shows.
	local _, err = rex.session.focus_block({ session_id = target.session_id, block_id = target.block_id })
	if err ~= nil then
		fail(tostring(err))
	end
	if show then
		rex.client.queue("session.select", show)
	end
	return result
end

rex.action{
	name = "agent_next",
	title = "Next Agent",
	description = "Focus the next pane running Claude Code, Codex, Pi or Antigravity, across tabs and sessions in sidebar order.",
	category = "Agents",
	keywords = "agent next pane claude codex pi agy antigravity focus",
	args = AGENT_ARGS,
	run = function(ctx, args)
		return agent_step(ctx, args, 1)
	end,
}

rex.action{
	name = "agent_previous",
	title = "Previous Agent",
	description = "Focus the previous pane running Claude Code, Codex, Pi or Antigravity, across tabs and sessions in sidebar order.",
	category = "Agents",
	keywords = "agent previous prev pane claude codex pi agy antigravity focus",
	args = AGENT_ARGS,
	run = function(ctx, args)
		return agent_step(ctx, args, -1)
	end,
}

-- require and the tests pass an argument and get the pure functions.
-- `rex do agents.lua --action ...` passes none and prints the chunk's return
-- value, which can't hold functions.
if select("#", ...) > 0 then
	return M
end
