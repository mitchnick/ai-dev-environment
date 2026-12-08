-- usage: Claude and OpenAI subscription usage in the command palette, as
-- Herdr's sidebar Usage block showed it.
--
-- ~/.local/bin/rex-usage (ai-dev-environment/rex/bin) holds the rules and reads
-- the files herdr-usage keeps; this only shows its rows. The subscription
-- signed in here has its 5h, 7d and Fable windows; every other one, and OpenAI,
-- its 7d window. ! marks 50% or more, !! 80% or more. Subtitles say when each
-- window resets and how old the reading is (stale past ten minutes).
--
-- Account names never appear here: they come from the private
-- ~/.claude/usage-accounts/.config.json, through rex-usage.
--
-- Args, for running without a person (rex do ... --action usage):
--   dry_run  return the pick instead of showing it
--   home     read another home's files (tests)
--   now      the time to show them at, in epoch seconds (tests)

local HOME = os.getenv("HOME") or ""
local CLI = HOME .. "/.local/bin/rex-usage"
-- Rex's server runs programs with a bare PATH.
local PATH = HOME .. "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

local function readings(args)
	local argv = { CLI, "--json" }
	if args.home then
		table.insert(argv, "--home")
		table.insert(argv, args.home)
	end
	if args.now then
		table.insert(argv, "--now")
		table.insert(argv, tostring(args.now))
	end
	local r, err = rex.exec(argv, { env = { PATH = PATH }, timeout = 10 })
	if r == nil then
		return nil, "rex-usage isn't installed in ~/.local/bin (" .. tostring(err) .. ")"
	end
	if not r.ok then
		local why = (r.stderr ~= "" and r.stderr) or r.stdout
		return nil, "rex-usage failed: " .. (why:gsub("%s+$", ""))
	end
	local data, derr = rex.json.decode(r.stdout)
	if type(data) ~= "table" then
		return nil, "rex-usage gave something other than JSON: " .. tostring(derr)
	end
	return data.rows or {}
end

local function items(rows)
	local list = {}
	for _, row in ipairs(rows) do
		table.insert(list, {
			id = row.key,
			title = row.title,
			detail = row.detail,
			subtitle = row.subtitle,
			icon = "person",
		})
	end
	if #list == 0 then
		table.insert(list, {
			id = "none",
			title = "No usage readings yet",
			subtitle = "~/.local/bin/herdr-usage writes them",
		})
	end
	return list
end

rex.action{
	name = "usage",
	title = "Usage: Claude, OpenAI and Antigravity Subscriptions",
	description = "Each subscription's 5h, 7d and scoped windows, when they reset, and how old the reading is.",
	keywords = "usage limits claude openai codex antigravity gemini agy subscription quota",
	args = { dry_run = "boolean?", home = "string?", now = "number?" },
	run = function(ctx, args)
		local rows, err = readings(args)
		local prompt = {
			title = "Usage",
			placeholder = "! 50%+, !! 80%+",
			items = rows and items(rows) or { { id = "error", title = "Can't read usage", subtitle = err } },
		}
		if args.dry_run then
			return { prompt = prompt, error = err }
		end
		if err then
			rex.log("warn", "usage: " .. err)
		end
		local _, why = rex.ui.pick(prompt)
		if why and why ~= "cancelled" then
			rex.log("warn", "usage: the palette didn't answer (" .. tostring(why) .. ")")
		end
	end,
}
