--!strict
local Sidebar = require("./sidebar")

type Cx = WindowCx
local ui = tern.ui
local M = {}

type Record = { root: string, name: string, command: string }
type Managed = { pane: number, name: string, output_shown: boolean }
type Listener = { pid: number, port: number, command: string, birth: string, pane: number? }
type Script = { name: string, command: string }
type ServerData = { error: string?, root: string?, scripts: { Script }, listeners: { Listener }, managed: { Managed } }

local scanning = false

M.state = nil :: { pane: number, target: number?, data: ServerData }?

local pending: { [number]: boolean } = {}

local function failure(message: string): ServerData
	return { error = message, scripts = {}, listeners = {}, managed = {} }
end

local function managed_panes(cx: Cx): { [string]: Record }
	local records: { [string]: Record } = tern.kv.get("server-panes") or {}
	local visible = {}
	for id, record in records do
		local pane = tonumber(id)
		local info = pane and cx.session:pane(pane)
		if info and not info.exited then visible[id] = record end
	end
	return visible
end

local function managed_buttons(record: Managed): { Node }
	local id = tostring(record.pane)
	return {
		if record.output_shown then Sidebar.button("Hide", "hide-output-" .. id, { aria = "Hide server output" })
			else Sidebar.button("Show", "show-output-" .. id, { aria = "Show server output" }),
		Sidebar.button("Restart", "restart-script-" .. id, { disabled = pending[record.pane] ~= nil }),
	}
end

function M.view(state: ServerData?): Node
	local children = { ui.row({ ui.text("Dev servers"), Sidebar.button("Refresh", "servers-refresh") }) }
	local function add(node: Node) children[#children + 1] = node end
	if not state or state.error then
		add(ui.text(Sidebar.clip(state and state.error or "Looking for servers and scripts…", 512)))
		return ui.col(children)
	end
	add(ui.rule("Listening"))
	if #state.listeners == 0 then add(ui.text("Nothing is listening from this project.")) end
	local listening: { [number]: boolean }, by_pane: { [number]: Managed }, started: { [string]: boolean } = {}, {}, {}
	for _, record in state.managed do
		by_pane[record.pane] = record
		started[record.name] = true
	end
	local total = 0
	local function visible(): boolean
		total += 1
		return total > Sidebar.offset and total <= Sidebar.offset + Sidebar.PAGE
	end
	for i, server in state.listeners do
		local record = if server.pane then by_pane[server.pane] else nil
		if record then listening[record.pane] = true end
		if not visible() then continue end
		local buttons = { Sidebar.button("Open", "open-server-" .. i), Sidebar.button("Stop", "stop-server-" .. i) }
		if record then
			for _, control in managed_buttons(record) do buttons[#buttons + 1] = control end
		end
		add(ui.node("row", { role = "omp-sidebar-line" }, {
			ui.row({ ui.badge(":" .. server.port, "success"), ui.text(Sidebar.clip(if record then record.name else server.command, 160)) }),
			ui.row(buttons),
		}))
	end
	for _, record in state.managed do
		if not listening[record.pane] and visible() then
			add(ui.node("row", { role = "omp-sidebar-line" }, {
				ui.text(Sidebar.clip(record.name, 160) .. if pending[record.pane] then " · starting…" else " · not listening"),
				ui.row(managed_buttons(record)),
			}))
		end
	end
	add(ui.rule("Scripts"))
	if #state.scripts == 0 then add(ui.text("No package.json or composer.json scripts here.")) end
	for i, script in state.scripts do
		if not visible() then continue end
		add(ui.node("row", { role = "omp-sidebar-line" }, {
			ui.col({ ui.text(Sidebar.clip(script.name, 160)), ui.node("text", { text = Sidebar.clip(script.command, 240), tone = "muted" }) }),
			if started[script.name] then ui.text("Started") else Sidebar.button("Start", "start-script-" .. i),
		}))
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
					table.insert(result.managed, {
						pane = pane, name = record.name,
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
		update(current, M.view(result))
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
	local owned: { [string]: { number } } = {}
	for id, record in managed_panes(cx) do
		local panes = owned[record.root]
		if not panes then panes = {}; owned[record.root] = panes end
		table.insert(panes, tonumber(id) :: number)
	end
	scanning = true
	if not Sidebar.local_helper({ "/usr/bin/python3", "servers.py", cwd, "scan" }, tern.json.encode(owned), show) then
		show(cx, nil)
	end
end

function M.run_when_ready(cx: Cx, pane: number, command: string, interrupt: boolean)
	if pending[pane] then return end
	local info = cx.session:pane(pane)
	if interrupt then
		if not info or info.exited then return end
		if not info.at_prompt then
			local running = info.running
			if not running or running.line ~= command then
				cx:toast("error", "Server terminal is busy", "Restart only interrupts its own server command.")
				return
			end
			cx:run(pane, "\003")
		end
	end
	pending[pane] = true
	local deadline = tern.now() + 5000
	local function run(current: Cx?)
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
		Sidebar.refresh(current)
	end
	if info and info.at_prompt then run(cx) else tern.timer(120, run) end
end

local function start_script(cx: Cx, root: string, script: Script)
	local pane = cx.layout:new_tab({ cwd = root }, { focus = false })
	if not pane then
		cx:toast("error", "Could not start " .. script.name)
		return
	end
	local command = "cd '" .. root:gsub("'", "'\\''") .. "' && " .. script.command
	local records: { [string]: Record } = tern.kv.get("server-panes") or {}
	records[tostring(pane)] = { root = root, name = script.name, command = command }
	tern.kv.set("server-panes", records)
	M.run_when_ready(cx, pane, command, false)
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
	local n = tonumber(event.act:match("^start%-script%-(%d+)$"))
	local script = if n then data.scripts[n] else nil
	if script then
		start_script(cx, root, script)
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
			M.run_when_ready(cx, pane, record.command, true)
		end
		return true
	end
	n = tonumber(event.act:match("^open%-server%-(%d+)$"))
	local server = if n then data.listeners[n] else nil
	if server then
		cx:open("http://localhost:" .. server.port)
		return true
	end
	n = tonumber(event.act:match("^stop%-server%-(%d+)$"))
	server = if n then data.listeners[n] else nil
	if not server then return false end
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
	pending[pane] = nil
	local records: { [string]: Record }? = tern.kv.get("server-panes")
	local id = tostring(pane)
	if records and records[id] then
		records[id] = nil
		tern.kv.set("server-panes", records)
	end
end

return M
