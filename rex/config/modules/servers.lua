-- servers: Herdr's Servers panel as a command palette flow (shift+cmd+j).
--
-- ~/.local/bin/herdr-app-servers (ai-dev-environment/herdr-app/bin) does all
-- the work; this only asks and clicks. The server list is private, in
-- ~/.config/herdr-app-servers/projects.json, so nothing here names a project.
--
--   First pick    every server by group, its state at the far end (up, error,
--                 busy, boot, down, foreign, or starting and stopping), its
--                 group, branch and port below, with a row per group for the
--                 group's actions and a Remote row. A start or stop that
--                 failed since the last look heads the list once.
--   A server      Start or Stop, Restart, Open in browser, Copy URL, Follow log.
--   A group       Start all, Stop all, Restart all. Stop and restart all ask again.
--   Remote        the hosted servers' state and monthly cost, read only.
--
-- Every click returns at once: the CLI leaves a detached worker for a start or
-- stop. A refusal (a port taken, a missing folder) fails the action with its
-- reason; a start that fails later shows in its row, and atop the next list.
--
-- A log opens as a "<name> log" tab running `herdr-app-servers log <key>
-- --follow`, in the session the list names (`space`), else the session named
-- like the server, then like its group, then the one with a terminal in or
-- above the server's folder, else this one. An open log tab is shown again.
--
-- Args, so it runs without a person (rex do ... --action servers):
--   pick      the first answer: server:<group/id>, group:<key> or remote
--             (notice:<group/id>, a failure atop the list, is its server)
--   choice    the second: start, stop, restart, open, copy, copy:<service>,
--             log, start_all, stop_all or restart_all
--   confirm   true answers Stop all's and Restart all's "are you sure"
--   dry_run   return the pick that would show, the client actions that would
--             be queued and the URL that would be copied, instead of doing so
--   config    another server list (HERDR_APP_SERVERS_CONFIG), for tests

local HOME = os.getenv("HOME") or ""
local CLI = HOME .. "/.local/bin/herdr-app-servers"
-- Rex's server runs programs with a bare PATH; the CLI's python3 and tmux are in Homebrew's.
local PATH = HOME .. "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local REMOTE_EVERY = 60 -- seconds between Fly asks, as the panel did while it showed
local WARM_EVERY = 15 -- seconds between background health refreshes

-- --- small helpers ------------------------------------------------------------

local function trim(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function expand(p)
	if p and p:sub(1, 2) == "~/" then
		return HOME .. p:sub(2)
	end
	return p
end

local function tilde(p)
	p = tostring(p or "")
	if HOME ~= "" and (p == HOME or p:sub(1, #HOME + 1) == HOME .. "/") then
		return "~" .. p:sub(#HOME + 1)
	end
	return p
end

-- Whether path is folder or inside it.
local function inside(path, folder)
	if not path or path == "" or not folder or folder == "" then
		return false
	end
	folder = folder:gsub("/+$", "")
	return folder ~= "" and (path == folder or path:sub(1, #folder + 1) == folder .. "/")
end

local function ago(epoch)
	if not epoch then
		return nil
	end
	local s = math.max(0, os.time() - math.floor(epoch))
	if s < 60 then
		return s .. "s"
	elseif s < 3600 then
		return math.floor(s / 60) .. "m"
	elseif s < 86400 then
		return math.floor(s / 3600) .. "h"
	end
	return math.floor(s / 86400) .. "d"
end

local SIGN = { USD = "$", EUR = "€", GBP = "£" }
local function money(amount, currency)
	local n = string.format("%.2f", tonumber(amount) or 0)
	local sign = SIGN[currency]
	return sign and (sign .. n) or (n .. " " .. tostring(currency))
end

local function totals(total)
	local keys, parts = {}, {}
	for k in pairs(total or {}) do
		table.insert(keys, k)
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		table.insert(parts, money(total[k], k))
	end
	return table.concat(parts, " + ")
end

-- Joins the non-empty values.
local function join(list, sep)
	local out = {}
	for i = 1, table.maxn(list) do
		local v = list[i]
		if v ~= nil and v ~= "" then
			table.insert(out, tostring(v))
		end
	end
	return table.concat(out, sep or " · ")
end

local function names(list)
	local out = {}
	for _, r in ipairs(list) do
		table.insert(out, r.name)
	end
	return table.concat(out, ", ")
end

local function read_file(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local text = f:read("*a")
	f:close()
	return text
end

local function read_json(path)
	local text = read_file(path)
	if not text or text == "" then
		return nil
	end
	local data = rex.json.decode(text)
	return type(data) == "table" and data or nil
end

local function write_file(path, text)
	local tmp = path .. ".tmp"
	local f = io.open(tmp, "w")
	if not f then
		return false
	end
	f:write(text)
	f:close()
	return os.rename(tmp, path)
end

-- This module's own state: what was last seen, and when Fly was last asked.
local function state_dir(args)
	if args.config then
		return (expand(args.config):gsub("/[^/]*$", "")) .. "/state/rex"
	end
	return HOME .. "/.local/state/rex-servers"
end

local function ensure_dir(dir)
	rex.exec({ "/bin/mkdir", "-p", dir }, { timeout = 5 })
end

-- --- the CLI -------------------------------------------------------------------

local function env_for(args)
	local env = { PATH = PATH }
	if args.config then
		env.HERDR_APP_SERVERS_CONFIG = expand(args.config)
	end
	return env
end

local function argv_for(list)
	local argv = { CLI }
	for _, a in ipairs(list) do
		table.insert(argv, a)
	end
	return argv
end

-- Its JSON answer, or nil and why.
local function cli(args, list, timeout)
	timeout = timeout or 20
	local r, err = rex.exec(argv_for(list), { env = env_for(args), timeout = timeout })
	if r == nil then
		return nil, "herdr-app-servers isn't installed in ~/.local/bin (" .. tostring(err) .. ")"
	end
	local data = rex.json.decode(r.stdout or "")
	if type(data) ~= "table" then
		local why = trim(r.stderr ~= "" and r.stderr or r.stdout)
		if r.timed_out then
			why = "no answer in " .. timeout .. "s"
		end
		return nil, "herdr-app-servers " .. list[1] .. ": " .. (why ~= "" and why or ("exit " .. tostring(r.code)))
	end
	if data.error then
		return nil, tostring(data.error)
	end
	return data
end

-- Runs the CLI past this action's end, at most once per `every` seconds (a
-- stamp file says when it last started), its answer to `out` if given.
local function background(args, list, name, every, out)
	local dir = state_dir(args)
	local stamp = dir .. "/" .. name .. ".started"
	local last = tonumber(trim(read_file(stamp)))
	if last and os.time() - last < every then
		return false
	end
	ensure_dir(dir)
	write_file(stamp, tostring(os.time()))
	local env = env_for(args)
	env.OUT = out or "/dev/null"
	local argv = { "/bin/sh", "-c", 'tmp="$OUT.$$"; [ "$OUT" = /dev/null ] && tmp=/dev/null; "$0" "$@" > "$tmp" 2>/dev/null; [ "$tmp" = /dev/null ] || mv -f "$tmp" "$OUT"', CLI }
	for _, a in ipairs(list) do
		table.insert(argv, a)
	end
	local h, err = rex.exec.start(argv, { env = env, detach = true, stdout = false, stderr = false })
	if not h then
		rex.log("warn", "servers: can't run herdr-app-servers " .. list[1] .. ": " .. tostring(err))
	end
	return h ~= nil
end

-- Every server, with health answers from the cache: one lsof, so the list
-- opens at once. A refresh in the background asks the health paths again
-- for the next look.
local function status_now(args)
	local data, err = cli(args, { "status", "--json", "--cached" })
	if data then
		background(args, { "status", "--json" }, "status", WARM_EVERY)
	end
	return data, err
end

-- A server by its key (group/id), and its group.
local function find_server(data, key)
	for _, g in ipairs(data and data.groups or {}) do
		for _, r in ipairs(g.servers or {}) do
			if r.key == key then
				return g, r
			end
		end
	end
end

local function find_group(data, key)
	for _, g in ipairs(data and data.groups or {}) do
		if g.key == key then
			return g
		end
	end
end

-- --- how a server reads ------------------------------------------------------------

local MARK = {
	up = "●", down = "○", error = "✕", foreign = "✕", busy = "◐", boot = "◐",
	queued = "◌", starting = "◌", stopping = "◌",
}

local function phase_of(r)
	return r.action and r.action.phase or nil
end

-- A start that didn't come up: it's down and the last start or restart failed.
local function failed(r)
	local l = r.last
	return not phase_of(r) and r.state == "down" and l and not l.ok and (l.verb == "start" or l.verb == "restart")
end

local function state_text(r)
	local phase = phase_of(r)
	if phase then
		return (MARK[phase] or "◌") .. " " .. phase
	elseif not r.exists then
		return "○ no folder"
	elseif failed(r) then
		return "✕ " .. r.last.verb .. " failed"
	end
	return (MARK[r.state] or "◐") .. " " .. tostring(r.state)
end

-- Why it is in an error, busy, foreign or down state, as the panel said under a row.
local function reason_of(r)
	if phase_of(r) or not r.reason then
		return nil
	end
	local s = r.state
	if s == "error" or s == "busy" or s == "foreign" or s == "down" then
		return r.reason
	end
end

-- A group's servers as a bar: up, then on the way, then broken, then off.
local function bar(g)
	local rank = function(r)
		local s = phase_of(r) or r.state
		if s == "up" then
			return 1
		elseif s == "down" then
			return failed(r) and 3 or 4
		elseif s == "error" or s == "foreign" then
			return 3
		end
		return 2
	end
	local marks, ranks = { "●", "◐", "✕", "○" }, {}
	for _, r in ipairs(g.servers or {}) do
		table.insert(ranks, rank(r))
	end
	table.sort(ranks)
	local out = {}
	for _, k in ipairs(ranks) do
		table.insert(out, marks[k])
	end
	return table.concat(out)
end

local function service_text(v)
	return v.name .. " :" .. tostring(v.port) .. " " .. (v.listening and (v.mine == false and "✕" or "●") or "○")
end

local function is_web(url)
	return type(url) == "string" and (url:match("^https?://") ~= nil)
end

local function server_item(g, r)
	local why = reason_of(r)
	return {
		id = "server:" .. r.key,
		title = r.name,
		subtitle = join({ g.name, r.branch, ":" .. tostring(r.port) }) .. (why and ("  ↳ " .. why) or ""),
		detail = state_text(r),
		icon = "server",
	}
end

local function group_item(g)
	local services = {}
	for _, v in ipairs(g.services or {}) do
		table.insert(services, service_text(v))
	end
	return {
		id = "group:" .. g.key,
		title = g.name .. ": all servers",
		subtitle = join({ "Start, stop or restart all", table.concat(services, "  ") }),
		detail = tostring(g.up) .. "/" .. tostring(g.total) .. " up " .. bar(g),
		icon = "folder",
	}
end

-- --- remote -------------------------------------------------------------------------

local function remote_cache(args)
	return state_dir(args) .. "/remote.json"
end

-- The last answer, and a fresh ask in the background when it's a minute old.
local function remote_now(args)
	local data = read_json(remote_cache(args))
	background(args, { "remote", "--json" }, "remote", REMOTE_EVERY, remote_cache(args))
	return data
end

local function no_remote(data)
	return data and data.error and tostring(data.error):find('no "remote" entries', 1, true) ~= nil
end

local function remote_item(data)
	if no_remote(data) then
		return nil
	end
	local item = { id = "remote", title = "Remote", icon = "globe" }
	if not data then
		item.subtitle = "Asking the hosted servers…"
	elseif data.error then
		item.detail = "✕ error"
		item.subtitle = tostring(data.error)
	else
		item.detail = tostring(data.up) .. "/" .. tostring(#(data.items or {})) .. " up"
		item.subtitle = join({ totals(data.total) .. "/mo", data.at and ("as of " .. ago(data.at) .. " ago") })
	end
	return item
end

local REMOTE_WORD = { up = "● up", down = "○ off", warn = "✕ check failing", unknown = "✕ can't tell" }

local function remote_row(x, i)
	local word = REMOTE_WORD[x.state]
	if x.state == "partial" then
		word = x.kind == "fly" and ("◐ " .. table.concat(x.running or {}, ", ") .. " only") or "◐ partly down"
	end
	local what = {}
	if x.kind == "server" then
		local p = (x.parts or {})[1]
		if p then
			table.insert(what, tostring(p.running) .. " × " .. tostring(p.label))
		end
		for _, c in ipairs(x.checks or {}) do
			table.insert(what, c.name .. (c.up and " ●" or (" ✕ " .. tostring(c.reason or "no answer"))))
		end
	else
		for _, p in ipairs(x.parts or {}) do
			if (p.running or 0) > 0 then
				table.insert(what, p.label .. " " .. tostring(p.running) .. (p.failing and " ✕" or ""))
			elseif (p.stopped or 0) > 0 then
				table.insert(what, p.label .. " stopped")
			end
		end
	end
	for _, e in ipairs(x.errors or {}) do
		table.insert(what, "↳ " .. e)
	end
	if x.missing and #x.missing > 0 then
		table.insert(what, "not on Fly: " .. table.concat(x.missing, ", "))
	end
	if x.stale then
		table.insert(what, "Fly didn't answer; from " .. ago(x.stale) .. " ago")
	end
	if x.since then
		table.insert(what, (x.state == "up" and "up" or "off") .. " for " .. ago(x.since))
	end
	table.insert(what, x.note)
	return {
		id = "remote:" .. i,
		title = x.name,
		subtitle = join(what),
		detail = join({ word, (x.approx and "≈" or "") .. money(x.cost, x.currency) .. "/mo" }, "  "),
		icon = x.kind == "fly" and "globe" or "server",
	}
end

-- --- the palette ------------------------------------------------------------------

-- The answer to a pick: the arg when given; with dry_run, nil and the pick.
local function ask(args, key, prompt)
	if args[key] ~= nil then
		return args[key]
	end
	if args.dry_run then
		return nil, { prompt = prompt, answer = key }
	end
	local answer, why, detail = rex.ui.pick(prompt)
	if answer == nil and why ~= "cancelled" then
		rex.log("warn", "servers: the palette didn't answer (" .. tostring(why) .. " " .. tostring(detail or "") .. ")")
	end
	return answer
end

-- Asks the client that ran the action to do one of its actions, after it returns.
local function queue(args, result, name, qargs)
	result.queued = result.queued or {}
	table.insert(result.queued, { action = name, args = qargs })
	if not args.dry_run then
		local ok, err = pcall(rex.client.queue, name, qargs)
		if not ok then
			rex.log("warn", "servers: " .. name .. ": " .. tostring(err))
			result.error = tostring(err)
		end
	end
	return result
end

local function copy(args, url)
	if args.dry_run then
		return { copy = url }
	end
	local r, err = rex.exec({ "/usr/bin/pbcopy" }, { stdin = url, timeout = 5 })
	if not r or not r.ok then
		error("Can't copy " .. url .. ": " .. tostring(err or trim(r.stderr)), 0)
	end
	return { copied = url }
end

-- A start, stop or restart. The CLI answers at once and leaves a worker.
local function act(args, data, verb, target, label)
	local out, err = cli(args, { verb, target, "--json" }, 25)
	if not out then
		error("Can't " .. verb .. " " .. label .. ": " .. tostring(err), 0)
	end
	local result = { verb = verb, target = target, started = out.started or {}, skipped = out.skipped or {}, refused = out.refused or {} }
	local problems = {}
	for _, x in ipairs(result.refused) do
		local _, r = find_server(data, x.key)
		table.insert(problems, "Can't " .. verb .. " " .. (r and r.name or x.key) .. ": " .. tostring(x.why))
	end
	if #problems > 0 then
		local text = table.concat(problems, "; ")
		rex.log("warn", "servers: " .. text)
		if #result.started == 0 then
			error(text, 0)
		end
		result.problems = problems
	elseif #result.started == 0 then
		local why = #result.skipped == 1 and result.skipped[1].why or ("nothing to " .. verb)
		result.note = label .. ": " .. tostring(why)
		rex.log("info", "servers: " .. result.note)
	end
	return result
end

-- --- follow a log ---------------------------------------------------------------------

local function sessions()
	local list = rex.call("session.list")
	local out = {}
	for _, s in ipairs(list and list.sessions or {}) do
		local view = rex.session.view{ session_id = s.session_id }
		table.insert(out, { id = s.session_id, label = s.label or "", view = view or {} })
	end
	return out
end

local function each_terminal(s, fn)
	for _, w in ipairs(s.view.windows or {}) do
		for _, layer in ipairs(w.layers or {}) do
			for _, b in ipairs(layer.blocks or {}) do
				if b.creator_name == TERMINAL and b.block_id then
					fn(b)
				end
			end
		end
	end
end

-- Where a terminal's program is: the foreground process's folder.
local function terminal_dir(s, b)
	local p = rex.call("block.method", { session_id = s.id, block_id = b.block_id, method = "process" })
	if not p then
		return nil
	end
	return (p.foreground and p.foreground.cwd) or (p.child and p.child.cwd)
end

-- The session a server's log opens in, and why.
local function session_for(ctx, data, g, r, all)
	local wants = {}
	for _, w in ipairs({ { r.space, "its list names it" }, { g.space, "its list names it" }, { r.name, "named like it" },
		{ r.id, "named like it" }, { g.key, "named like its group" }, { g.name, "named like its group" } }) do
		if w[1] and w[1] ~= "" then
			table.insert(wants, w)
		end
	end
	for _, w in ipairs(wants) do
		for _, s in ipairs(all) do
			if s.label:lower() == tostring(w[1]):lower() then
				return s, w[2]
			end
		end
	end
	-- A terminal in the server's folder, else the deepest one above it (not ~).
	local home = data.home or HOME
	local best, score = nil, nil
	for _, s in ipairs(all) do
		each_terminal(s, function(b)
			local dir = terminal_dir(s, b)
			if dir and dir ~= home and dir ~= "/" then
				local n = inside(dir, r.dir) and 100000 + #dir or inside(r.dir, dir) and #dir or nil
				if n and (not score or n > score) then
					best, score = s, n
				end
			end
		end)
	end
	if best then
		return best, "a terminal there is in its folder"
	end
	for _, s in ipairs(all) do
		if s.id == ctx.session_id then
			return s, "the session it was asked from"
		end
	end
	return nil, "the session it was asked from"
end

-- One log tab per server: shown again when it's there. `log --follow` moves to
-- the next log after a restart, so an old tab never tails yesterday's file.
local function follow(ctx, args, data, g, r)
	local name = r.name .. " log"
	local all = sessions()
	local target, why = session_for(ctx, data, g, r, all)
	-- Its tab may be anywhere: the target session first, then the others.
	local order = {}
	if target then
		table.insert(order, target)
	end
	for _, s in ipairs(all) do
		if s ~= target then
			table.insert(order, s)
		end
	end
	for _, s in ipairs(order) do
		for _, w in ipairs(s.view.windows or {}) do
			if w.label == name then
				rex.session.focus_window{ session_id = s.id, window_id = w.window_id }
				local result = { tab = name, session = s.label, session_id = s.id, window_id = w.window_id, existing = true }
				return queue(args, result, "session.select", { session_id = s.id, window_id = w.window_id })
			end
		end
	end
	local sid = target and target.id or ctx.session_id
	if not sid then
		error("Can't open " .. name .. ": no session to open it in", 0)
	end
	local command = { CLI, "log", r.key, "--follow" }
	if args.config then
		command = { "/usr/bin/env", "HERDR_APP_SERVERS_CONFIG=" .. expand(args.config), CLI, "log", r.key, "--follow" }
	end
	local w, err = rex.session.new_window{
		session_id = sid,
		window_label = name,
		layout = rex.layout.block{ flavor = SHELL, options = { command = command, cwd = r.dir } },
	}
	if not w then
		error("Can't open " .. name .. ": " .. tostring(err), 0)
	end
	local result = { tab = name, session = target and target.label, session_id = sid, window_id = w.window_id, existing = false, why = why }
	return queue(args, result, "session.select", { session_id = sid, window_id = w.window_id })
end

-- --- the steps ----------------------------------------------------------------------

-- A start or stop that failed or came up with an error since the last look:
-- each heads the list once, as the panel's toast did. The first look only learns.
local function notices(args, data)
	local path = state_dir(args) .. "/seen.json"
	local seen = read_json(path)
	local now, items = {}, {}
	for _, g in ipairs(data.groups or {}) do
		for _, r in ipairs(g.servers or {}) do
			local l = r.last
			if l and l.finished then
				now[r.key] = l.finished
				if seen and l.finished > (tonumber(seen[r.key]) or 0) and l.level ~= "success" then
					table.insert(items, {
						id = "notice:" .. r.key,
						title = r.name .. ": " .. tostring(l.verb) .. (l.ok and " came up with an error" or " failed"),
						subtitle = l.message,
						detail = "✕ " .. ago(l.finished) .. " ago",
						icon = "server",
					})
				end
			end
		end
	end
	if not args.dry_run then
		ensure_dir(state_dir(args))
		write_file(path, rex.json.encode(now) or "{}")
	end
	return items
end

local function first_pick(args)
	local data, err = status_now(args)
	local items = {}
	if data then
		for _, item in ipairs(notices(args, data)) do
			table.insert(items, item)
		end
		for _, g in ipairs(data.groups or {}) do
			table.insert(items, group_item(g))
			for _, r in ipairs(g.servers or {}) do
				table.insert(items, server_item(g, r))
			end
		end
	else
		table.insert(items, { id = "error", title = "Can't read the server list", subtitle = err })
	end
	local remote = remote_item(remote_now(args))
	if remote then
		table.insert(items, remote)
	end
	local count = data and (tostring(data.up) .. " of " .. tostring(data.total) .. " up") or "Servers"
	return data, { title = "Servers", placeholder = count .. ". Filter servers", items = items }
end

local function server_step(ctx, args, key)
	-- Asked fresh: health and all, for just this one.
	local data, err = cli(args, { "status", "--json", key:sub(8) })
	if not data then
		error("Can't read " .. key:sub(8) .. ": " .. tostring(err), 0)
	end
	local g, r = find_server(data, key:sub(8))
	if not r then
		error("No server " .. key:sub(8) .. " in the list", 0)
	end
	local phase, items = phase_of(r), {}
	-- Why it's in trouble, or a last start or stop that went wrong. Choosing it does nothing.
	local why, l = reason_of(r), r.last
	local bad = l and l.message and not l.ok or (l and l.level == "warning")
	if why or bad then
		local last = l and l.message and join({ "Last " .. tostring(l.verb) .. (l.message ~= why and (": " .. l.message) or ""),
			l.finished and (ago(l.finished) .. " ago") })
		table.insert(items, { id = "info", title = "↳ " .. (why or l.message), subtitle = last, icon = "clock" })
	end
	-- The palette highlights the first row, so what can't hurt comes first and Stop last.
	local web = r.on and is_web(r.url)
	if not phase and not r.on and r.exists then
		table.insert(items, { id = "start", title = "Start", subtitle = r.key, icon = "server" })
	end
	if web then
		table.insert(items, { id = "open", title = "Open in browser", subtitle = r.url, icon = "globe" })
	end
	if r.exists then
		table.insert(items, { id = "log", title = "Follow log", subtitle = "A \"" .. r.name .. " log\" tab: herdr-app-servers log " .. r.key .. " --follow", icon = "document" })
	end
	table.insert(items, { id = "copy", title = "Copy URL", subtitle = r.url, icon = "link" })
	if #(r.services or {}) > 1 then
		for _, v in ipairs(r.services) do
			if v.url ~= r.url then
				table.insert(items, { id = "copy:" .. v.name, title = "Copy " .. v.name .. " URL", subtitle = v.url, detail = service_text(v), icon = "link" })
			end
		end
	end
	if r.on and not phase then
		table.insert(items, { id = "restart", title = "Restart", subtitle = r.key, icon = "server" })
	end
	-- A start on its way can be stopped; a stop on its way can only be waited for.
	if phase ~= "stopping" and (phase or r.on) then
		table.insert(items, { id = "stop", title = "Stop", subtitle = r.key, icon = "server" })
	end
	local since = (not phase and r.since) and (" for " .. ago(r.since)) or ""
	local prompt = {
		title = r.name .. ": " .. state_text(r) .. since,
		placeholder = join({ tilde(r.dir), r.branch }),
		items = items,
	}
	local choice, shown = ask(args, "choice", prompt)
	if choice == nil then
		return shown
	end
	if choice == "start" or choice == "stop" or choice == "restart" then
		return act(args, data, choice, r.key, r.name)
	elseif choice == "open" then
		if not is_web(r.url) then
			error(r.name .. " has no web address to open", 0)
		end
		return queue(args, { url = r.url }, "client.url.open", { url = r.url })
	elseif choice == "copy" then
		return copy(args, r.url)
	elseif choice:sub(1, 5) == "copy:" then
		for _, v in ipairs(r.services or {}) do
			if v.name == choice:sub(6) then
				return copy(args, v.url)
			end
		end
		error(r.name .. " has no service " .. choice:sub(6), 0)
	elseif choice == "log" then
		return follow(ctx, args, data, g, r)
	elseif choice == "info" then
		return nil
	end
	error("No choice " .. tostring(choice) .. " for a server", 0)
end

local GROUP_VERB = { start_all = "start", stop_all = "stop", restart_all = "restart" }

local function group_step(args, key, data)
	local g = find_group(data, key:sub(7))
	if not g then
		data = cli(args, { "status", "--json", "--cached" })
		g = find_group(data, key:sub(7))
	end
	if not g then
		error("No group " .. key:sub(7) .. " in the list", 0)
	end
	-- Start the ones that are off; stop or restart the ones that are on.
	local off, running = {}, {}
	for _, r in ipairs(g.servers or {}) do
		if not phase_of(r) then
			if r.on then
				table.insert(running, r)
			elseif r.exists then
				table.insert(off, r)
			end
		end
	end
	local items, plural = {}, function(n)
		return n == 1 and "the 1 that is" or ("the " .. n .. " that are")
	end
	if #off > 0 then
		table.insert(items, { id = "start_all", title = "Start all", subtitle = plural(#off) .. " off: " .. names(off), detail = tostring(#off), icon = "server" })
	end
	if #running > 0 then
		table.insert(items, { id = "stop_all", title = "Stop all", subtitle = plural(#running) .. " on: " .. names(running), detail = tostring(#running), icon = "server" })
		table.insert(items, { id = "restart_all", title = "Restart all", subtitle = plural(#running) .. " on: " .. names(running), detail = tostring(#running), icon = "server" })
	end
	for _, v in ipairs(g.services or {}) do
		table.insert(items, { id = "copy:" .. v.name, title = "Copy " .. v.name .. " URL", subtitle = v.url, detail = service_text(v), icon = "link" })
	end
	if #items == 0 then
		table.insert(items, { id = "info", title = "Nothing to start or stop", subtitle = "Every server in " .. g.name .. " is busy or has no folder" })
	end
	local prompt = {
		title = g.name .. ": " .. tostring(g.up) .. "/" .. tostring(g.total) .. " up " .. bar(g),
		placeholder = "All of " .. g.name .. "'s servers",
		items = items,
	}
	local choice, shown = ask(args, "choice", prompt)
	if choice == nil then
		return shown
	end
	if choice:sub(1, 5) == "copy:" then
		for _, v in ipairs(g.services or {}) do
			if v.name == choice:sub(6) then
				return copy(args, v.url)
			end
		end
		error(g.name .. " has no service " .. choice:sub(6), 0)
	elseif choice == "info" then
		return nil
	end
	local verb = GROUP_VERB[choice]
	if not verb then
		error("No choice " .. tostring(choice) .. " for a group", 0)
	end
	local list = verb == "start" and off or running
	if verb ~= "start" then
		-- Herdr's armed button: "Stop 5?"
		local word = verb == "stop" and "Stop" or "Restart"
		local yes, asked = ask(args, "confirm", {
			title = word .. " " .. #list .. " in " .. g.name .. "?",
			items = {
				{ id = "yes", title = word .. " " .. #list, subtitle = names(list), icon = "server" },
				{ id = "no", title = "Cancel" },
			},
		})
		if yes == nil then
			return asked
		end
		if yes ~= true and yes ~= "yes" then
			return nil
		end
	end
	return act(args, data, verb, g.key .. "/all", g.name)
end

local function remote_step(args)
	local data = read_json(remote_cache(args))
	if not data then
		-- Never asked yet: ask now, which takes a few seconds.
		local fresh, err = cli(args, { "remote", "--json" }, 25)
		data = fresh or { error = err }
		if fresh then
			ensure_dir(state_dir(args))
			write_file(remote_cache(args), rex.json.encode(fresh) or "")
		end
	end
	if no_remote(data) then
		error("The server list has no \"remote\" entries", 0)
	end
	local items = {}
	if data.error then
		table.insert(items, { id = "error", title = "Can't ask the hosted servers", subtitle = tostring(data.error) })
	end
	for i, x in ipairs(data.items or {}) do
		table.insert(items, remote_row(x, i))
	end
	local prompt = {
		title = "Remote: " .. (data.total and (totals(data.total) .. "/mo") or "hosted servers"),
		placeholder = join({ data.up and (tostring(data.up) .. "/" .. tostring(#(data.items or {})) .. " up"),
			data.at and ("as of " .. ago(data.at) .. " ago"), "Fly list prices, read only" }),
		items = items,
	}
	local _, shown = ask(args, "choice", prompt)
	return shown
end

rex.action{
	name = "servers",
	title = "Servers: Start, Stop and Follow Dev Servers",
	description = "Every local dev server by group, with Start, Stop, Restart, Open, Copy URL and Follow log, and the hosted servers' cost.",
	keywords = "dev servers rails start stop restart log port remote fly herdr",
	args = { pick = "string?", choice = "string?", confirm = "any?", dry_run = "boolean?", config = "string?" },
	run = function(ctx, args)
		local data, prompt = nil, nil
		local pick = args.pick
		if pick == nil then
			data, prompt = first_pick(args)
			local shown
			pick, shown = ask(args, "pick", prompt)
			if pick == nil then
				return shown
			end
		end
		if pick:sub(1, 7) == "notice:" then
			pick = "server:" .. pick:sub(8)
		end
		if pick:sub(1, 7) == "server:" then
			return server_step(ctx, args, pick)
		elseif pick:sub(1, 6) == "group:" then
			return group_step(args, pick, data or cli(args, { "status", "--json", "--cached" }))
		elseif pick == "remote" or pick:sub(1, 7) == "remote:" then
			return remote_step(args)
		elseif pick == "error" then
			return nil
		end
		error("No server, group or remote called " .. tostring(pick), 0)
	end,
}
