local ui = tern.ui
local OWNER = "omp-history"
local TITLE = "OMP Sidebar"
local mounted = {}
local preferred = {}
local shown = nil
local queued = false
local revision = 0
local selected = {}
local server_state
local poll
local refresh
local pending = {}

local function managed_panes(cx)
	local records = tern.kv.get("server-panes") or {}
	local visible = {}
	for id, record in records do
		local info = cx.session:pane(tonumber(id))
		if info and not info.exited then visible[id] = record end
	end
	return visible
end

local function button(label, action, props)
	props = props or {}
	props.size = "sm"
	props.actions = { click = action }
	return ui.button(label, props)
end

local function view(mode, body)
	local tabs = {}
	for _, tab in { { "history", "History", "clock" }, { "todo", "Todo", "list-checks" }, { "servers", "Servers", "server" } } do
		tabs[#tabs + 1] = button(tab[2], "select-" .. tab[1], { icon = tab[3], on = mode == tab[1] })
	end
	return ui.col({
		ui.node("row", { role = "omp-sidebar-header" }, {
			ui.row(tabs),
			button("", "hide-sidebar", { icon = "sidebar", title = "Hide OMP sidebar", aria = "Hide OMP sidebar" }),
		}),
		ui.rule(""),
		body,
	})
end

local function checklist(node)
	if not node then return nil end
	if node.k == "checklist" and node.p and node.p.phases then return node.p.phases end
	local children = node.c
	if children then
		for i = #children, 1, -1 do
			local phases = checklist(children[i])
			if phases then return phases end
		end
	end
end

local function todo_view(cx, agent)
	if not agent then return ui.text("No OMP session in this tab.") end
	local surface = cx.session:surface(agent.pane, { root = "dock", nodes = 160 })
	-- A rooted surface read returns the requested subtree as main, even for dock.
	local phases = type(surface) == "table" and checklist(surface.main)
	if not phases or #phases == 0 then return ui.text("No OMP todos yet.") end
	return ui.node("checklist", { mode = "full", key = "omp-todos", phases = phases })
end

local function local_helper(argv, stdin, done)
	local ok = pcall(tern.process.run, argv, { stdin = stdin, timeout_ms = 5000 }, function(result, current)
		if not current then return end
		if result.status ~= 0 then return done(current, nil) end
		local decoded, value = pcall(tern.json.decode, result.stdout)
		done(current, if decoded and type(value) == "table" then value else nil)
	end)
	return ok
end

local function managed_buttons(record)
	local id = tostring(record.pane)
	return {
		if record.output_shown then button("Hide", "hide-output-" .. id, { aria = "Hide server output" })
			else button("Show", "show-output-" .. id, { aria = "Show server output" }),
		button("Restart", "restart-script-" .. id, { disabled = pending[record.pane] ~= nil }),
	}
end

local function servers_view(state)
	local children = { ui.row({ ui.text("Dev servers"), button("Refresh", "servers-refresh") }) }
	local function add(node) children[#children + 1] = node end
	if not state or state.error then
		add(ui.text(state and state.error or "Looking for servers and scripts…"))
		return ui.col(children)
	end
	add(ui.rule("Listening"))
	if #state.listeners == 0 then add(ui.text("Nothing is listening from this project.")) end
	local listening, by_pane, started = {}, {}, {}
	for _, record in state.managed do
		by_pane[record.pane] = record
		started[record.name] = true
	end
	for i, server in state.listeners do
		local buttons = { button("Open", "open-server-" .. i), button("Stop", "stop-server-" .. i) }
		local record = by_pane[server.pane]
		if record then
			listening[record.pane] = true
			for _, control in managed_buttons(record) do buttons[#buttons + 1] = control end
		end
		add(ui.node("row", { role = "omp-sidebar-line" }, {
			ui.row({ ui.badge(":" .. server.port, "ok"), ui.text(record and record.name or server.command) }),
			ui.row(buttons),
		}))
	end
	for _, record in state.managed do
		if not listening[record.pane] then
			add(ui.node("row", { role = "omp-sidebar-line" }, {
				ui.text(record.name .. if pending[record.pane] then " · starting…" else " · not listening"),
				ui.row(managed_buttons(record)),
			}))
		end
	end
	add(ui.rule("Scripts"))
	if #state.scripts == 0 then add(ui.text("No package.json or composer.json scripts here.")) end
	for i, script in state.scripts do
		add(ui.node("row", { role = "omp-sidebar-line" }, {
			ui.col({ ui.text(script.name), ui.node("text", { text = script.command, tone = "muted" }) }),
			if started[script.name] then ui.text("Started") else button("Start", "start-script-" .. i),
		}))
	end
	return ui.col(children)
end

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

local function history_times(cx, agent, rows, update, just_opened)
	if not rows or #rows == 0 then
		if not just_opened then update(cx, history_view(rows)) end
		return
	end
	local hashes = {}
	for i, row in rows do
		-- Tern flattens attached images into numbered image glyphs in transcript text.
		local text = row.prompt:gsub(utf8.char(0xF03E) .. "%s*#%d+", ""):gsub("%s+$", "")
		hashes[i] = tern.sha256(text)
	end
	local request = revision
	local started = pcall(tern.process.run, { "/usr/bin/python3", "prompt-times.py", tostring(agent.pane) }, {
		stdin = tern.json.encode(hashes), timeout_ms = 2500,
	}, function(result, current)
		if not current or request ~= revision then return end
		local times
		if result.status == 0 then
			local ok, decoded = pcall(tern.json.decode, result.stdout)
			if ok and type(decoded) == "table" then times = decoded end
		end
		update(current, history_view(rows, times))
	end)
	if not started and not just_opened then update(cx, history_view(rows)) end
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

local function poll_view(mode)
	if poll and poll.mode == mode then return end
	if poll then poll.timer:cancel(); poll = nil end
	if mode ~= "todo" and mode ~= "servers" then return end
	poll = { mode = mode, timer = tern.timer(if mode == "todo" then 1000 else 5000, function(cx)
		poll = nil
		if cx then refresh(cx) end
	end) }
end

local function workspace_pane(cx, tab, focused, agent)
	local pane = focused and cx.session:pane(focused)
	if pane and (pane.kind == "terminal" or pane.kind == "agent") and pane.cwd ~= "" then return focused end
	if agent then return agent.pane end
	for _, other in cx.session:panes() do
		if other.tab == tab and (other.kind == "terminal" or other.kind == "agent") and other.cwd ~= "" then
			return other.pane
		end
	end
end

local function scan_servers(cx, sidebar, target, update)
	local request = revision
	local function show(current, data)
		if request ~= revision then return end
		data = data or { error = "Could not read local dev servers." }
		if data.root then
			data.managed = {}
			local tab = current.session:tab_of(sidebar)
			for id, record in managed_panes(current) do
				if record.root == data.root then
					local pane = tonumber(id)
					data.managed[#data.managed + 1] = {
						pane = pane, name = record.name,
						output_shown = tab ~= nil and current.session:tab_of(pane) == tab,
					}
				end
			end
			table.sort(data.managed, function(a, b) return a.pane < b.pane end)
		end
		server_state = { pane = sidebar, target = target, data = data }
		update(current, servers_view(data))
	end
	if not target then return show(cx, { error = "Focus a local terminal in a project." }) end
	if not server_state or server_state.pane ~= sidebar or server_state.target ~= target then
		update(cx, servers_view())
	end
	local owned = {}
	for id, record in managed_panes(cx) do
		local panes = owned[record.root]
		if not panes then panes = {}; owned[record.root] = panes end
		panes[#panes + 1] = tonumber(id)
	end
	if not local_helper({ "/usr/bin/python3", "servers.py", tostring(target), "scan" }, tern.json.encode(owned), show) then
		show(cx, nil)
	end
end

local function run_when_ready(cx, pane, command, interrupt)
	if pending[pane] then return end
	local info = cx.session:pane(pane)
	if interrupt and (not info or info.exited) then return end
	if interrupt and not info.at_prompt then
		if not info.running or info.running.line ~= command then
			cx:toast("error", "Server terminal is busy", "Restart only interrupts its own server command.")
			return
		end
		cx:run(pane, "\003")
	end
	pending[pane] = true
	local deadline = tern.now() + 5000
	local function run(current)
		if not pending[pane] then return end
		if not current then pending[pane] = nil; return end
		local latest = current.session:pane(pane)
		if latest and latest.at_prompt then
			pending[pane] = nil
			current:run(pane, command .. "\r")
		elseif tern.now() < deadline and (not latest or not latest.exited) then
			tern.timer(120, run)
			return
		else
			pending[pane] = nil
			current:toast("error", "Server did not return to its shell prompt")
		end
		refresh(current)
	end
	if info and info.at_prompt then run(cx) else tern.timer(120, run) end
end

local function start_script(cx, root, script)
	local pane = cx.layout:new_tab({ cwd = root }, { focus = false })
	if not pane then
		cx:toast("error", "Could not start " .. script.name)
		return
	end
	local command = "cd '" .. root:gsub("'", "'\\''") .. "' && " .. script.command
	local records = tern.kv.get("server-panes") or {}
	records[tostring(pane)] = { root = root, name = script.name, command = command }
	tern.kv.set("server-panes", records)
	run_when_ready(cx, pane, command, false)
end

local function show_output(cx, sidebar, target, pane)
	if cx.session:tab_of(pane) == cx.session:tab_of(sidebar) then
		cx.layout:focus(pane)
	elseif cx.layout:move(pane, target, "down", { focus = true }) then
		cx.layout:resize(pane, "up", -10)
	else
		cx:toast("error", "Could not move the server terminal below this pane")
	end
end

local function server_action(cx, event)
	local state = server_state
	if not state or state.pane ~= event.pane or not state.data.root then return false end
	local target, data = state.target, state.data
	local n = tonumber(event.act:match("^start%-script%-(%d+)$"))
	local script = n and data.scripts[n]
	if script then
		start_script(cx, data.root, script)
		return true
	end
	local hide = tonumber(event.act:match("^hide%-output%-(%d+)$"))
	local show = tonumber(event.act:match("^show%-output%-(%d+)$"))
	local pane = hide or show or tonumber(event.act:match("^restart%-script%-(%d+)$"))
	if pane then
		local record = managed_panes(cx)[tostring(pane)]
		if not record or record.root ~= data.root then return false end
		if hide then
			if cx.session:tab_of(pane) == cx.session:tab_of(event.pane) and not cx.layout:park(pane) then
				cx:toast("error", "Could not hide the server terminal")
			end
			refresh(cx)
		elseif show then
			show_output(cx, event.pane, target, pane)
			refresh(cx)
		else
			run_when_ready(cx, pane, record.command, true)
		end
		return true
	end
	n = tonumber(event.act:match("^open%-server%-(%d+)$"))
	local server = n and data.listeners[n]
	if server then
		cx:open("http://localhost:" .. server.port)
		return true
	end
	n = tonumber(event.act:match("^stop%-server%-(%d+)$"))
	server = n and data.listeners[n]
	if not server then return false end
	local input = tern.json.encode({ root = data.root, pid = server.pid, port = server.port, birth = server.birth })
	local started = local_helper({ "/usr/bin/python3", "servers.py", tostring(target), "stop" }, input, function(current, result)
		if not result or result.error then
			current:toast("error", "Could not stop server", result and result.error)
		end
		refresh(current)
	end)
	if not started then cx:toast("error", "Could not stop server") end
	return true
end

local function request_view(cx, sidebar, tab, mode, agent, target, rows, just_opened)
	local function update(current, body)
		if current.session:tab_of(sidebar) == tab then
			current.canvas:set(sidebar, { view = view(mode, body) })
		end
	end
	if mode == "history" then
		history_times(cx, agent, rows, update, just_opened)
	elseif mode == "todo" then
		if not just_opened then update(cx, todo_view(cx, agent)) end
	else
		scan_servers(cx, sidebar, target, update)
	end
end
function refresh(cx)
	revision += 1
	if tern.kv.get("enabled") ~= true then poll_view(nil); return end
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
	if not tab then poll_view(nil); return end
	local agent = source(cx, tab, focused)
	if agent then preferred[tab] = agent.pane end
	local target = workspace_pane(cx, tab, focused, agent)
	if not sidebar and (not target or mounted[tab]) then poll_view(nil); return end
	local mode = selected[tab] or "history"
	local rows = if mode == "history" then read_history(cx, agent) else nil
	poll_view(mode)
	if sidebar then
		local width = layout_share(cx, tab, sidebar)
		if not width and agent and sidebar ~= agent.pane then
			cx.layout:move(sidebar, agent.pane, "right", { focus = false })
			width = layout_share(cx, tab, sidebar)
		end
		if not shown or shown.pane ~= sidebar or not shown.width then
			shown = { tab = tab, pane = sidebar, width = width and apply_width(cx, tab, sidebar) }
		end
	else
		local layout = cx.session:layout(tab)
		if not layout then return end
		-- shortcut: Tern splits a leaf, not the entire tab; use a window rail if Tern exposes one.
		local pane, err = cx.canvas:open({
			title = TITLE,
			target = upper_right(layout.root), dir = "right", ratio = saved_width(), focus = false,
			view = view(mode, if mode == "history" then history_view(rows)
				elseif mode == "todo" then todo_view(cx, agent) else servers_view()),
		})
		if not pane then
			cx:toast("error", "Could not open OMP History", err)
			return
		end
		mounted[tab] = true
		shown = { tab = tab, pane = pane, width = layout_share(cx, tab, pane) }
		sidebar = pane
		request_view(cx, sidebar, tab, mode, agent, target, rows, true)
		return
	end
	request_view(cx, sidebar, tab, mode, agent, target, rows, false)
end

local function schedule()
	if queued then return end
	queued = true
	tern.timer(120, function(cx)
		queued = false
		if cx then refresh(cx) end
	end)
end

local function toggle(cx)
	if tern.kv.get("enabled") == true then
		revision += 1
		remember_width(cx)
		tern.kv.set("enabled", false)
		poll_view(nil)
		for _, canvas in cx.canvas:list() do
			if canvas.owner == OWNER then cx.layout:close(canvas.pane) end
		end
		shown = nil
		server_state = nil
		table.clear(mounted)
	else
		tern.kv.set("enabled", true)
		refresh(cx)
	end
	tern.chrome.refresh()
end

tern.command({ id = "toggle", title = "Toggle OMP sidebar", icon = "sidebar", run = toggle })

tern.chrome.widget("toggle", {
	name = TITLE,
	description = "Show or hide the right-hand OMP sidebar",
	icon = "sidebar",
	render = function()
		local enabled = tern.kv.get("enabled") == true
		return {
			text = "Sidebar",
			title = if enabled then "Hide OMP sidebar" else "Show OMP sidebar",
			tone = if enabled then "accent" else "muted",
			command = "plugin.omp-history.toggle",
		}
	end,
})

tern.css("widget-position", [[
	#widgetbar .wg[data-widget="omp-history/toggle"] { margin-left: auto; }
	.sf-row[data-role="omp-sidebar-header"], .sf-row[data-role="omp-sidebar-line"] {
		justify-content: space-between;
	}
]])

tern.on("window_start", refresh)
for _, event in { "focus", "agent_state", "agent_finished" } do
	tern.on(event, schedule)
end
tern.on("pane_closed", function(event)
	pending[event.pane] = nil
	local records = tern.kv.get("server-panes")
	local id = tostring(event.pane)
	if records and records[id] then
		records[id] = nil
		tern.kv.set("server-panes", records)
	end
	schedule()
end)
tern.on("tab_closed", function(event)
	mounted[event.tab] = nil
	preferred[event.tab] = nil
	selected[event.tab] = nil
end)
tern.on("canvas_action", function(event, cx)
	if event.owner ~= OWNER then return false end
	local tab = cx.session:tab_of(event.pane)
	if not tab then return false end
	if event.act == "hide-sidebar" then
		toggle(cx)
	elseif event.act == "focus-omp" then
		local agent = source(cx, tab, cx.session:focused())
		if agent then cx.layout:focus(agent.pane) end
	elseif event.act == "select-history" or event.act == "select-todo" or event.act == "select-servers" then
		selected[tab] = event.act:sub(8)
		server_state = nil
		refresh(cx)
	elseif selected[tab] == "servers" then
		if event.act == "servers-refresh" then refresh(cx) else return server_action(cx, event) end
	else
		return false
	end
	return true
end)
