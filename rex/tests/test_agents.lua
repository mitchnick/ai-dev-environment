-- Unit tests for modules/agents.lua: which agent a terminal runs, the order panes are
-- walked in, and stepping to the next or previous agent. Pure: no session is read or
-- changed.
--
--   rex do ~/Projects/ai-dev-environment/rex/tests/test_agents.lua
--
-- REX_AGENTS_MODULE picks the module file; the default is
-- ~/.config/rex/modules/agents.lua.

local path = os.getenv("REX_AGENTS_MODULE") or ((os.getenv("HOME") or "") .. "/.config/rex/modules/agents.lua")
local A = assert(loadfile(path))("test")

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

local function eq(actual, expected, label)
	if actual ~= expected then
		error(string.format("%s: expected %s, got %s", label, tostring(expected), tostring(actual)), 2)
	end
end

local function fg(fields)
	return { foreground = fields }
end

test("agent_kind reads what Rex reports for each agent", function()
	-- Claude Code's native build: the executable is named for its version.
	eq(A.agent_kind(fg({ name = "2.1.332", argv0 = "claude", path = "/x/versions/2.1.332" })), "claude", "native claude")
	eq(A.agent_kind(fg({ name = "2.1.332", argv0 = "/home/u/.local/bin/claude" })), "claude", "claude by path")
	-- An npm install runs under node, with the script named.
	eq(A.agent_kind(fg({ name = "node", argv0 = "node", script = "/opt/homebrew/bin/claude" })), "claude", "node claude")
	eq(A.agent_kind(fg({ name = "node", argv0 = "node", script = "/x/@openai/codex/bin/codex.js" })), "codex", "node codex.js")
	eq(A.agent_kind(fg({ name = "bun", argv0 = "bun", script = "/x/pi.mjs" })), "pi", "bun pi.mjs")
	-- Pi sets its process title, so argv0 is pi while name is node.
	eq(A.agent_kind(fg({ name = "node", argv0 = "pi", path = "/x/bin/node" })), "pi", "pi title")
	eq(A.agent_kind(fg({ name = "codex", argv0 = "/x/releases/0.169.0-abc/bin/codex" })), "codex", "managed codex")
	eq(A.agent_kind(fg({ name = "agy", argv0 = "/u/.local/bin/agy" })), "agy", "antigravity cli")
end)

test("agent_kind ignores shells, other programs and missing data", function()
	eq(A.agent_kind(fg({ name = "zsh", argv0 = "-zsh" })), nil, "login shell")
	eq(A.agent_kind(fg({ name = "node", argv0 = "npm run dev" })), nil, "npm")
	eq(A.agent_kind(fg({ name = "node", argv0 = "node", script = "/x/cli.js" })), nil, "other script")
	eq(A.agent_kind(fg({ name = "vim", argv0 = "vim", script = "pi.txt" })), nil, "not a script suffix")
	eq(A.agent_kind(fg({ name = "python3", script = "/x/.js" })), nil, "bare suffix")
	eq(A.agent_kind({}), nil, "no foreground")
	eq(A.agent_kind(nil), nil, "no process")
end)

local function leaf(id)
	return { block_id = id }
end

local function split(before, after)
	return { split = { direction = "horizontal", ratio = 0.5, before = before, after = after } }
end

local function block(id, creator)
	return { block_id = id, creator_name = creator or "com.superlogical.terminal" }
end

local function ids(panes)
	local out = {}
	for _, pane in ipairs(panes) do
		out[#out + 1] = pane.block_id
	end
	return table.concat(out, " ")
end

test("view_panes follows tabs, then the split tree, then floating layers", function()
	local view = {
		session_id = "s1",
		label = "work",
		windows = {
			{
				window_id = "w1",
				label = "One",
				layers = {
					{
						kind = "tiled",
						-- blocks is unordered; the tree says a | (b over c).
						blocks = { block("c"), block("a"), block("b"), block("web", "com.superlogical.browser") },
						layout = split(leaf("a"), split(leaf("b"), split(leaf("c"), leaf("web")))),
					},
					{ kind = "floating", blocks = { block("f") }, layout = leaf("f") },
				},
			},
			{ window_id = "w2", label = "Two", layers = { { blocks = { block("d") }, layout = leaf("d") } } },
		},
	}
	local panes = A.view_panes(view)
	eq(ids(panes), "a b c f d", "order")
	eq(panes[5].window_id, "w2", "window")
	eq(panes[5].session_id, "s1", "session")
	eq(panes[5].tab, "Two", "tab label")
	-- A second view appends.
	A.view_panes({ session_id = "s2", windows = { { window_id = "w3", layers = { { blocks = { block("e") } } } } } }, panes)
	eq(ids(panes), "a b c f d e", "appended, and a block missing from the tree still counts")
end)

local function panes_of(list)
	local out = {}
	for id in list:gmatch("%S+") do
		out[#out + 1] = { block_id = id }
	end
	return out
end

-- Agents are the panes whose id starts with an agent's name.
local function kind_by_id(pane)
	return pane.block_id:match("^(claude)") or pane.block_id:match("^(codex)") or pane.block_id:match("^(pi)")
end

test("step goes forward and back, wraps, and skips non-agents", function()
	local panes = panes_of("sh1 claude1 sh2 codex1 pi1 sh3")
	local function target(current, step)
		local i, kind = A.step(panes, current, step, kind_by_id)
		return i and (panes[i].block_id .. "/" .. kind) or "none"
	end
	eq(target("claude1", 1), "codex1/codex", "next")
	eq(target("codex1", 1), "pi1/pi", "next adjacent")
	eq(target("pi1", 1), "claude1/claude", "next wraps")
	eq(target("sh3", 1), "claude1/claude", "next from a shell wraps")
	eq(target("claude1", -1), "pi1/pi", "previous wraps")
	eq(target("sh2", -1), "claude1/claude", "previous from a shell")
	eq(target("gone", 1), "claude1/claude", "unknown current: first agent")
	eq(target("gone", -1), "pi1/pi", "unknown current going back: last agent")
end)

test("step never lands on the current pane and stops at the first match", function()
	local lone = panes_of("sh1 claude1 sh2")
	eq(A.step(lone, "claude1", 1, kind_by_id), nil, "only agent")
	eq(A.step(panes_of("sh1 sh2"), "sh1", 1, kind_by_id), nil, "no agents")
	eq(A.step({}, "x", 1, kind_by_id), nil, "no panes")
	local calls = {}
	local panes = panes_of("claude1 sh1 codex1 pi1")
	A.step(panes, "claude1", 1, function(pane)
		calls[#calls + 1] = pane.block_id
		return kind_by_id(pane)
	end)
	eq(table.concat(calls, " "), "sh1 codex1", "lazy")
end)

print(string.format("%d passed, %d failed", count.passed, count.failed))
if count.failed > 0 then
	rex.stop(1)
end
