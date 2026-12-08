-- Live tests for modules/servers.lua and modules/usage.lua in a real Rex session.
--
--   rex new rextest-servers --json
--   rex do -s <that session_id> ~/Projects/ai-dev-environment/rex/tests/test_servers_live.lua
--   rex kill <that session_id>
--
-- It refuses to run unless the session's label starts with "rextest". It never
-- reads the real server list: it writes its own to a temp folder and passes it
-- as `config` (HERDR_APP_SERVERS_CONFIG, which also lifts the CLI's agent speed
-- bump), with its own tmux socket and dummy `python3 -m http.server`s on free
-- ports. Every call is a dry run or carries its answers, so no prompt shows, no
-- client action is queued and the clipboard is left alone. It stops what it
-- started and closes the log tab it opened. The failed start takes ~25 seconds.
-- REX_SERVERS_MODULE and REX_USAGE_MODULE pick the module files.

local HOME = os.getenv("HOME") or ""
local SERVERS = os.getenv("REX_SERVERS_MODULE") or (HOME .. "/.config/rex/modules/servers.lua")
local USAGE = os.getenv("REX_USAGE_MODULE") or (HOME .. "/.config/rex/modules/usage.lua")
local CLI = HOME .. "/.local/bin/herdr-app-servers"
local SID = rex.session_id

local first_view = assert(rex.session.view{ session_id = SID })
local LABEL = tostring(first_view.label)
if not LABEL:match("^rextest") or LABEL:find("/", 1, true) then
	error("run this in a scratch session labelled rextest-*, not " .. LABEL, 0)
end

dofile(SERVERS)
dofile(USAGE)

-- Counts live in a table: Rex's Lua loses writes to an enclosing local made
-- after pcall has caught an error.
local count = { passed = 0, failed = 0 }

local function test(label, fn)
	local ok, err = pcall(fn)
	if ok then
		count.passed = count.passed + 1
		print("ok    " .. label)
	else
		count.failed = count.failed + 1
		print("FAIL  " .. label .. ": " .. tostring(err))
	end
end

local function eq(got, want, what)
	if got ~= want then
		error((what or "value") .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2)
	end
end

local function has(text, part, what)
	if not tostring(text or ""):find(part, 1, true) then
		error((what or "text") .. ": expected it to hold " .. part .. ", got " .. tostring(text), 2)
	end
end

local function trim(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function run(argv, opts)
	local r, err = rex.exec(argv, opts or {})
	if not r or not r.ok then
		error(table.concat(argv, " ") .. ": " .. tostring(err or (r.stderr ~= "" and r.stderr or r.stdout)), 2)
	end
	return r.stdout
end

local function write(path, text)
	local f = assert(io.open(path, "w"))
	f:write(text)
	f:close()
end

-- --- the fixture ----------------------------------------------------------------

local TMP = trim(run({ "/bin/sh", "-c", 'cd "$(/usr/bin/mktemp -d -t rextest-servers)" && pwd -P' }))
local CFG = TMP .. "/servers.json"
local SOCK = "rextest-" .. os.time()
local P = {}
do
	local free = run({ "python3", "-c", [[
import socket
socks = [socket.socket() for _ in range(5)]
for s in socks: s.bind(("127.0.0.1", 0))
print(" ".join(str(s.getsockname()[1]) for s in socks))
]] })
	local i = 0
	for port in free:gmatch("%d+") do
		i = i + 1
		P[({ "web", "broken", "api", "db", "preview" })[i]] = tonumber(port)
	end
end
run({ "/bin/mkdir", "-p", TMP .. "/web/tmp", TMP .. "/broken/tmp", TMP .. "/api/tmp", TMP .. "/elsewhere" })

local function serve(port)
	return "exec python3 -m http.server " .. port .. " --bind 127.0.0.1"
end

write(CFG, rex.json.encode({
	tmux_socket = SOCK,
	groups = { {
		key = LABEL, name = "Rextest",
		services = { { name = "db", port = P.db } },
		servers = {
			{ id = "web", name = "rt-web", dir = TMP .. "/web", start = serve(P.web), services = { { name = "web", port = P.web } } },
			{ id = "broken", name = "rt-broken", dir = TMP .. "/broken", start = "echo 'Error: boom, the thing is missing'; exit 3",
				services = { { name = "web", port = P.broken } } },
			{ id = "api", name = "rt-api", dir = TMP .. "/api", start = serve(P.api),
				services = { { name = "web", port = P.api, health = "/" }, { name = "preview", port = P.preview, optional = true } } },
		},
	} },
	remote = { { name = "rt-box", kind = "server", type = "box", monthly = 4.5, currency = "EUR",
		checks = { { name = "web", url = "http://127.0.0.1:" .. P.web .. "/" } } } },
}))

local WEB, BROKEN, API = LABEL .. "/web", LABEL .. "/broken", LABEL .. "/api"

local function servers(args)
	args.config = CFG
	return rex.invoke("servers", args)
end

local function status_row(key)
	local data = rex.json.decode(run({ CLI, "status", "--json" }, { env = { HERDR_APP_SERVERS_CONFIG = CFG } }))
	for _, g in ipairs(data.groups) do
		for _, r in ipairs(g.servers) do
			if r.key == key then
				return r
			end
		end
	end
end

local function wait_for(what, fn, seconds)
	local deadline = os.time() + seconds
	repeat
		local v = fn()
		if v then
			return v
		end
		rex.sleep(0.5)
	until os.time() > deadline
	error("gave up waiting for " .. what, 2)
end

local function by_id(result)
	assert(result and result.prompt, "expected a pick, got " .. tostring(rex.json.encode(result)))
	local by, ids, seen = {}, {}, {}
	for _, item in ipairs(result.prompt.items) do
		assert(not seen[item.id], "two items have the id " .. item.id)
		seen[item.id] = true
		by[item.id] = item
		table.insert(ids, item.id)
	end
	return by, ids
end

local opened = {}
local foreign = nil

local function body()
	test("first pick: a group row, each server's state and port, and Remote", function()
		local by, ids = by_id(servers{ dry_run = true })
		eq(ids[1], "group:" .. LABEL, "first row")
		eq(ids[2], "server:" .. WEB, "second row")
		eq(ids[#ids], "remote", "last row")
		eq(by["server:" .. WEB].detail, "○ down", "web's state")
		has(by["server:" .. WEB].subtitle, "Rextest · :" .. P.web, "web's subtitle")
		has(by["group:" .. LABEL].detail, "0/3 up", "group's count")
		has(by["group:" .. LABEL].subtitle, "db :" .. P.db, "group's services")
	end)

	test("a server that is off offers Start first, and no Stop or Open", function()
		local by, ids = by_id(servers{ dry_run = true, pick = "server:" .. WEB })
		eq(ids[1], "start", "first choice")
		assert(by.log and by.copy, "expected Follow log and Copy URL")
		assert(not by.stop and not by.open and not by.restart, "nothing to stop or open")
	end)

	test("Start returns at once and the server comes up", function()
		local t = os.time()
		local res = assert(servers{ pick = "server:" .. WEB, choice = "start" })
		assert(os.time() - t <= 3, "start took " .. (os.time() - t) .. "s")
		eq(res.started[1], WEB, "started")
		-- Up once its port answers; the row says so once the worker, which looks every 2s, has finished.
		wait_for("web to come up", function()
			local r = status_row(WEB)
			return r.state == "up" and not r.action
		end, 30)
		local by = by_id(servers{ dry_run = true })
		eq(by["server:" .. WEB].detail, "● up", "web's state")
	end)

	test("a server that is on offers Open first and Stop last", function()
		local by, ids = by_id(servers{ dry_run = true, pick = "server:" .. WEB })
		eq(ids[1], "open", "first choice")
		eq(ids[#ids], "stop", "last choice")
		assert(by.restart and by.log and by.copy, "expected Restart, Follow log and Copy URL")
	end)

	test("Open in browser queues client.url.open; Copy URL says what it would copy", function()
		local res = assert(servers{ dry_run = true, pick = "server:" .. WEB, choice = "open" })
		eq(res.queued[1].action, "client.url.open", "queued")
		eq(res.queued[1].args.url, "http://localhost:" .. P.web, "url")
		res = assert(servers{ dry_run = true, pick = "server:" .. WEB, choice = "copy" })
		eq(res.copy, "http://localhost:" .. P.web, "copy")
		res = assert(servers{ dry_run = true, pick = "server:" .. API, choice = "copy:preview" })
		eq(res.copy, "http://localhost:" .. P.preview, "copy preview")
	end)

	test("Follow log opens a tab in the session named like the group, then shows it again", function()
		local res = assert(servers{ dry_run = true, pick = "server:" .. WEB, choice = "log" })
		table.insert(opened, res.window_id)
		eq(res.existing, false, "existing")
		eq(res.session_id, SID, "session")
		eq(res.why, "named like its group", "why")
		eq(res.queued[1].action, "session.select", "queued")
		eq(res.queued[1].args.window_id, res.window_id, "queued window")
		local again = assert(servers{ dry_run = true, pick = "server:" .. WEB, choice = "log" })
		eq(again.existing, true, "existing")
		eq(again.window_id, res.window_id, "the same tab")
		local found = false
		for _, w in ipairs(assert(rex.session.view{ session_id = SID }).windows) do
			if w.window_id == res.window_id then
				eq(w.label, "rt-web log", "tab label")
				found = true
			end
		end
		assert(found, "the tab isn't in the session")
	end)

	test("a refused start fails the action with its reason", function()
		foreign = assert(rex.exec.start({ "python3", "-m", "http.server", tostring(P.api), "--bind", "127.0.0.1" },
			{ cwd = TMP .. "/elsewhere", stdout = false, stderr = false }))
		wait_for("the port to be taken", function()
			return status_row(API).state == "foreign"
		end, 10)
		local by = by_id(servers{ dry_run = true })
		eq(by["server:" .. API].detail, "✕ foreign", "api's state")
		has(by["server:" .. API].subtitle, "is in use by", "api's reason")
		local res, err = servers{ pick = "server:" .. API, choice = "start" }
		eq(res, nil, "result")
		has(err, "Can't start rt-api: port " .. P.api, "error")
		foreign:kill()
		foreign = nil
		wait_for("the port to be free", function()
			return status_row(API).state == "down"
		end, 10)
	end)

	test("a start that fails shows in its row, and heads the next list", function()
		run({ "/bin/mkdir", "-p", TMP .. "/state/rex" })
		write(TMP .. "/state/rex/seen.json", "{}")
		local res = assert(servers{ pick = "server:" .. BROKEN, choice = "start" })
		eq(res.started[1], BROKEN, "started")
		wait_for("broken to fail", function()
			local r = status_row(BROKEN)
			return r.last and r.last.ok == false and not r.action
		end, 45)
		local by, ids = by_id(servers{ dry_run = true })
		eq(ids[1], "notice:" .. BROKEN, "first row")
		has(by["notice:" .. BROKEN].title, "rt-broken: start failed", "notice")
		eq(by["server:" .. BROKEN].detail, "✕ start failed", "broken's state")
		has(by["server:" .. BROKEN].subtitle, "boom, the thing is missing", "broken's reason")
		local step, sids = by_id(servers{ dry_run = true, pick = "notice:" .. BROKEN })
		eq(sids[1], "info", "first choice")
		has(step.info.title, "boom", "info")
		eq(sids[2], "start", "second choice")
	end)

	test("a group offers Start all for the off ones and asks before Stop all", function()
		local by = by_id(servers{ dry_run = true, pick = "group:" .. LABEL })
		has(by.start_all.subtitle, "rt-broken, rt-api", "start all")
		has(by.stop_all.subtitle, "the 1 that is on: rt-web", "stop all")
		assert(by.restart_all and by["copy:db"], "expected Restart all and Copy db URL")
		local ask, ids = by_id(servers{ dry_run = true, pick = "group:" .. LABEL, choice = "stop_all" })
		eq(ids[1], "yes", "confirm")
		eq(ask.yes.title, "Stop 1", "confirm title")
		eq(servers{ pick = "group:" .. LABEL, choice = "stop_all", confirm = false }, nil, "cancelled")
		eq(status_row(WEB).state, "up", "web still up")
	end)

	test("Remote shows the hosted servers and their cost, read only", function()
		local res = assert(servers{ dry_run = true, pick = "remote" })
		has(res.prompt.title, "€4.50/mo", "title")
		local by = by_id(res)
		has(by["remote:1"].title, "rt-box", "item")
		has(by["remote:1"].detail, "€4.50/mo", "cost")
	end)

	test("Stop all, confirmed, stops the running ones", function()
		local res = assert(servers{ pick = "group:" .. LABEL, choice = "stop_all", confirm = true })
		eq(res.started[1], WEB, "stopping")
		wait_for("web to stop", function()
			return status_row(WEB).state == "down"
		end, 40)
	end)

	test("usage: the signed-in subscription's three windows, then the others", function()
		local home = TMP .. "/home"
		run({ "/bin/mkdir", "-p", home .. "/.claude/usage-accounts", home .. "/.pi/agent" })
		local now = 1800000000
		local function at(ts)
			return os.date("!%Y-%m-%dT%H:%M:%SZ", ts)
		end
		write(home .. "/.claude/usage-accounts/.active", "me@example.com\n")
		write(home .. "/.claude/usage-accounts/.config.json", rex.json.encode({ names = { ["me@example.com"] = "work" } }))
		write(home .. "/.claude/usage-accounts/me@example.com.json", rex.json.encode({
			account = { fetched_at = at(now - 60) },
			five_hour = { utilization = 12, resets_at = at(now + 3600) },
			seven_day = { utilization = 54, resets_at = at(now + 86400) },
		}))
		write(home .. "/.claude/usage-accounts/old@example.org.json", rex.json.encode({
			account = { fetched_at = at(now - 3 * 86400) },
			seven_day = { utilization = 85, resets_at = at(now + 86400) },
		}))
		write(home .. "/.pi/agent/openai-usage-cache.json", rex.json.encode({ rate_limit = { primary_window = {
			used_percent = 20, reset_at = now + 86400, limit_window_seconds = 604800, reset_after_seconds = 86400 - 60 } } }))
		local res = assert(rex.invoke("usage", { dry_run = true, home = home, now = now }))
		local items = res.prompt.items
		eq(#items, 3, "rows")
		eq(items[1].title, "Claude · work (here)", "first title")
		eq(items[1].detail, "5h 12%  7d 54%!  fable —", "first detail")
		has(items[1].subtitle, "read 1m ago", "first subtitle")
		eq(items[2].detail, "7d 85%!!", "second detail")
		has(items[2].subtitle, "stale", "second subtitle")
		eq(items[3].title, "OpenAI", "third title")
	end)
end

local ok, err = pcall(body)
if not ok then
	count.failed = count.failed + 1
	print("FAIL  " .. tostring(err))
end

-- Clean up whatever happened above.
if foreign then
	foreign:kill()
end
for _, id in ipairs(opened) do
	rex.session.close_window{ session_id = SID, window_id = id }
end
rex.exec({ CLI, "stop", LABEL, "--wait", "--json" }, { env = { HERDR_APP_SERVERS_CONFIG = CFG }, timeout = 25 })
rex.exec({ "tmux", "-L", SOCK, "kill-server" })
-- tmux leaves its socket file behind.
local uid = trim((rex.exec({ "/usr/bin/id", "-u" }) or {}).stdout)
rex.exec({ "/bin/rm", "-f", (os.getenv("TMUX_TMPDIR") or "/tmp") .. "/tmux-" .. uid .. "/" .. SOCK })
-- The list's own background refreshes (status, remote) may still be writing to its state folder.
rex.sleep(4)
rex.exec({ "/bin/rm", "-rf", TMP })

print(string.format("\n%d passed, %d failed", count.passed, count.failed))
if count.failed > 0 then
	rex.stop(1)
end
