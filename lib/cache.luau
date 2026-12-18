--!strict
local Agents = require("./agents")
local Sidebar = require("./sidebar")
local M = {}

local command = "plugin.omp-sidebar.cache"
local loading: WidgetView = { text = "Cache…", title = "Reading the last saved OMP request", command = command }
type Reading = { pane: number?, view: WidgetView? }
local active: Reading? = nil

function M.invalidate(pane: number?)
	local reading = active
	if not reading or (pane and reading.pane and pane ~= reading.pane) then return end
	active = nil
	tern.chrome.refresh()
end

local function target(cx: WindowCx): (number?, string?)
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	if not tab then return nil, nil end
	local preferred = Agents.preferred[tab]
	local agent = Agents.source(cx, tab, if preferred then nil else focused)
	if not agent or (preferred and preferred ~= agent.pane) then return nil, nil end
	local cwd = Sidebar.local_cwd(cx, agent.pane)
	if not cwd then return nil, nil end
	-- /resume and /new can replace the conversation without changing panes.
	local parts = { tostring(tab), cwd, tostring(agent.model), tostring(agent.command) }
	for _, message in cx.agents:transcript(agent.pane, { last = 8 }) do
		table.insert(parts, message.role .. tern.sha256(message.text))
	end
	return agent.pane, table.concat(parts, "\0")
end

local function fetch(cx: WindowCx, reading: Reading, show: boolean)
	local pane, version = target(cx)
	reading.pane = pane
	local function finish(current: WindowCx, result: any)
		if active ~= reading then return end
		local notice = "Select a local OMP session in this tab."
		if pane then
			local selected, latest = target(current)
			if selected ~= pane or latest ~= version then
				result, notice = nil, "OMP session changed. Check the cache again."
			elseif not result then
				notice = "Could not read the local OMP journal."
			else
				notice = "No prompt usage in the latest saved OMP request."
			end
		end
		if result and result.rows then
			local card: { WidgetCardRow } = { { text = `Last saved request · pane {pane}`, tone = "muted" } }
			for _, row in result.rows do table.insert(card, row) end
			reading.view = { command = command, value = result.fraction, card = card,
				text = if result.warning then `{result.text} · {result.warning}` else result.text,
				tone = if result.warning then "warn" else nil }
			if show then
				local items: { PickItem } = {}
				for _, row in result.rows do table.insert(items, { label = row.label, detail = row.text }) end
				current:pick({ placeholder = `OMP cache · Last saved request · pane {pane}`, items = items, icon = "app-omp", action = "close" })
			end
		else
			reading.view = { command = command, text = "Cache unavailable", title = notice, tone = "muted" }
			if show then current:toast("info", notice) end
		end
		tern.chrome.refresh()
		-- Only a visible widget schedules another inspection.
		tern.timer(30000, function()
			if active == reading then M.invalidate() end
		end)
	end
	if not pane or not Sidebar.local_helper({ "/usr/bin/python3", "cache.py", tostring(pane) }, "", finish) then
		finish(cx, nil)
	end
end

local function show(cx: WindowCx)
	local reading: Reading = {}
	active = reading
	fetch(cx, reading, true)
end

tern.command({ id = "cache", title = "Show OMP prompt cache", icon = "app-omp", run = show })

tern.chrome.widget("cache", {
	name = "OMP cache", icon = "app-omp",
	description = "Prompt reuse for the selected local OMP session. Open for savings and estimated expiry.",
	styles = { "text", "ring", "bar" } :: { WidgetStyle },
	render = function(): WidgetView
		local reading = active
		if reading then return reading.view or loading end
		local pending: Reading = {}
		active = pending
		tern.timer(0, function(cx: WindowCx?)
			if active ~= pending then return end
			if cx then fetch(cx, pending, false) else active = nil end
		end)
		return loading
	end,
})

return M
