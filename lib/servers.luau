--!strict
local Sidebar = require("./sidebar")

type Cx = WindowCx
local ui = tern.ui
local M = {}

type Record = { root: string, name: string, command: string }
type Managed = { pane: number, name: string, command: string, status: string, busy: boolean, output_shown: boolean, logs: string? }
type Listener = { pid: number, port: number, command: string, birth: string, pane: number? }
type Script = { id: string, name: string, command: string }
type Flags = { [string]: boolean }
type Shell = { pid: number, birth: string }
type ServerData = {
	error: string?, root: string?, scripts: { Script }, warning: string?,
	listeners: { Listener }, managed: { Managed }, shells: { [string]: Shell }?,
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

local function status(info: PaneInfo, pane: number, command: string): string
	if info.error then return info.error end
	if info.exited then return "terminal exited " .. info.exited end
	if timed_out[tostring(pane)] then return "shell prompt timed out" end
	if pending[pane] then return "starting…" end
	if info.running then return if info.running.line == command then "running" else "terminal busy" end
	if info.last and info.last.line == command then return "exit " .. info.last.status end
	return if info.at_prompt then "idle" else "waiting for shell"
end

local function listener_id(root: string, server: Listener): string
	return tern.sha256(`{root}\0{server.pid}:{server.port}:{server.birth}`)
end

function M.view(state: ServerData?): Node
	local children = { ui.row({ ui.text("Dev servers"), Sidebar.button("Refresh", "servers-refresh") }) }
	local function add(node: Node) children[#children + 1] = node end
	if not state or state.error then
		add(ui.text(Sidebar.clip(state and state.error or "Looking for servers and scripts…", 512)))
		return ui.col(children)
	end
	Sidebar.clamp_page(#state.listeners + #state.managed + #state.scripts)
	add(ui.rule("Listening"))
	if #state.listeners == 0 then add(ui.text("Nothing is listening from this project.")) end
	local by_pane: { [number]: Managed }, started: Flags = {}, {}
	for _, record in state.managed do
		by_pane[record.pane] = record
		if record.busy then started[record.command] = true end
	end
	local total = 0
	local function visible(): boolean
		total += 1
		return total > Sidebar.offset and total <= Sidebar.offset + Sidebar.PAGE
	end
	local root = state.root :: string
	for _, server in state.listeners do
		local record = if server.pane then by_pane[server.pane] else nil
		if not visible() then continue end
		local id = listener_id(root, server)
		local buttons = { Sidebar.button("Open", "open-server-" .. id), Sidebar.button("Stop", "stop-server-" .. id) }
		add(ui.node("row", { role = "omp-sidebar-line" }, {
			ui.row({ ui.badge(":" .. server.port, "success"), ui.text(Sidebar.clip(if record then record.name else server.command, 160)) }),
			ui.row(buttons),
		}))
	end
	if #state.managed > 0 then add(ui.rule("Server terminals")) end
	for _, record in state.managed do
		if not visible() then continue end
		local id = tostring(record.pane)
		add(ui.text(Sidebar.clip(record.name, 120) .. " · " .. Sidebar.clip(record.status, 180)))
		add(ui.row({
			Sidebar.button("Logs", "logs-" .. id, { on = record.logs ~= nil }),
			if record.output_shown then Sidebar.button("Hide", "hide-output-" .. id, { aria = "Hide server output" })
				else Sidebar.button("Show", "show-output-" .. id, { aria = "Show server output" }),
			Sidebar.button("Restart", "restart-script-" .. id, { disabled = pending[record.pane] ~= nil }),
		}))
		if record.logs then add(ui.text(record.logs)) end
	end
	local _, prefs = preferences(root)
	local count = 0
	for _, script in state.scripts do
		if prefs.include[script.id] then count += 1 end
	end
	add(ui.rule("Scripts"))
	if state.warning then add(ui.text(Sidebar.clip(state.warning, 512))) end
	if #state.scripts > 0 then
		add(Sidebar.button(`Start workspace ({count})`, "start-workspace", { disabled = count == 0 }))
	elseif not state.warning then
		add(ui.text("No package.json or composer.json scripts here."))
	end
	for _, pinned in { true, false } do
		for _, script in state.scripts do
			local id = script.id
			if (prefs.pin[id] == true) ~= pinned or not visible() then continue end
			local included = prefs.include[id] == true
			add(ui.text(Sidebar.clip(script.name, 160)))
			add(ui.node("text", { text = Sidebar.clip(script.command, 240), tone = "muted" }))
			add(ui.row({
				Sidebar.button(if pinned then "Unpin" else "Pin", "pin-" .. id, { on = pinned }),
				Sidebar.button("Workspace", "include-" .. id, { on = included, icon = if included then "check" else "square" }),
				if started[shell_command(root, script)] then ui.text("Started") else Sidebar.button("Start", "start-" .. id),
			}))
		end
	end
	Sidebar.pagination(children, total)
	return ui.col(children)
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
			for id, record in managed_panes(current) do
				if record.root == result.root then
					local pane = tonumber(id) :: number -- managed_panes keeps only ids of live panes.
					local info = current.session:pane(pane)
					if not info then continue end
					table.insert(result.managed, {
						pane = pane, name = record.name, command = record.command,
						status = status(info, pane, record.command),
						busy = not info.exited and (pending[pane] == true or not info.at_prompt) and not timed_out[id] and not info.error,
						logs = if preview == pane then recent(current, pane) else nil,
						output_shown = tab ~= nil and current.session:tab_of(pane) == tab,
					})
				end
			end
			table.sort(result.managed, function(a, b) return a.pane < b.pane end)
		end
		local header = Sidebar.project
		if header and header.sidebar == sidebar and header.target == target and result.root then
			header.servers = #result.listeners
			header.servers_due = tern.now() + 30000
		end
		M.state = { pane = sidebar, target = target, data = result }
		local root = result.root
		if not root then update(current, M.view(result)); return end

		local cached = catalog
		local now = tern.now()
		if cached and cached.root == root then
			result.scripts, result.warning = cached.scripts, cached.warning
			update(current, M.view(result))
			if now < cached.due then return end
		else
			result.scripts, result.warning = {}, "Looking for scripts…"
			update(current, M.view(result))
		end

		-- Keep listener controls live while workspaces are being traversed.
		local fresh: Catalog = { root = root, due = now + 30000, scripts = result.scripts, warning = result.warning }
		catalog = fresh
		local function discovered(latest: Cx, value: any)
			if catalog ~= fresh then return end
			fresh.scripts = if value and value.scripts then value.scripts else {}
			fresh.warning = if value then value.warning or value.error else "Could not read project scripts."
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
	local pane = cx.layout:new_tab({ cwd = record.root }, { focus = false })
	if not pane then
		cx:toast("error", "Could not start " .. record.name)
		return
	end
	local records: { [string]: Record } = tern.kv.get("server-panes") or {}
	if previous then records[tostring(previous)] = nil end
	records[tostring(pane)] = record
	tern.kv.set("server-panes", records)
	untouched[pane] = true
	M.run_when_ready(cx, pane, record, false)
end

function M.run_when_ready(cx: Cx, pane: number, record: Record, interrupt: boolean)
	if pending[pane] then return end
	local info = cx.session:pane(pane)
	if interrupt then
		if not info then return end
		if info.exited or info.error then launch(cx, record, pane); return end
		if not info.at_prompt then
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
		if latest and latest.at_prompt then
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

local function start_script(cx: Cx, root: string, script: Script, records: { [string]: Record })
	local command = shell_command(root, script)
	for id, record in records do
		if record.root ~= root or record.command ~= command then continue end
		local pane = tonumber(id) :: number
		local info = cx.session:pane(pane)
		if not info or info.exited or info.error then continue end
		if pending[pane] then return end
		if timed_out[id] or info.at_prompt then
			if untouched[pane] and info.at_prompt and not info.focused and cx.session:focused() ~= pane then
				M.run_when_ready(cx, pane, record, false)
			else
				launch(cx, record, pane)
			end
		end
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

function M.action(cx: Cx, event: CanvasAction): boolean
	local state = M.state
	if not state or state.pane ~= event.pane then return false end
	local target, data = state.target, state.data
	local root = data.root
	if not target or not root then return false end
	local action, id = event.act:match("^(%a+)%-(%x+)$")
	if event.act == "start-workspace" or action == "start" or action == "pin" or action == "include" then
		local key, prefs = preferences(root)
		local records: { [string]: Record } = tern.kv.get("server-panes") or {}
		for _, script in data.scripts do
			if event.act == "start-workspace" then
				if prefs.include[script.id] then start_script(cx, root, script, records) end
			elseif script.id == id then
				if action == "start" then
					start_script(cx, root, script, records)
				else
					local flags = prefs[action :: string]
					if flags[script.id] then flags[script.id] = nil else flags[script.id] = true end
					tern.kv.set(key, prefs)
					cx.canvas:set(event.pane, { view = Sidebar.view("servers", M.view(data)) })
				end
				break
			end
		end
		return true
	end
	local logs = tonumber(event.act:match("^logs%-(%d+)$"))
	if logs then
		preview = if preview == logs then nil else logs
		for _, record in data.managed do
			record.logs = if record.pane == preview then recent(cx, record.pane) else nil
		end
		cx.canvas:set(event.pane, { view = Sidebar.view("servers", M.view(data)) })
		return true
	end
	local hide = tonumber(event.act:match("^hide%-output%-(%d+)$"))
	local show = tonumber(event.act:match("^show%-output%-(%d+)$"))
	local pane = hide or show or tonumber(event.act:match("^restart%-script%-(%d+)$"))
	if pane then
		local record = managed_panes(cx)[tostring(pane)]
		if not record or record.root ~= root then return false end
		if hide then
			if cx.session:tab_of(pane) == cx.session:tab_of(event.pane) and not cx.layout:park(pane) then
				cx:toast("error", "Could not hide the server terminal")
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
	if verb ~= "open" and verb ~= "stop" then return false end
	local server: Listener? = nil
	for _, candidate in data.listeners do
		if listener_id(root, candidate) == token then server = candidate; break end
	end
	if not server then
		cx:toast("info", "Server changed. Refresh and try again.")
		return true
	end
	if verb == "open" then
		cx:open("http://localhost:" .. server.port)
		return true
	end
	local cwd = Sidebar.local_cwd(cx, target)
	if not cwd then
		cx:toast("error", "Focus a local terminal in a project.")
		return true
	end
	local input = tern.json.encode({ root = root, pid = server.pid, port = server.port, birth = server.birth })
	local started = Sidebar.local_helper({ "/usr/bin/python3", "servers.py", cwd, "stop" }, input, function(current, result)
		if not result or result.error then
			current:toast("error", "Could not stop server", result and result.error)
		end
		Sidebar.refresh(current)
	end)
	if not started then cx:toast("error", "Could not stop server") end
	return true
end

function M.pane_closed(pane: number)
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
