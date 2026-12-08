-- Agent status alerts, the way Herdr's herdr-attention plugin had them.
--
-- Claude Code, Codex and Pi report their state to Rex themselves with OSC 7501
-- (app=claude-code, codex, pi). Claude does so only while
-- CLAUDE_CODE_DISABLE_TERMINAL_TITLE is unset, which ~/.zshenv leaves it in Rex
-- terminals. Rex shows each state as its Program Activity settings say.
-- apply_alert_settings sets them to Herdr's rules:
--
--   blocked  tab indicator, system notification and sound
--   done     tab indicator only
--   working  tab indicator only
--   error    tab indicator only (Herdr alerted on nothing but blocked)
--
-- It also turns on the three master switches the per-state choices need. Dock
-- badges and the sound's name are left as they are.

local SETTING = "client.setting.notifications.activity."

rex.action{
	name = "apply_alert_settings",
	title = "Apply Herdr-style Alerts",
	description = "Agent alerts as in Herdr: a notification and sound when an agent needs input; done and working only on tabs.",
	category = "Settings",
	keywords = "agent status program activity notifications sound blocked done working error herdr attention alerts",
	run = function(ctx, args)
		rex.client.queue(SETTING .. "tab_activity", { value = true })
		rex.client.queue(SETTING .. "system_notifications", { value = true })
		rex.client.queue(SETTING .. "sounds", { value = true })
		rex.client.queue(SETTING .. "status_blocked", { tabs = true, notifications = true, sound = true })
		for _, state in ipairs({ "done", "working", "error" }) do
			rex.client.queue(SETTING .. "status_" .. state, { tabs = true, notifications = false, sound = false })
		end
	end,
}
