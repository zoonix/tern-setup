--!strict
local Sidebar = require("./sidebar")
local Runs = require("./runs")

type Cx = WindowCx
local ui = tern.ui
local M = {}

type Record = { root: string, name: string, command: string }
type Managed = { pane: number, name: string, command: string, status: string, started: boolean, output_shown: boolean, logs: string? }
type Listener = { pid: number, port: number, address: string, command: string, birth: string, pane: number?, omp: boolean? }
type Script = { id: string, path: string, name: string, command: string }
type Flags = { [string]: boolean }
type Shell = { pid: number, birth: string }
type Browser = { pane: number, tab: number, root: string, url: string }
type ServerData = {
	error: string?, root: string?, scripts: { Script }, warning: string?,
	listeners: { Listener }, managed: { Managed }, shells: { [string]: Shell }?,
	selection: { Script }?, review_pages: number?, scan_key: string?,
	browser: Browser?, expanded: boolean?,
}
type Catalog = { root: string, due: number, scripts: { Script }, warning: string? }

local scanning = false
local catalog: Catalog? = nil

function M.invalidate_scripts()
	catalog = nil
end

M.state = nil :: { pane: number, target: number?, data: ServerData }?

local pending: { [number]: boolean } = {}
-- Shell integration reports a prompt even with an unsent command on the line.
-- Only a new, never-focused background shell is safe to type into.
local untouched: { [number]: boolean } = {}

function M.focused(pane: number)
	untouched[pane] = nil
end
local timed_out: Flags = {}
local preview: number? = nil
local browsers: { [number]: Browser } = {}
local preview_request = 0

local function preferences(root: string): (string, { [string]: Flags })
	local key = "server-preset:" .. tern.sha256(root)
	return key, tern.kv.get(key) or { pin = {}, include = {} }
end

local function shell_command(root: string, script: Script): string
	return "cd '" .. root:gsub("'", "'\\''") .. "' && " .. script.command
end

local function recent(cx: Cx, pane: number): string
	local text = cx.session:read(pane, { as = "text", lines = 12, max_chars = 1800 })
	return if type(text) == "string" and text:find("%S") then text else "No output yet."
end

local function failure(message: string): ServerData
	return { error = message, scripts = {}, listeners = {}, managed = {} }
end

local function managed_panes(cx: Cx): { [string]: Record }
	local records: { [string]: Record } = tern.kv.get("server-panes") or {}
	local visible = {}
	for id, record in records do
		local pane = tonumber(id)
		local info = pane and cx.session:pane(pane)
		if info then visible[id] = record end
	end
	return visible
end

local function status(info: PaneInfo, pane: number, command: string): (string, boolean)
	if info.error then return info.error, false end
	if info.exited then return "terminal exited " .. info.exited, false end
	if info.running and info.running.line ~= command then return "terminal busy", false end
	if pending[pane] then return "starting…", true end
	if info.running then return "running", true end
	if timed_out[tostring(pane)] then return "shell prompt timed out", false end
	if info.last and info.last.line == command then return "exit " .. info.last.status, false end
	if untouched[pane] and not info.at_prompt and not info.last then return "starting…", true end
	return if info.at_prompt then "idle" else "waiting for shell", false
end

local function listener_id(root: string, server: Listener): string
	return tern.sha256(`{root}\0{server.pid}:{server.address}:{server.port}:{server.birth}`)
end

local function server_url(server: Listener): string
	local host = if server.address == "0.0.0.0" then "127.0.0.1" elseif server.address == "[::]" then "[::1]" else server.address
	return `http://{host}:{server.port}`
end

local function current_browser(cx: Cx, tab: number, root: string): Browser?
	for pane, browser in browsers do
		if browser.tab ~= tab or browser.root ~= root then continue end
		local info = cx.session:pane(pane)
		if info and info.kind == "browser" and cx.session:tab_of(pane) == tab
			and (info.url == browser.url or info.url == browser.url .. "/") then
			return browser
		end
		browsers[pane] = nil
	end
	return nil
end

local scripts_open: boolean? = nil
local query = ""
local runs_open, workspace_open, editing = false, false, false
local reviewing: { Script }? = nil
local collapsed: Flags = {}
local scope, project = -1, ""

local function line(items: { Node }): Node
	return ui.node("row", { gap = "xs", wrap = true, justify = "between" }, items)
end

local function label(text: string, title: string): Node
	return ui.node("text", { text = Sidebar.clip(text, 160), title = Sidebar.clip(title, 320),
		grow = 1, basis = 0, min = { w = "6ch" }, truncate = "middle" })
end

local function control(text: string, action: string, title: string, options: ButtonProps?): Node
	local props: ButtonProps = options or {}
	props.aria = Sidebar.clip(title, 180)
	props.title = props.title or props.aria
	return Sidebar.button(text, action, props)
end

local function summary(selection: { Script }): (string, boolean)
	local names = ""
	for i, script in selection do
		if i > 3 or #names + #script.name > 90 then
			if i == 1 then return Sidebar.clip(script.name, 90), true end
			return names .. ` +{#selection - i + 1} more`, true
		end
		names ..= (if i > 1 then ", " else "") .. script.name
	end
	return names, false
end

local function workspace_id(root: string, selection: { Script }): string
	local ids = { root }
	for _, script in selection do table.insert(ids, script.id) end
	return tern.sha256(table.concat(ids, "\0"))
end

local function workspace_button(root: string, selection: { Script }): Node
	return Sidebar.button(`Start workspace ({#selection})`, "start-workspace=" .. workspace_id(root, selection),
		{ disabled = #selection == 0 })
end

local function review(children: { Node }, root: string, selection: { Script }): number
	table.insert(children, line({ ui.text(`Workspace ({#selection})`), Sidebar.button("Back", "servers-review") }))
	-- Each page fits the canvas byte limit, even for unusually long commands.
	local rows: { Script | string } = {}
	for _, script in selection do
		if #script.name + #script.command < 2048 then
			table.insert(rows, script)
			continue
		end
		local text = script.name .. "\n" .. script.command
		local from = 1
		while from <= #text do
			local stop = if from + 2048 <= #text then utf8.offset(text, 0, from + 2048) :: number else #text + 1
			table.insert(rows, text:sub(from, stop - 1))
			from = stop
		end
	end
	Sidebar.clamp_page(#rows)
	for i = Sidebar.offset + 1, math.min(#rows, Sidebar.offset + Sidebar.PAGE) do
		local row = rows[i]
		table.insert(children, ui.text(if type(row) == "string" then row else row.name .. "\n" .. row.command))
	end
	Sidebar.pagination(children, #rows)
	if Sidebar.offset + Sidebar.PAGE >= #rows then
		table.insert(children, workspace_button(root, selection))
	end
	return math.ceil(#rows / Sidebar.PAGE)
end

local function scan_key(state: ServerData, prefs: { [string]: Flags }, runs: { Runs.Config }): string
	return tern.sha256(tern.json.encode({ listeners = state.listeners, managed = state.managed, prefs = prefs,
		browser = state.browser, runs = runs, offset = Sidebar.offset, revision = Sidebar.revision }))
end

function M.view(state: ServerData?): Node
	local children = { line({ ui.text("Dev servers"), Sidebar.button("Refresh", "servers-refresh") }) }
	local function add(node: Node) children[#children + 1] = node end
	if not state or state.error then
		add(ui.text(Sidebar.clip(state and state.error or "Looking for servers and scripts…", 512)))
		return ui.col(children)
	end
	local root = state.root :: string
	if scope ~= Sidebar.revision or project ~= root then
		scope, project, query, reviewing = Sidebar.revision, root, "", nil
		scripts_open = nil
		runs_open, workspace_open, editing = false, false, false
		table.clear(collapsed)
	end
	local _, prefs = preferences(root)
	local runs = Runs.list(root)
	state.scan_key = scan_key(state, prefs, runs)
	local selected: { Script }, favorites: { Script } = {}, {}
	local groups: { [string]: { Script } }, paths: { string } = {}, {}
	local filter = query:lower()
	local script_count = 0
	for _, script in state.scripts do
		if prefs.include[script.id] then table.insert(selected, script) end
		if filter ~= "" and not script.name:lower():find(filter, 1, true)
			and not script.command:lower():find(filter, 1, true) then continue end
		if prefs.pin[script.id] then
			table.insert(favorites, script)
		else
			script_count += 1
			local path = script.path
			if not groups[path] then
				groups[path] = {}
				table.insert(paths, path)
			end
			table.insert(groups[path], script)
		end
	end
	state.selection, state.review_pages = selected, nil
	local previous = reviewing
	local names, overflow = "", false
	if workspace_open or previous then names, overflow = summary(selected) end
	if previous and overflow then
		-- A poll can change an earlier page while the last page is open.
		for i, script in selected do
			if not previous[i] or previous[i].id ~= script.id then Sidebar.offset = 0; break end
		end
		reviewing = selected
		state.review_pages = review(children, root, selected)
		return ui.col(children)
	end
	reviewing = nil

	local by_pane: { [number]: Managed }, started: Flags = {}, {}
	local running = #state.listeners > 0
	for _, record in state.managed do
		by_pane[record.pane] = record
		if record.started then
			started[record.command] = true
			running = true
		end
	end
	local linked: { [number]: boolean } = {}
	local terminals = #state.managed
	for _, server in state.listeners do
		local pane = server.pane
		if pane and by_pane[pane] and not linked[pane] then
			linked[pane] = true
			terminals -= 1
		end
	end
	local expanded = if scripts_open == nil then not running else scripts_open
	state.expanded = expanded
	local total = #state.listeners + terminals + #favorites + (if runs_open then #runs else 0)
	if expanded then
		for _, path in paths do
			total += if collapsed[path] then 1 else #groups[path]
		end
	end
	Sidebar.clamp_page(total)
	local index = 0
	local function visible(): boolean
		index += 1
		return index > Sidebar.offset and index <= Sidebar.offset + Sidebar.PAGE
	end
	local function terminal_controls(record: Managed): Node
		local id, name = tostring(record.pane), record.name
		return line({
			control("Logs", "logs-" .. id, "Logs for " .. name, { on = record.logs ~= nil }),
			if record.output_shown then control("× Hide", "hide-output-" .. id, "Hide output for " .. name .. " without stopping it")
				else control("Show", "show-output-" .. id, "Show output for " .. name),
			control("Restart", "restart-script-" .. id, "Restart " .. name, { disabled = pending[record.pane] ~= nil }),
		})
	end
	local browser = state.browser
	local close = if browser then control("× Close Preview", `close-preview-{browser.pane}={tern.sha256(browser.url)}`,
		"Close preview of " .. browser.url) else nil
	if #state.listeners > Sidebar.offset then add(ui.rule("Listening")) end
	for _, server in state.listeners do
		if not visible() then continue end
		local record = if server.pane then by_pane[server.pane] else nil
		local name = if record then "Workspace · " .. record.name
			elseif server.omp then "OMP · " .. server.command else server.command
		local target = `{server.address}:{server.port} · {name}`
		local id = listener_id(root, server)
		local active = browser and browser.url == server_url(server)
		local body = { line({
			control("Open", "open-server-" .. id, "Open " .. target),
			if active and close then close else control("Preview", "preview-server-" .. id, "Preview " .. target .. " beside the workspace"),
			control("Stop", "stop-server-" .. id, "Stop " .. target, { variant = "danger" }),
		}) }
		if active then close = nil end
		if record and linked[record.pane] then
			linked[record.pane] = false
			table.insert(body, terminal_controls(record))
			if record.logs then table.insert(body, ui.text(record.logs)) end
		end
		add(ui.card(Sidebar.clip(`:{server.port} · {name}`, 120), body,
			{ meta = server.address, title = Sidebar.clip(target, 320) }))
	end
	if close then add(close) end
	if #state.listeners == 0 and terminals == 0 then add(ui.text("Nothing is listening from this project.")) end
	if terminals > 0 and index < Sidebar.offset + Sidebar.PAGE and index + terminals > Sidebar.offset then
		add(ui.rule("Server terminals"))
	end
	for _, record in state.managed do
		if linked[record.pane] ~= nil or not visible() then continue end
		local body = { terminal_controls(record) }
		if record.logs then table.insert(body, ui.text(record.logs)) end
		add(ui.card(Sidebar.clip(record.name, 120), body, { meta = Sidebar.clip(record.status, 160) }))
	end
	local project_id = tern.sha256(root)
	local function group(rows: { Script }, path: string?)
		local folded = path and collapsed[path]
		local count = if folded then 1 else #rows
		if count == 0 or index + count <= Sidebar.offset or index >= Sidebar.offset + Sidebar.PAGE then
			index += count
			return
		end
		if not path then
			add(ui.rule("Favorites"))
		elseif path ~= "." or #paths > 1 or #favorites > 0 or folded then
			local name = if path == "." then "Project root" else path
			add(control((if folded then "▸ " else "▾ ") .. Sidebar.clip(name, 28) .. ` ({#rows})`,
				"package-" .. rows[1].id, (if folded then "Expand " else "Collapse ") .. name, { variant = "quiet" }))
		end
		if folded then index += 1; return end
		for _, script in rows do
			if not visible() then continue end
			local id, name = script.id, script.name
			local text = if path and path ~= "." then name:sub(#path + #" · " + 1) else name
			local title = Sidebar.clip(script.command, 320)
			local description = label(text, title)
			if editing then
				local included = prefs.include[id] == true
				add(line({ control("", "include-" .. id, (if included then "Remove from workspace: " else "Add to workspace: ") .. name,
					{ on = included, icon = if included then "check" else "square" }), description }))
			else
				local pin = if path then "Pin" else "Unpin"
				add(line({ description, control(pin, "pin-" .. id, pin .. " " .. name, { on = not path, variant = "quiet" }),
					if started[shell_command(root, script)] then ui.text("Started")
						else control("Start", `start-{id}={project_id}`, "Start " .. name, { title = "Start " .. title }) }))
			end
		end
	end
	group(favorites, nil)

	local function disclosure(name: string, count: number, action: string, open: boolean): Node
		return control((if open then "▾ " else "▸ ") .. name .. ` ({count})`, action,
			(if open then "Collapse " else "Expand ") .. name, { variant = "quiet" })
	end
	local configs = disclosure("Run configurations", #runs, "servers-runs", runs_open)
	if runs_open then
		add(line({ configs, control("Add", "runs-add=" .. project_id, "Add run configuration") }))
		for _, run in runs do
			if not visible() then continue end
			local token = "=" .. Runs.token(root, run)
			add(line({
				label(run.name, run.name),
				control("Run", "runs-run" .. token, "Run " .. run.name .. " in a new terminal"),
				control("Edit", "runs-edit" .. token, "Edit run configuration " .. run.name),
				control("Delete", "runs-delete" .. token, "Delete run configuration " .. run.name),
			}))
		end
	else
		add(configs)
	end
	if state.warning then add(ui.text(Sidebar.clip(state.warning, 512))) end
	if #state.scripts > 0 then
		local workspace = disclosure("Workspace", #selected, "servers-workspace", workspace_open)
		if workspace_open then
			add(line({ workspace, Sidebar.button(if editing then "Done" else "Edit selection", "servers-edit") }))
			if #selected > 0 then add(ui.text(names)) end
			if overflow then
				add(Sidebar.button(`Review selection ({#selected})`, "servers-review"))
			elseif not editing then
				add(workspace_button(root, selected))
			end
		else
			add(workspace)
		end
		add(line({ disclosure("Scripts", script_count, "servers-scripts", expanded),
			control("Search", "servers-search", "Search scripts", { icon = "search" }) }))
		if query ~= "" then
			add(line({ label(query, query), control("Clear", "servers-clear", "Clear script search") }))
			if #favorites == 0 and #paths == 0 then add(ui.text("No matching scripts.")) end
		end
	elseif not state.warning then
		add(ui.text("No package.json or composer.json scripts here."))
	end
	if expanded then
		for _, path in paths do group(groups[path], path) end
	end
	Sidebar.pagination(children, total)
	return ui.col(children)
end

local function same_scripts(a: { Script }, b: { Script }): boolean
	if a == b then return true end
	if #a ~= #b then return false end
	for i, script in a do
		if script.id ~= b[i].id then return false end
	end
	return true
end

function M.scan(cx: Cx, sidebar: number, target: number?, update: Sidebar.Update)
	if scanning then return end
	local request = Sidebar.revision
	local function show(current: Cx, data: ServerData?)
		scanning = false
		if request ~= Sidebar.revision then Sidebar.refresh(current); return end
		local result = data or failure("Could not read local dev servers.")
		if result.root then
			result.managed = {}
			local tab = current.session:tab_of(sidebar)
			if tab then result.browser = current_browser(current, tab, result.root) end
			for id, record in managed_panes(current) do
				if record.root == result.root then
					local pane = tonumber(id) :: number -- managed_panes keeps only ids of live panes.
					local info = current.session:pane(pane)
					if not info then continue end
					local text, started = status(info, pane, record.command)
					table.insert(result.managed, {
						pane = pane, name = record.name, command = record.command,
						status = text, started = started,
						logs = if preview == pane then recent(current, pane) else nil,
						output_shown = tab ~= nil and current.session:tab_of(pane) == tab,
					})
				end
			end
			table.sort(result.managed, function(a, b) return a.pane < b.pane end)
		end
		local header = Sidebar.project
		if header and header.sidebar == sidebar and header.target == target and result.root then
			if header.servers ~= #result.listeners then
				header.servers = #result.listeners
				if not Sidebar.collapsed then Sidebar.paint_project(current, header) end
			end
			header.servers_due = tern.now() + 30000
		end
		local previous = M.state
		local root = result.root
		if not root then
			M.state = { pane = sidebar, target = target, data = result }
			update(current, M.view(result))
			return
		end

		local cached = catalog
		local now = tern.now()
		if cached and cached.root == root then
			result.scripts, result.warning = cached.scripts, cached.warning
		else
			result.scripts, result.warning = {}, "Looking for scripts…"
		end
		if previous and previous.pane == sidebar and previous.target == target and previous.data.root == root
			and previous.data.scripts == result.scripts and previous.data.warning == result.warning
			and previous.data.scan_key == scan_key(result, select(2, preferences(root)), Runs.list(root)) then
			-- Shell identities are only used by the next scan, not by the view.
			previous.data.shells = result.shells
		else
			M.state = { pane = sidebar, target = target, data = result }
			update(current, M.view(result))
		end
		if cached and cached.root == root and now < cached.due then return end

		-- Keep listener controls live while workspaces are being traversed.
		local fresh: Catalog = { root = root, due = now + 30000, scripts = result.scripts, warning = result.warning }
		catalog = fresh
		local function discovered(latest: Cx, value: any)
			if catalog ~= fresh then return end
			local scripts = if value and value.scripts then value.scripts else {}
			local warning = if value then value.warning or value.error else "Could not read project scripts."
			if warning == fresh.warning and same_scripts(fresh.scripts, scripts) then return end
			fresh.scripts, fresh.warning = scripts, warning
			local active = M.state
			if request ~= Sidebar.revision or not active or active.data.root ~= root then return end
			active.data.scripts, active.data.warning = fresh.scripts, fresh.warning
			update(latest, M.view(active.data))
		end
		if not Sidebar.local_helper({ "/usr/bin/python3", "servers.py", root, "scripts" }, "", discovered) then
			discovered(current, nil)
		end
	end
	local cwd = Sidebar.local_cwd(cx, target)
	if not cwd then
		show(cx, failure("Focus a local terminal in a project."))
		return
	end
	local state = M.state
	if not state or state.pane ~= sidebar or state.target ~= target then
		update(cx, M.view())
	end
	local owned: { [string]: { [string]: Shell | boolean } } = {}
	local shells = if state then state.data.shells else nil
	for id, record in managed_panes(cx) do
		local panes = owned[record.root]
		if not panes then panes = {}; owned[record.root] = panes end
		panes[id] = (shells and shells[id]) or false
	end
	scanning = true
	if not Sidebar.local_helper({ "/usr/bin/python3", "servers.py", cwd, "scan" }, tern.json.encode(owned), show) then
		show(cx, nil)
	end
end

local function launch(cx: Cx, record: Record, previous: number?)
	local pane = cx.layout:new_tab({ cwd = record.root, command = record.command }, { focus = false })
	if not pane then
		cx:toast("error", "Could not start " .. record.name)
		return
	end
	local records: { [string]: Record } = tern.kv.get("server-panes") or {}
	if previous then records[tostring(previous)] = nil end
	records[tostring(pane)] = record
	tern.kv.set("server-panes", records)
	untouched[pane] = true
	Sidebar.refresh(cx)
end

function M.run_when_ready(cx: Cx, pane: number, record: Record, interrupt: boolean)
	if pending[pane] then return end
	local info = cx.session:pane(pane)
	if interrupt then
		if not info then return end
		if info.exited or info.error then launch(cx, record, pane); return end
		if info.running or not info.at_prompt then
			local running = info.running
			if not running or running.line ~= record.command then
				cx:toast("error", "Server terminal is busy", "Restart only interrupts its own server command.")
				return
			end
			cx:run(pane, "\003")
		end
	end
	timed_out[tostring(pane)] = nil
	pending[pane] = true
	local deadline = tern.now() + 5000
	local function run(current: Cx?)
		if not pending[pane] then return end
		if not current then pending[pane] = nil; return end
		local latest = current.session:pane(pane)
		if latest and latest.at_prompt and not latest.running then
			pending[pane] = nil
			if untouched[pane] and not latest.focused and current.session:focused() ~= pane then
				current:run(pane, record.command .. "\r")
			elseif interrupt then
				launch(current, record, pane)
				return
			else
				current:toast("info", "Server start canceled: terminal focused")
			end
		elseif tern.now() < deadline and (not latest or not latest.exited) then
			tern.timer(120, run)
			return
		else
			pending[pane] = nil
			timed_out[tostring(pane)] = true
			current:toast("error", "Server did not return to its shell prompt")
		end
		Sidebar.refresh(current)
	end
	if info and info.at_prompt then run(cx) else tern.timer(120, run) end
end

local function start_script(cx: Cx, root: string, script: Script, records: { [string]: Record }, workspace: boolean)
	local command = shell_command(root, script)
	for id, record in records do
		if record.root ~= root or record.command ~= command then continue end
		local pane = tonumber(id) :: number
		local info = cx.session:pane(pane)
		if not info or info.exited or info.error then continue end
		if pending[pane] then return end
		if info.running or not info.at_prompt then
			if workspace then return end
			local _, started = status(info, pane, command)
			if started then return end
		elseif untouched[pane] and not info.focused and cx.session:focused() ~= pane then
			M.run_when_ready(cx, pane, record, false)
			return
		end
		launch(cx, record, pane)
		return
	end
	launch(cx, { root = root, name = script.name, command = command }, nil)
end

local function show_output(cx: Cx, sidebar: number, target: number, pane: number)
	if cx.session:tab_of(pane) == cx.session:tab_of(sidebar) then
		cx.layout:focus(pane)
	elseif cx.layout:move(pane, target, "down", { focus = true }) then
		cx.layout:resize(pane, "up", -10)
	else
		cx:toast("error", "Could not move the server terminal below this pane")
	end
end

local function redraw(cx: Cx, pane: number, data: ServerData)
	Sidebar.paint(cx, pane, "servers", M.view(data))
end

local function matches_selection(scripts: { Script }, include: Flags, selection: { Script }): boolean
	local index = 0
	for _, script in scripts do
		if include[script.id] then
			index += 1
			if script ~= selection[index] then return false end
		end
	end
	return index == #selection
end

local function on_target(cx: Cx, tab: number, pane: number, target: number): boolean
	local focused = cx.session:focused()
	return Sidebar.selected[tab] == "servers" and cx.session:tab_of(pane) == tab
		and Sidebar.owns_canvas(cx, pane) and cx.session:tab_of(target) == tab
		and focused ~= nil and cx.session:tab_of(focused) == tab
		and Sidebar.workspace_pane(cx, tab, focused, nil) == target
end

local function start(cx: Cx, pane: number, script: Script?)
	local state, shown = M.state, Sidebar.shown
	if not state or state.pane ~= pane or not shown or shown.pane ~= pane or not state.target or not state.data.root then
		cx:toast("info", "Wait for Servers to load this project.")
		return
	end
	local target, selection = state.target, state.data.selection
	local revision = Sidebar.revision
	Sidebar.project_root(cx, target, function(current, root, err)
		if not root or root ~= state.data.root or M.state ~= state or revision ~= Sidebar.revision
			or Sidebar.shown ~= shown or not on_target(current, shown.tab, pane, target) or state.data.selection ~= selection then
			current:toast("info", "Servers changed. Try again.", err)
			return
		end
		if script then
			if table.find(state.data.scripts, script) then
				start_script(current, root, script, tern.kv.get("server-panes") or {}, false)
			end
			return
		end
		if not selection or #selection == 0 then
			if #state.data.scripts > 0 then
				workspace_open = true
				redraw(current, pane, state.data)
			end
			current:toast("info", "Use Edit selection to choose workspace scripts.")
			return
		end
		-- A second window can edit the shared preset after this one rendered it.
		local _, prefs = preferences(root)
		if not matches_selection(state.data.scripts, prefs.include, selection) then
			workspace_open, Sidebar.offset = true, 0
			redraw(current, pane, state.data)
			current:toast("info", "Workspace selection changed. Review it before starting.")
			return
		end
		local _, overflow = summary(selection)
		local pages = state.data.review_pages
		if overflow and (not pages or Sidebar.offset < (pages - 1) * Sidebar.PAGE) then
			if not pages then
				workspace_open, reviewing, Sidebar.offset = true, selection, 0
				redraw(current, pane, state.data)
			end
			current:toast("info", "Review the workspace before starting.")
			return
		end
		local records: { [string]: Record } = tern.kv.get("server-panes") or {}
		for _, selected in selection do start_script(current, root, selected, records, true) end
	end)
end

function M.start_workspace(cx: Cx, pane: number)
	start(cx, pane, nil)
end

local function preview_server(cx: Cx, sidebar: number, target: number, root: string, url: string)
	local tab, cwd = cx.session:tab_of(sidebar), Sidebar.local_cwd(cx, target)
	if not tab or not cwd then return end
	preview_request += 1
	local request, revision = preview_request, Sidebar.revision
	local function active(current: Cx): ServerData?
		local state = M.state
		if request ~= preview_request or revision ~= Sidebar.revision or not state or state.pane ~= sidebar
			or state.target ~= target or state.data.root ~= root or Sidebar.local_cwd(current, target) ~= cwd
			or not on_target(current, tab, sidebar, target) then return nil end
		return state.data
	end
	Sidebar.project_root(cx, target, function(current, resolved)
		if not active(current) or resolved ~= root then return end
		local browser = current_browser(current, tab, root)
		local reuse = browser and browser.pane
		if reuse then browsers[reuse] = nil end
		local op: { [string]: any } = if reuse then { op = "goto", block = reuse, url = url }
			else { op = "open", owner = target, how = "beside", url = url }
		current.browser:call(op):next(function(result, err, latest)
			if not latest then return end
			local data = active(latest)
			if not data then return end
			local ok = result and result.ok
			local pane = ok and (reuse or ok.block)
			if not pane then
				latest:toast("error", "Could not preview server", if result and result.error then result.error.message else err)
				return
			end
			if latest.session:tab_of(pane) == tab then
				browsers[pane] = { pane = pane, tab = tab, root = root, url = url }
				data.browser = browsers[pane]
				redraw(latest, sidebar, data)
			end
		end)
	end)
end

function M.action(cx: Cx, event: CanvasAction): boolean
	local state = M.state
	if not state or state.pane ~= event.pane then return false end
	local target, data = state.target, state.data
	local root = data.root
	if not target or not root then return false end
	local close = tonumber(event.act:match("^close%-preview%-(%d+)$"))
	if close then
		local tab = cx.session:tab_of(event.pane)
		local browser = tab and current_browser(cx, tab, root)
		if browser and browser == data.browser and browser.pane == close and event.value == tern.sha256(browser.url) then
			preview_request += 1
			browsers[close] = nil
			cx.layout:close(close)
		end
		data.browser = if tab then current_browser(cx, tab, root) else nil
		redraw(cx, event.pane, data)
		return true
	end
	if event.act:match("^runs%-") then
		if not runs_open then return true end
		local shown, revision = Sidebar.shown, Sidebar.revision
		local cwd = Sidebar.local_cwd(cx, target)
		if not shown or shown.pane ~= event.pane or not cwd then return true end
		local tab = shown.tab
		if cx.session:focused() == event.pane then Sidebar.refocus(cx, tab) end
		Runs.action(cx, event, root, cwd, function(current, repaint)
			local latest = M.state
			local active = Sidebar.shown
			if not runs_open or revision ~= Sidebar.revision or not active or active.tab ~= tab or active.pane ~= event.pane
				or not latest or latest.pane ~= event.pane
				or latest.target ~= target or latest.data.root ~= root or Sidebar.local_cwd(current, target) ~= cwd
				or not on_target(current, tab, event.pane, target) then return false end
			if repaint then redraw(current, event.pane, latest.data) end
			return true
		end)
		return true
	end
	if event.act == "start-workspace" then
		if workspace_open and data.selection and event.value == workspace_id(root, data.selection) then
			M.start_workspace(cx, event.pane)
		else
			cx:toast("info", "Workspace changed. Review it before starting.")
		end
		return true
	end
	if event.act == "servers-search" then
		local request = Sidebar.revision
		cx:prompt({ placeholder = "Search scripts, packages and commands", value = query, icon = "search", action = "search" }):next(function(input, _, current)
			local active = M.state
			if not current or request ~= Sidebar.revision or not active or active.pane ~= event.pane
				or active.target ~= target or active.data.root ~= root then return end
			local tab = current.session:tab_of(event.pane)
			if not tab or Sidebar.selected[tab] ~= "servers" then return end
			if input then
				query, Sidebar.offset = input:match("^%s*(.-)%s*$") or "", 0
				scripts_open = true
				table.clear(collapsed)
				redraw(current, event.pane, active.data)
			end
			if current.session:focused() == event.pane then Sidebar.refocus(current, tab) end
		end)
		return true
	elseif event.act == "servers-clear" then
		query, Sidebar.offset = "", 0
		redraw(cx, event.pane, data)
		return true
	elseif event.act == "servers-scripts" then
		scripts_open, Sidebar.offset = not data.expanded, 0
		redraw(cx, event.pane, data)
		return true
	elseif event.act == "servers-runs" then
		runs_open, Sidebar.offset = not runs_open, 0
		redraw(cx, event.pane, data)
		return true
	elseif event.act == "servers-workspace" then
		workspace_open, editing = not workspace_open, false
		redraw(cx, event.pane, data)
		return true
	elseif workspace_open and (event.act == "servers-edit" or event.act == "servers-review") then
		if event.act == "servers-edit" then
			editing = not editing
			if editing then scripts_open = true end
		else reviewing, Sidebar.offset = if reviewing then nil else data.selection, 0 end
		redraw(cx, event.pane, data)
		return true
	end
	local action, id = event.act:match("^(%a+)%-(%x+)$")
	if action == "start" or action == "pin" or action == "include" or action == "package" then
		for _, script in data.scripts do
			if script.id ~= id then continue end
			if action == "start" then
				if event.value == tern.sha256(root) then start(cx, event.pane, script) end
				return true
			elseif action == "package" then
				collapsed[script.path] = not collapsed[script.path]
			elseif action == "pin" or editing then
				local key, prefs = preferences(root)
				local flags = prefs[action :: string]
				if flags[script.id] then flags[script.id] = nil else flags[script.id] = true end
				tern.kv.set(key, prefs)
			end
			redraw(cx, event.pane, data)
			break
		end
		return true
	end
	local logs = tonumber(event.act:match("^logs%-(%d+)$"))
	if logs then
		preview = if preview == logs then nil else logs
		for _, record in data.managed do
			record.logs = if record.pane == preview then recent(cx, record.pane) else nil
		end
		redraw(cx, event.pane, data)
		return true
	end
	local hide = tonumber(event.act:match("^hide%-output%-(%d+)$"))
	local show = tonumber(event.act:match("^show%-output%-(%d+)$"))
	local pane = hide or show or tonumber(event.act:match("^restart%-script%-(%d+)$"))
	if pane then
		local record = managed_panes(cx)[tostring(pane)]
		if not record or record.root ~= root then return false end
		if hide then
			local tab = cx.session:tab_of(event.pane)
			if tab and cx.session:tab_of(pane) == tab then
				local moved, err = cx.layout:move_to_new_tab(pane, nil, { focus = false })
				if not moved then
					cx:toast("error", "Could not hide the server terminal", err)
				elseif Sidebar.work[tab] == pane then
					local workspace = Sidebar.workspace_pane(cx, tab, nil, nil)
					if workspace then Sidebar.work[tab] = workspace else Sidebar.work[tab] = nil end
				end
			end
			Sidebar.refresh(cx)
		elseif show then
			show_output(cx, event.pane, target, pane)
			Sidebar.refresh(cx)
		else
			M.run_when_ready(cx, pane, record, true)
		end
		return true
	end
	local verb, token = event.act:match("^(%a+)%-server%-(%x+)$")
	if verb ~= "open" and verb ~= "preview" and verb ~= "stop" then return false end
	local server: Listener? = nil
	for _, candidate in data.listeners do
		if listener_id(root, candidate) == token then server = candidate; break end
	end
	if not server then
		cx:toast("info", "Server changed. Refresh and try again.")
		return true
	end
	if verb == "open" or verb == "preview" then
		local url = server_url(server)
		if verb == "open" then cx:open(url) else preview_server(cx, event.pane, target, root, url) end
		return true
	end
	local cwd = Sidebar.local_cwd(cx, target)
	if not cwd then
		cx:toast("error", "Focus a local terminal in a project.")
		return true
	end
	local tab, revision = cx.session:tab_of(event.pane), Sidebar.revision
	if not tab then return true end
	cx:pick({ placeholder = "Stop server?", items = {
		{ label = "Cancel" }, { label = `Stop {server.address}:{server.port} · {Sidebar.clip(server.command, 100)}`, stop = true },
	} }):next(function(item, _, current)
		if not item or not item.stop or not current then return end
		local latest = M.state
		if revision ~= Sidebar.revision or not latest or latest.pane ~= event.pane or latest.target ~= target
			or latest.data.root ~= root or Sidebar.local_cwd(current, target) ~= cwd or not on_target(current, tab, event.pane, target) then
			current:toast("info", "Servers changed. Try again.")
			return
		end
		for _, candidate in latest.data.listeners do
			if listener_id(root, candidate) ~= token then continue end
			local input = tern.json.encode({ root = root, pid = candidate.pid, address = candidate.address, port = candidate.port, birth = candidate.birth })
			local started = Sidebar.local_helper({ "/usr/bin/python3", "servers.py", cwd, "stop" }, input, function(fresh, result)
				if not result or result.error then
					fresh:toast("error", "Could not stop server", result and result.error)
				end
				Sidebar.refresh(fresh)
			end)
			if not started then current:toast("error", "Could not stop server") end
			return
		end
		current:toast("info", "Server changed. Refresh and try again.")
	end)
	return true
end

function M.pane_closed(pane: number)
	browsers[pane] = nil
	untouched[pane] = nil
	pending[pane] = nil
	if preview == pane then preview = nil end
	timed_out[tostring(pane)] = nil
	local records: { [string]: Record }? = tern.kv.get("server-panes")
	local id = tostring(pane)
	if records and records[id] then
		records[id] = nil
		tern.kv.set("server-panes", records)
	end
end

return M
