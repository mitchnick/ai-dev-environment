-- Rex config: Herdr's keys and customizations, ported.
-- Custom actions live in modules/*.lua. Each module's keys are bound below only
-- when it loads, so a missing or broken module never takes the rest down.

local function load(name)
	local mod = "modules." .. name
	package.loaded[mod] = nil
	local ok, err = pcall(require, mod)
	if not ok and not tostring(err):find("module '" .. mod .. "' not found", 1, true) then
		rex.log("error", "modules/" .. name .. ".lua: " .. tostring(err))
	end
	return ok
end

-- Tabs
rex.bind("alt+cmd+left", "client.tab.previous")
rex.bind("alt+cmd+right", "client.tab.next")
rex.bind("alt+shift+cmd+left", "client.tab.move.backward")
rex.bind("alt+shift+cmd+right", "client.tab.move.forward")
rex.bind("f2", "client.tab.rename")
rex.bind("shift+cmd+t", "client.tab.rename")

-- Sessions (Herdr's spaces)
rex.bind("alt+cmd+up", "session.previous")
rex.bind("alt+cmd+down", "session.next")
rex.bind("alt+cmd+[", "session.previous")
rex.bind("alt+cmd+]", "session.next")
rex.bind("shift+f2", "session.rename")
rex.bind("shift+cmd+w", "session.close")

-- Panes
rex.bind("ctrl+cmd+left", "pane.focus.left")
rex.bind("ctrl+cmd+right", "pane.focus.right")
rex.bind("ctrl+cmd+up", "pane.focus.up")
rex.bind("ctrl+cmd+down", "pane.focus.down")
rex.bind("shift+cmd+left", "pane.move.left")
rex.bind("shift+cmd+right", "pane.move.right")
rex.bind("shift+cmd+up", "pane.move.up")
rex.bind("shift+cmd+down", "pane.move.down")
rex.bind("shift+cmd+n", "pane.rename")
rex.bind("cmd+m", "pane.move_to_tab")

-- App
rex.bind("cmd+b", "client.sidebar.toggle")
rex.bind("cmd+g", "pane.go_to")

-- Terminal line editing
rex.bind("alt+backspace", "pane.send_key", { key = "ctrl+w" })

-- Agent status reporting and alert settings
load("status")

-- Effort cycle, next/previous agent, Pi resume rule
if load("agents") then
	rex.bind("shift+cmd+e", "effort_cycle")
	rex.bind("alt+shift+cmd+up", "agent_previous")
	rex.bind("alt+shift+cmd+down", "agent_next")
end

-- Model picker, link picker, move-pane menu, session by number
if load("palette") then
	rex.bind("cmd+e", "model_picker")
	rex.bind("shift+cmd+k", "link_picker")
	rex.bind("alt+shift+cmd+k", "link_copy")
	rex.bind("shift+cmd+m", "pane_move_menu")
	for i = 1, 9 do
		rex.bind("alt+cmd+" .. i, "session_goto", { index = i })
		rex.bind("ctrl+" .. i, "session_goto", { index = i })
	end
end

-- Arrange wide/laptop, git graph and changes
if load("layout") then
	rex.bind("shift+cmd+r", "arrange_wide")
	rex.bind("ctrl+cmd+r", "arrange_laptop")
	rex.bind("shift+cmd+g", "git_graph")
	rex.bind("shift+cmd+h", "git_changes")
end

-- Dev servers
if load("servers") then
	rex.bind("shift+cmd+j", "servers")
end

-- Account usage (palette only)
load("usage")
