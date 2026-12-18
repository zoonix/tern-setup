--!strict
local Sidebar = require("./sidebar")

type Row = { label: string, text: string, fraction: number? }
local rows: { Row }? = nil
local loading, fresh, requested = false, false, false
local command = "plugin.omp-sidebar.usage"
local unavailable = "Could not read local OMP usage. Check omp usage --json."
local empty = "OMP reported no provider limits."

local function show(cx: WindowCx)
	local limits = rows
	if not limits then cx:toast("error", unavailable); return end
	if #limits == 0 then cx:toast("info", empty); return end
	local items: { PickItem } = {}
	for _, row in limits do
		table.insert(items, { label = row.label, detail = row.text })
	end
	cx:pick({ placeholder = "OMP usage · Local reset times", items = items, icon = "app-omp", action = "close" })
end

local function finish(cx: WindowCx, result: any)
	rows = if result then result.rows else nil
	loading, fresh = false, true
	tern.chrome.refresh()
	-- Expiry only invalidates the renderer: a removed widget won't start another process.
	tern.timer(if rows then 300000 else 30000, function()
		fresh = false
		tern.chrome.refresh()
	end)
	if requested then requested = false; show(cx) end
end

local function fetch(cx: WindowCx?)
	if not cx then loading = false; return end
	if not Sidebar.local_helper({ "/usr/bin/python3", "usage.py" }, "", finish) then finish(cx, nil) end
end

tern.command({
	id = "usage", title = "Show OMP usage and quotas", icon = "app-omp",
	run = function(cx: WindowCx)
		if fresh then show(cx); return end
		requested = true
		if not loading then loading = true; fetch(cx) end
	end,
})

tern.chrome.widget("usage", {
	name = "OMP usage",
	description = "Lowest remaining provider quota. Open for all limits and local reset times.",
	icon = "app-omp", styles = { "text", "ring", "bar" } :: { WidgetStyle },
	render = function(): WidgetView
		if not fresh and not loading then
			loading = true
			tern.timer(0, fetch)
		end
		local limits = rows
		if loading then return { text = "Usage…", title = "Checking local OMP usage", command = command } end
		if not limits then return { text = "Usage unavailable", title = unavailable, tone = "warn", command = command } end
		if #limits == 0 then return { text = "No limits", title = empty, tone = "muted", command = command } end
		local card: { WidgetCardRow } = {}
		for i = 1, math.min(6, #limits) do
			local row = limits[i]
			table.insert(card, { label = row.label, text = row.text })
		end
		if #limits > #card then table.insert(card, { text = `Open to see all {#limits} limits`, tone = "muted" }) end
		local left = limits[1].fraction
		local percent = if left and left > 0 and left < 0.01 then "<1" elseif left then tostring(math.round(100 * left)) else nil
		return { text = if percent then `{percent}% left` else "Usage", card = card, command = command, value = left,
			tone = if left == 0 then "error" elseif left and left <= 0.1 then "warn" else nil }
	end,
})

return {}
