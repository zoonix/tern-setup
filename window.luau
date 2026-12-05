local ui = tern.ui
local OWNER = "omp-history"
local TITLE = "OMP History"
local mounted = {}
local preferred = {}
local shown = nil
local queued = false
local history_revision = 0

local function clip(text, limit)
	if #text <= limit then return text end
	local boundary = utf8.offset(text, 0, limit + 1)
	return string.sub(text, 1, (boundary or limit + 1) - 1) .. "…"
end

local function source(cx, tab, focused)
	local first, last
	for _, agent in cx.agents:list() do
		if agent.state == "exited" or cx.session:tab_of(agent.pane) ~= tab then continue end
		local pane = cx.session:pane(agent.pane)
		local command = if type(agent.command) == "string" then agent.command else ""
		local program = command:match("^%s*(%S+)") or ""
		program = program:match("[^/]+$") or program
		if not pane or (pane.program ~= "omp" and pane.program ~= "oh-my-pi"
			and program ~= "omp" and program ~= "oh-my-pi") then continue end
		if agent.pane == focused then return agent end
		first = first or agent
		if agent.pane == preferred[tab] then last = agent end
	end
	return last or first
end

local function read_history(cx, agent)
	if not agent then return nil end
	local messages = cx.agents:transcript(agent.pane, { last = 60 })
	local rows = {}
	local reply, shown_reply
	local pending = agent.state ~= "idle"
	for i = #messages, 1, -1 do
		local message = messages[i]
		if message.role == "user" then
			local completed = if not pending and not shown_reply then reply else nil
			if completed then shown_reply = true end
			table.insert(rows, { prompt = message.text, reply = completed })
			reply = nil
			pending = false
			if #rows == 30 then break end
		elseif not reply and message.text:find("%S") then
			reply = message.text
		end
	end
	return rows
end

local function history_view(rows, times)
	if not rows then return ui.text("No OMP session in this tab.") end
	local count = #rows
	local label = if count == 0 then "No prompts yet" elseif count == 1 then "1 recent prompt" else `{count} recent prompts`
	local children = { ui.row({ ui.text(label), ui.button("Focus OMP", { actions = { click = "focus-omp" } }) }) }
	for i, row in rows do
		table.insert(children, ui.rule(""))
		if times and type(times[i]) == "string" then
			table.insert(children, ui.node("text", { text = times[i], tone = "muted" }))
		end
		table.insert(children, ui.text(clip(row.prompt, 1000)))
		if row.reply then
			table.insert(children, ui.text("Last completed reply"))
			table.insert(children, ui.md(clip(row.reply, 8000)))
		end
	end
	return ui.col(children)
end

local function publish_history(cx, sidebar, tab, agent, rows, just_opened)
	if not rows or #rows == 0 then
		if not just_opened then cx.canvas:set(sidebar, { view = history_view(rows) }) end
		return
	end
	local hashes = {}
	for i, row in rows do
		-- Tern flattens attached images into numbered image glyphs in transcript text.
		local text = row.prompt:gsub(utf8.char(0xF03E) .. "%s*#%d+", ""):gsub("%s+$", "")
		hashes[i] = tern.sha256(text)
	end
	local revision = history_revision
	local started = pcall(tern.process.run, { "/usr/bin/python3", "prompt-times.py", tostring(agent.pane) }, {
		stdin = tern.json.encode(hashes), timeout_ms = 2500,
	}, function(result, current)
		if not current or revision ~= history_revision or current.session:tab_of(sidebar) ~= tab then return end
		local times
		if result.status == 0 then
			local ok, decoded = pcall(tern.json.decode, result.stdout)
			if ok and type(decoded) == "table" then times = decoded end
		end
		current.canvas:set(sidebar, { view = history_view(rows, times) })
	end)
	if not started and not just_opened then cx.canvas:set(sidebar, { view = history_view(rows) }) end
end

local function upper_right(tree)
	return tree.pane or upper_right(tree[if tree.split == "right" then 2 else 1])
end

local function share(tree, sidebar)
	if not tree or tree.pane then return nil end
	if tree.split == "right" and tree[2].pane == sidebar then return 1 - tree.ratio end
	return share(tree[2], sidebar) or share(tree[1], sidebar)
end

local function layout_share(cx, tab, pane)
	local layout = cx.session:layout(tab)
	return layout and share(layout.root, pane)
end

local function saved_width()
	return tern.kv.get("width") or 0.24
end

local function remember_width(cx)
	if not shown then return end
	local actual = layout_share(cx, shown.tab, shown.pane)
	if actual and shown.width and math.abs(actual - shown.width) > 0.01 then
		tern.kv.set("width", actual)
	end
end

local function apply_width(cx, tab, pane)
	local cols, desired = 180, saved_width()
	for _ = 1, 3 do
		local actual = layout_share(cx, tab, pane)
		if not actual or math.abs(desired - actual) < 0.015 then break end
		local cells = math.round((desired - actual) * cols)
		if cells == 0 or not cx.layout:resize(pane, "left", cells) then break end
		local after = layout_share(cx, tab, pane)
		if not after or math.abs(after - actual) < 0.001 then break end
		cols = math.clamp(math.abs(cells / (after - actual)), 40, 600)
	end
	return layout_share(cx, tab, pane)
end

local function refresh(cx)
	history_revision += 1
	if tern.kv.get("enabled") ~= true then return end
	local focused = cx.session:focused()
	local tab = focused and cx.session:tab_of(focused)
	if shown and shown.tab ~= tab then
		remember_width(cx)
		shown = nil
	end
	local sidebar
	for _, canvas in cx.canvas:list() do
		if canvas.owner ~= OWNER then continue end
		local owner_tab = cx.session:tab_of(canvas.pane)
		local layout = owner_tab and cx.session:layout(owner_tab)
		if layout and layout.root.pane == canvas.pane and #layout.floats == 0 then
			cx.layout:close(canvas.pane)
		elseif owner_tab == tab then
			sidebar = canvas.pane
		end
	end
	if not tab then return end
	local agent = source(cx, tab, focused)
	if agent then preferred[tab] = agent.pane end
	if not sidebar and (not agent or mounted[tab]) then return end
	local rows = read_history(cx, agent)
	if sidebar then
		local width = layout_share(cx, tab, sidebar)
		if not width and agent and sidebar ~= agent.pane then
			cx.layout:move(sidebar, agent.pane, "right", { focus = false })
			width = layout_share(cx, tab, sidebar)
		end
		if not shown or shown.pane ~= sidebar or not shown.width then
			shown = { tab = tab, pane = sidebar, width = width and apply_width(cx, tab, sidebar) }
		end
		publish_history(cx, sidebar, tab, agent, rows, false)
	else
		local layout = cx.session:layout(tab)
		if not layout then return end
		-- shortcut: Tern splits a leaf, not the entire tab; use a window rail if Tern exposes one.
		local pane, err = cx.canvas:open({
			title = TITLE,
			target = upper_right(layout.root), dir = "right", ratio = saved_width(), focus = false,
			view = history_view(rows),
		})
		if not pane then
			cx:toast("error", "Could not open OMP History", err)
			return
		end
		mounted[tab] = true
		shown = { tab = tab, pane = pane, width = layout_share(cx, tab, pane) }
		publish_history(cx, pane, tab, agent, rows, true)
	end
end

local function schedule()
	if queued then return end
	queued = true
	tern.timer(120, function(cx)
		queued = false
		if cx then refresh(cx) end
	end)
end

tern.command({
	id = "toggle", title = "Toggle OMP History sidebar", icon = "clock",
	run = function(cx)
		if tern.kv.get("enabled") == true then
			history_revision += 1
			remember_width(cx)
			tern.kv.set("enabled", false)
			for _, canvas in cx.canvas:list() do
				if canvas.owner == OWNER then cx.layout:close(canvas.pane) end
			end
			shown = nil
			table.clear(mounted)
		else
			tern.kv.set("enabled", true)
			refresh(cx)
		end
		tern.chrome.refresh()
	end,
})

tern.chrome.widget("toggle", {
	name = "OMP History",
	description = "Show or hide the right-hand OMP History pane",
	icon = "clock",
	render = function()
		local enabled = tern.kv.get("enabled") == true
		return {
			text = "History",
			title = if enabled then "Hide OMP History" else "Show OMP History",
			tone = if enabled then "accent" else "muted",
			command = "plugin.omp-history.toggle",
		}
	end,
})

tern.css("widget-position", [[
	#widgetbar .wg[data-widget="omp-history/toggle"] { margin-left: auto; }
]])

tern.on("window_start", refresh)
for _, event in { "focus", "agent_state", "agent_finished", "pane_closed" } do
	tern.on(event, schedule)
end
tern.on("tab_closed", function(event)
	mounted[event.tab] = nil
	preferred[event.tab] = nil
end)
tern.on("canvas_action", function(event, cx)
	if event.owner ~= OWNER or event.act ~= "focus-omp" then return false end
	local tab = cx.session:tab_of(event.pane)
	local agent = tab and source(cx, tab, cx.session:focused())
	if agent then cx.layout:focus(agent.pane) end
	return true
end)
