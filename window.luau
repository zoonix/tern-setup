--!strict
type Cx = WindowCx
type Update = (cx: Cx, body: Node) -> ()
type Row = { prompt: string, reply: string? }
type Record = { root: string, name: string, command: string }
type Managed = { pane: number, name: string, output_shown: boolean }
type Listener = { pid: number, port: number, command: string, birth: string, pane: number? }
type Script = { name: string, command: string }
type ServerData = { error: string?, root: string?, scripts: { Script }, listeners: { Listener }, managed: { Managed } }

local ui = tern.ui
local OWNER = "omp-sidebar"
local TITLE = "OMP Sidebar"
local mounted: { [number]: boolean } = {}
local preferred: { [number]: number } = {}
local shown: { tab: number, pane: number, width: number? }? = nil
local queued = false
local revision = 0
-- shortcut: views of tabs closed while Tern was not running stay in the store; prune if it ever grows.
local selected: { [number]: string } = {}
for id, mode in (tern.kv.get("views") or {}) :: { [string]: string } do
	local tab = tonumber(id)
	if tab then selected[tab] = mode end
end
-- Tabs whose Scratch shows its task list. A project that holds a linked plugin reloads it on every pad save,
-- which would otherwise drop the list back to the pad.
local listing: { [number]: boolean } = {}
for id in (tern.kv.get("task-lists") or {}) :: { [string]: boolean } do
	local tab = tonumber(id)
	if tab then listing[tab] = true end
end
local function save_views()
	local views, lists = {}, {}
	for tab, mode in selected do views[tostring(tab)] = mode end
	for tab in listing do lists[tostring(tab)] = true end
	tern.kv.set("views", views)
	tern.kv.set("task-lists", lists)
end
local dock_key: string? = nil
local change_state: { pane: number, root: string, paths: { string } }? = nil
local server_state: { pane: number, target: number?, data: ServerData }? = nil
local poll: { mode: string, timer: TimerHandle }? = nil
local refresh: (cx: Cx) -> ()
local pending: { [number]: boolean } = {}
local work: { [number]: number } = {} -- the terminal or agent pane last focused in each tab
-- shortcut: a folder's Git root is cached for the window's life; a reload picks up a new `git init`.
local roots: { [string]: string } = {}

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

local function button(label: string, action: string, props: ButtonProps?): Node
	local p: ButtonProps = props or {}
	p.size = "sm"
	p.actions = { click = action }
	return ui.button(label, p)
end

local function view(mode: string, body: Node): Node
	local tabs = {}
	for _, tab in {
		{ "history", "History" }, { "todo", "Todo" }, { "changes", "Changes" }, { "servers", "Servers" }, { "scratch", "Scratch" },
	} do
		tabs[#tabs + 1] = button(tab[2], "select-" .. tab[1], { on = mode == tab[1] })
	end
	return ui.col({
		ui.node("row", { role = "omp-sidebar-header" }, {
			ui.node("buttons", { label = "View" }, tabs),
			button("", "hide-sidebar", { icon = "sidebar", title = "Hide OMP sidebar", aria = "Hide OMP sidebar" }),
		}),
		ui.rule(""),
		body,
	})
end

local function checklist(node: TspNode?): { any }?
	if not node then return nil end
	if node.k == "checklist" and node.p and node.p.phases then return node.p.phases end
	local children = node.c
	if children then
		for i = #children, 1, -1 do
			local phases = checklist(children[i])
			if phases then return phases end
		end
	end
	return nil
end

local function no_session(): Node
	return ui.node("empty", { icon = "app-omp", title = "No OMP session in this tab", text = "Run omp here to follow it." })
end

-- The text in omp's prompt field, or nil while it can't take a prompt.
local function composer_text(node: TspNode?): string?
	if not node then return nil end
	local props: any = node.p
	if node.k == "editor" and props and props.sendable == true then
		return if type(props.text) == "string" then props.text else ""
	end
	local children = node.c
	if children then
		for _, child in children do
			local text = composer_text(child)
			if text then return text end
		end
	end
	return nil
end

local function omp_phases(cx: Cx, pane: number): { any }
	local surface = cx.session:surface(pane, { root = "dock", nodes = 160 })
	-- A rooted surface read returns the requested subtree as main, even for dock.
	return (if type(surface) == "table" then checklist(surface.main) else nil) or {}
end

-- One argument of an omp slash command, which reads `\` and `"` as escapes.
local function quoted(text: string): string
	return '"' .. text:gsub('[\\"]', "\\%0") .. '"'
end

-- Rows rather than the native checklist, whose items take no clicks.
local function todo_view(cx: Cx, agent: AgentBlock?): Node
	if not agent then return no_session() end
	local phases = omp_phases(cx, agent.pane)
	local add = button("Add", "todo-add", { icon = "plus" })
	if #phases == 0 then
		return ui.node("empty", { icon = "list-checks", title = "No OMP todos yet" }, { add })
	end
	local children: { Node } = {}
	local total, closed = 0, 0
	for _, phase in phases do
		local rows: { Node } = {}
		local finished = 0
		for _, item in phase.items or {} do
			local text = if type(item.text) == "string" then item.text else ""
			local settled = item.status == "done" or item.status == "dropped"
			if settled then finished += 1 end
			table.insert(rows, ui.row({
				if settled then button("", "todo-noop", { icon = if item.status == "done" then "check" else "minus", disabled = true })
					-- A name's text after `=` arrives as the action's value.
					else button("", "todo-done=" .. text, { icon = "square", title = "Mark done", aria = "Mark done: " .. text }),
				ui.text({ ui.span(text, if settled then "muted" elseif item.status == "active" then "strong" else nil) }),
			}))
		end
		total += #rows
		closed += finished
		local title = if type(phase.title) == "string" then phase.title .. " " else ""
		table.insert(children, ui.rule(`{title}{finished}/{#rows}`))
		table.move(rows, 1, #rows, #children + 1, children)
	end
	table.insert(children, 1, ui.node("row", { justify = "between", align = "center" }, { ui.text(`{closed}/{total} done`), add }))
	return ui.col(children)
end

local function local_helper(argv: { string }, stdin: string, done: (cx: Cx, value: any) -> ()): boolean
	return pcall(function()
		tern.process.run(argv, { stdin = stdin, timeout_ms = 5000 }, function(result: ProcessResult, current: Cx?)
			if not current then return end
			if result.status ~= 0 then done(current, nil); return end
			local decoded, value = pcall(tern.json.decode, result.stdout)
			done(current, if decoded and type(value) == "table" then value else nil)
		end)
	end)
end

local function managed_buttons(record: Managed): { Node }
	local id = tostring(record.pane)
	return {
		if record.output_shown then button("Hide", "hide-output-" .. id, { aria = "Hide server output" })
			else button("Show", "show-output-" .. id, { aria = "Show server output" }),
		button("Restart", "restart-script-" .. id, { disabled = pending[record.pane] ~= nil }),
	}
end

local function servers_view(state: ServerData?): Node
	local children = { ui.row({ ui.text("Dev servers"), button("Refresh", "servers-refresh") }) }
	local function add(node: Node) children[#children + 1] = node end
	if not state or state.error then
		add(ui.text(state and state.error or "Looking for servers and scripts…"))
		return ui.col(children)
	end
	add(ui.rule("Listening"))
	if #state.listeners == 0 then add(ui.text("Nothing is listening from this project.")) end
	local listening: { [number]: boolean }, by_pane: { [number]: Managed }, started: { [string]: boolean } = {}, {}, {}
	for _, record in state.managed do
		by_pane[record.pane] = record
		started[record.name] = true
	end
	for i, server in state.listeners do
		local buttons = { button("Open", "open-server-" .. i), button("Stop", "stop-server-" .. i) }
		local record = if server.pane then by_pane[server.pane] else nil
		if record then
			listening[record.pane] = true
			for _, control in managed_buttons(record) do buttons[#buttons + 1] = control end
		end
		add(ui.node("row", { role = "omp-sidebar-line" }, {
			ui.row({ ui.badge(":" .. server.port, "success"), ui.text(if record then record.name else server.command) }),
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

-- Calls done with the pane's Git root, or its folder when it isn't a repository; false without a folder.
local function project_root(cx: Cx, pane: number, done: (cx: Cx, root: string) -> ()): boolean
	local info = cx.session:pane(pane)
	local cwd = if info then info.cwd else nil
	if not cwd or cwd == "" then return false end
	local known = roots[cwd]
	if known then
		done(cx, known)
		return true
	end
	cx.git:repo(pane):next(function(repo, _err, current)
		if not current then return end
		local root = if repo then repo.root else cwd
		roots[cwd] = root
		done(current, root)
	end)
	return true
end

-- Each project keeps its note at its root, so the Files pane stays on the project while you type.
local SCRATCH_NAME = "scratch.md"

local function is_scratch(info: PaneInfo?): boolean
	local path = if info and info.kind == "file" then info.path else nil
	return path ~= nil and path:sub(-#SCRATCH_NAME - 1) == "/" .. SCRATCH_NAME
end

local function file_pane(cx: Cx, path: string): PaneInfo?
	for _, pane in cx.session:panes() do
		if pane.kind == "file" and pane.path == path then return pane end
	end
	return nil
end

-- The split holding this sidebar's tab strip above another pane, and that pane.
local function under_sidebar(cx: Cx, tab: number, sidebar: number): (TabTree?, number?)
	local layout = cx.session:layout(tab)
	if not layout then return nil, nil end
	local function find(tree: TabTree): TabTree?
		if tree.pane then return nil end
		if tree.split == "down" and tree[1].pane == sidebar and tree[2].pane then return tree end
		return find(tree[1]) or find(tree[2])
	end
	local split = find(layout.root)
	return split, if split then split[2].pane else nil
end

-- The scratch editor sitting directly under this sidebar's tab strip, or nil.
local function docked_scratch(cx: Cx, tab: number, sidebar: number): number?
	local _, id = under_sidebar(cx, tab, sidebar)
	return if id and is_scratch(cx.session:pane(id)) then id else nil
end

-- Saves first so the last keystrokes never wait on auto-save; a failed save keeps the editor open.
local closing_scratch: { [number]: boolean } = {}
local function close_scratch(cx: Cx, pane: number, done: ((Cx, boolean) -> ())?)
	local info = cx.session:pane(pane)
	local path = if info then info.path else nil
	if not path or closing_scratch[pane] then return end
	closing_scratch[pane] = true
	cx.docs:save(path):next(function(saved, err, current)
		closing_scratch[pane] = nil
		if not current then return end
		if saved then
			if current.session:pane(pane) then current.layout:close(pane) end
		else
			current:toast("error", "Could not save the scratch pad", err)
		end
		if done then done(current, saved == true) end
	end)
end

-- Keeps the note out of Git through the repository's own exclude file, never its .gitignore.
local function exclude_scratch(root: string)
	pcall(function()
		tern.process.run({ "/bin/sh", "-c", [[
cd "$1" && f=$(git rev-parse --git-path info/exclude) || exit 0
mkdir -p "$(dirname "$f")" && { grep -qxF "/$2" "$f" 2>/dev/null || printf '/%s\n' "$2" >> "$f"; }
]], "sh", root, SCRATCH_NAME }, { timeout_ms = 5000 }, function() end)
	end)
end

-- The scratch pad is Tern's own file editor (auto-save, undo, paste) docked under the tab strip.
local function dock_scratch(cx: Cx, sidebar: number, tab: number, root: string, line: number?): number?
	local path = root .. "/" .. SCRATCH_NAME
	local docked = docked_scratch(cx, tab, sidebar)
	local info = if docked then cx.session:pane(docked) else nil
	if not info or info.path ~= path then
		-- Another project's note: save and close it, then bring this project's.
		if docked then close_scratch(cx, docked) end
		local pane = file_pane(cx, path)
		local id
		if pane then
			id = pane.pane
		else
			if not tern.fs.exists(path) then
				if not pcall(tern.fs.write, path, "") then
					cx:toast("error", "Could not create " .. SCRATCH_NAME, root)
					return nil
				end
				exclude_scratch(root)
			end
			id = cx.docs:open(path, { how = "below", line = line })
		end
		if not cx.layout:move(id, sidebar, "down", { focus = true }) then
			cx:toast("error", "Could not open the scratch pad in the sidebar")
			return nil
		end
		-- The split's cell size is available after its first layout.
		tern.timer(150, function(current: Cx?)
			if not current or docked_scratch(current, tab, sidebar) ~= id then return end
			current.layout:resize(id, "up", 200)
			-- Leave room for the two Scratch toolbar rows above the editor.
			current.layout:resize(id, "up", -3)
		end)
		return id
	end
	return docked
end

type ScratchTask = { line: number, status: number, label: string }
type ScratchScan = { lines: { string }, open: { ScratchTask }, done: { [number]: boolean }, count: number, fenced: { [number]: boolean } }
type Scratch = {
	root: string, sidebar: number, text: string?, scan: ScratchScan?, tasks: boolean,
	version: number, busy: boolean?, reading: boolean?, saving: boolean?, save_error: boolean?,
	undo: { before: string, after: string }?,
}
local scratches: { [number]: Scratch } = {}
local scratch_version = 0

local function scan_scratch(text: string): ScratchScan
	local scan: ScratchScan = { lines = text:split("\n"), open = {}, done = {}, count = 0, fenced = {} }
	local fence = ""
	for i, raw in scan.lines do
		local line = raw:gsub("\r$", "")
		local ticks, rest = line:match("^ ? ? ?(```+)(.*)$")
		if not ticks then ticks, rest = line:match("^ ? ? ?(~~~+)(.*)$") end
		if fence ~= "" then
			scan.fenced[i] = true
			if ticks and rest and #ticks >= #fence and ticks:sub(1, 1) == fence:sub(1, 1) and rest:match("^%s*$") then
				fence = ""
			end
		elseif ticks and rest and (ticks:sub(1, 1) == "~" or not rest:find("`", 1, true)) then
			fence = ticks
			scan.fenced[i] = true
		else
			local status, mark, label = line:match("^ ? ? ?[-+*][ \t]+%[()([ xX])%][ \t]+(.*)$")
			if status and mark == " " and label and label:find("%S") then
				table.insert(scan.open, { line = i, status = status, label = label })
			elseif mark and mark ~= " " then
				scan.done[i] = true
				scan.count += 1
			elseif line:match("^ ? ? ?[-+*][ \t]+%[[xX]%]$") then
				scan.done[i] = true
				scan.count += 1
			end
		end
	end
	return scan
end

local function set_scratch(state: Scratch, text: string)
	if state.text == text then return end
	state.text = text
	state.scan = scan_scratch(text)
	if state.undo and state.undo.after ~= text then state.undo = nil end
	scratch_version += 1
	state.version = scratch_version
end

local function scratch_view(state: Scratch): Node
	local scan = state.scan
	local controls = {}
	local add = button("Add", "scratch-add", { icon = "plus", title = "Add a task" })
	-- The pad outlives a session and OMP's todo list doesn't, so tasks move between them.
	local bridge = {
		button("To OMP", "scratch-push", { icon = "arrow-right", title = "Add the open tasks to OMP's todo list" }),
		button("From OMP", "scratch-pull", { icon = "arrow-left", title = "Save OMP's unfinished todos here" }),
	}
	if state.tasks then
		table.insert(controls, button("Back to pad", "scratch-back"))
		if scan then
			table.insert(controls, add)
			table.move(bridge, 1, #bridge, #controls + 1, controls)
		end
	elseif scan then
		table.insert(controls, button(`Open tasks ({#scan.open})`, "scratch-open"))
		if scan.count > 0 then
			table.insert(controls, button(`Clear completed ({scan.count})`, "scratch-clear"))
		end
		table.insert(controls, add)
	end
	local undo = if state.undo then button("Undo", "scratch-undo") else nil
	if undo and state.tasks then table.insert(controls, undo) end
	local children = { ui.row(controls) }
	if not scan then
		table.insert(children, ui.text("Could not read the scratch pad."))
	elseif state.tasks then
		if #scan.open == 0 then table.insert(children, ui.text("No open tasks")) end
		for _, task in scan.open do
			local address = `{state.version}-{task.line}`
			table.insert(children, ui.row({
				button("", "scratch-check-" .. address, {
					icon = "square", aria = "Complete: " .. task.label, title = "Complete task",
				}),
				button(task.label, "scratch-jump-" .. address, { variant = "quiet", title = task.label }),
				button("", "scratch-send-" .. address, { icon = "send", title = "Send to OMP", aria = "Send to OMP: " .. task.label }),
			}))
		end
	else
		local actions = { button("Turn into task", "scratch-convert") }
		table.move(bridge, 1, #bridge, #actions + 1, actions)
		if undo then table.insert(actions, undo) end
		table.insert(children, ui.row(actions))
	end
	return ui.col(children)
end

local function save_scratch(cx: Cx, state: Scratch, path: string)
	if state.saving then return end
	state.saving = true
	cx.docs:save(path):next(function(saved, err, current)
		state.saving = nil
		if not saved and not state.save_error and current then
			current:toast("error", "Could not save the scratch pad", err)
		end
		state.save_error = not saved
	end)
end

local function read_scratch(cx: Cx, tab: number, state: Scratch)
	if state.reading or state.busy then return end
	state.reading = true
	local version = state.version
	local path = state.root .. "/" .. SCRATCH_NAME
	cx.docs:read(path):next(function(text, _err, current)
		state.reading = nil
		if not current or scratches[tab] ~= state or state.busy or state.version ~= version or selected[tab] ~= "scratch"
			or current.session:tab_of(state.sidebar) ~= tab then return end
		if text then
			set_scratch(state, text)
		else
			state.text, state.scan = nil, nil
		end
		current.canvas:set(state.sidebar, { view = view("scratch", scratch_view(state)) })
	end)
end

-- `text` is the lines `scratch-append` adds at the end of the pad.
local function scratch_action(cx: Cx, tab: number, state: Scratch, act: string, text: string?): boolean
	if not act:match("^scratch%-") then return false end
	local scan, before = state.scan, state.text
	if not scan or before == nil or state.busy then return true end
	local path = state.root .. "/" .. SCRATCH_NAME
	local side = state.sidebar
	local docked = docked_scratch(cx, tab, side)
	local function show(current: Cx)
		if scratches[tab] == state and selected[tab] == "scratch" and current.session:tab_of(side) == tab then
			current.canvas:set(side, { view = view("scratch", scratch_view(state)) })
		end
	end
	local function back(current: Cx, line: number?)
		state.tasks = false
		listing[tab] = nil
		save_views()
		show(current)
		local pane = dock_scratch(current, side, tab, state.root, line)
		if pane then current.layout:focus(pane) end
	end
	if act == "scratch-open" and not state.tasks then
		if not docked or closing_scratch[docked] then return true end
		state.busy = true
		close_scratch(cx, docked, function(current, saved)
			state.busy = nil
			if not saved or scratches[tab] ~= state or selected[tab] ~= "scratch"
				or current.session:tab_of(side) ~= tab then return end
			state.tasks = true
			listing[tab] = true
			save_views()
			show(current)
			read_scratch(current, tab, state)
		end)
		return true
	elseif act == "scratch-back" and state.tasks then
		back(cx)
		return true
	end

	local version, row = act:match("^scratch%-%a+%-(%d+)%-(%d+)$")
	local task: ScratchTask? = nil
	if state.tasks and tonumber(version) == state.version then
		for _, entry in scan.open do
			if entry.line == tonumber(row) then task = entry; break end
		end
	end
	local after: string?
	local cursor: number?
	local append: string?
	if act == "scratch-append" and text then
		append = text
	elseif act == "scratch-clear" and not state.tasks and scan.count > 0 then
		local kept = {}
		for i, text in scan.lines do
			if not scan.done[i] then table.insert(kept, text .. (if i < #scan.lines then "\n" else "")) end
		end
		after = table.concat(kept)
	elseif act == "scratch-undo" and state.undo and state.undo.after == before then
		after = state.undo.before
	elseif act == "scratch-convert" and not state.tasks and docked then
		local file = cx.session:read(docked, { lines = 1 })
		local line = if type(file) == "table" and file.kind == "file" and file.caret then file.caret.line else nil
		if not line then return true end
		-- The toolbar snapshot may predate typing; conversion uses the live caret and text.
		cursor = line
	elseif task and act:match("^scratch%-check%-") then
		local lines = table.clone(scan.lines)
		local line = lines[task.line]
		lines[task.line] = line:sub(1, task.status - 1) .. "x" .. line:sub(task.status + 1)
		after = table.concat(lines, "\n")
	elseif not task or not act:match("^scratch%-jump%-") then
		return true
	end

	state.busy = true
	cx.docs:read(path):next(function(live, err, current)
		if not current then state.busy = nil; return end
		if not live then
			state.busy = nil
			current:toast("error", "Could not read the scratch pad", err)
			return
		end
		if cursor then
			set_scratch(state, live)
			local latest = state.scan :: ScratchScan
			local line = latest.lines[cursor]
			if line and line:find("%S") and not latest.fenced[cursor]
				and not line:match("^%s*[-+*][ \t]+%[[ xX]%]") then
				local lines = table.clone(latest.lines)
				lines[cursor] = "- [ ] " .. (line:gsub("^ ? ? ?[-+*][ \t]+", "", 1))
				after = table.concat(lines, "\n")
			end
		elseif append then
			set_scratch(state, live)
			after = live .. (if live == "" or live:sub(-1) == "\n" then "" else "\n") .. append .. "\n"
		elseif live ~= before then
			set_scratch(state, live)
			state.busy = nil
			show(current)
			current:toast("info", "The scratch pad changed. Try again.")
			return
		elseif task and after == nil then
			state.busy = nil
			if selected[tab] == "scratch" and scratches[tab] == state and current.session:tab_of(side) == tab then
				back(current, task.line)
			end
			return
		end
		local replacement = after
		if replacement == nil or replacement == live then
			state.busy = nil
			if docked then current.layout:focus(docked) end
			return
		end
		local function changed(result: DocRange?, write_err: string?, latest: Cx?)
			state.busy = nil
			if not latest then return end
			if not result then
				latest:toast("error", "Could not update the scratch pad", write_err)
				read_scratch(latest, tab, state)
				return
			end
			set_scratch(state, replacement)
			if act == "scratch-clear" or task then state.undo = { before = live, after = replacement }
			elseif act == "scratch-undo" then state.undo = nil end
			save_scratch(latest, state, path)
			show(latest)
			if cursor and docked and selected[tab] == "scratch" and scratches[tab] == state then
				latest.layout:focus(docked)
			end
		end
		-- A literal replacement fails rather than dropping new edits inside the snapshot.
		if live == "" then
			current.docs:write(path, replacement):next(changed)
		else
			current.docs:edit(path, { find = live, replace = replacement }):next(changed)
		end
	end)
	return true
end

local function clip(text: string, limit: number): string
	if #text <= limit then return text end
	local boundary = utf8.offset(text, 0, limit + 1)
	return string.sub(text, 1, (boundary or limit + 1) - 1) .. "…"
end

local function source(cx: Cx, tab: number, focused: number?): AgentBlock?
	local first: AgentBlock?, last: AgentBlock?
	for _, agent in cx.agents:list() do
		if agent.state == "exited" or cx.session:tab_of(agent.pane) ~= tab then continue end
		local pane = cx.session:pane(agent.pane)
		local command = if type(agent.command) == "string" then agent.command else nil
		local program = if command then command:match("^%s*(%S+)") or "" else nil
		program = if program then program:match("[^/]+$") or program else nil
		-- An agent listed without a command is a shell running omp; restored after a restart, its pane reports the shell.
		if not pane or (program and pane.program ~= "omp" and pane.program ~= "oh-my-pi"
			and program ~= "omp" and program ~= "oh-my-pi") then continue end
		if agent.pane == focused then return agent end
		first = first or agent
		if agent.pane == preferred[tab] then last = agent end
	end
	return last or first
end

local function read_history(cx: Cx, agent: AgentBlock?): { Row }?
	if not agent then return nil end
	local messages = cx.agents:transcript(agent.pane, { last = 60 })
	local rows: { Row } = {}
	local reply: string?, shown_reply = nil, false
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

local STATES = {
	working = { "Working", "pending" }, waiting_input = { "Needs you", "warning" }, idle = { "Idle", "muted" },
}

-- The sidebar's bottom bar: the tab's omp session, whichever view shows.
local function status_bar(agent: AgentBlock?): Node
	if not agent then return ui.node("text", { text = "No OMP session in this tab", tone = "muted" }) end
	local state = STATES[agent.state]
	local status = { ui.badge(state[1], state[2]) }
	-- Unknown metadata is tern.json.null, not nil.
	if type(agent.model) == "string" then table.insert(status, ui.node("text", { text = agent.model, tone = "muted" })) end
	local controls = { button("Focus", "focus-omp") }
	if agent.state == "working" then table.insert(controls, 1, button("Stop", "stop-omp", { icon = "stop" })) end
	return ui.node("row", { justify = "between", align = "center" }, { ui.row(status), ui.row(controls) })
end

local function set_dock(cx: Cx, sidebar: number, agent: AgentBlock?)
	local key = if agent then `{sidebar}:{agent.pane}:{agent.state}:{tostring(agent.model)}` else tostring(sidebar)
	if key == dock_key then return end
	dock_key = key
	cx.canvas:set(sidebar, { dock = status_bar(agent) })
end

-- Prompts and the reply are omp's own chat messages, newest first.
local function history_view(rows: { Row }?, times: { any }?): Node
	if not rows then return no_session() end
	local children = {}
	if #rows == 0 then table.insert(children, ui.node("empty", { icon = "message", title = "No prompts yet" })) end
	for i, row in rows do
		local time = times and times[i]
		table.insert(children, ui.node("message", {
			side = "end", time = if type(time) == "string" then time else nil, actions = { { act = "copy" } },
		}, { ui.text(clip(row.prompt, 1000)) }))
		local reply = row.reply
		if reply then
			table.insert(children, ui.node("message", {
				author = "omp", actions = { { act = "copy" } }, reveal = "always",
			}, { ui.md(clip(reply, 8000)) }))
		end
	end
	return ui.col(children)
end

local function history_times(cx: Cx, agent: AgentBlock?, rows: { Row }?, update: Update, just_opened: boolean)
	if not agent or not rows or #rows == 0 then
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
	local started = pcall(function()
		tern.process.run({ "/usr/bin/python3", "prompt-times.py", tostring(agent.pane) }, {
			stdin = tern.json.encode(hashes), timeout_ms = 2500,
		}, function(result: ProcessResult, current: Cx?)
			if not current or request ~= revision then return end
			local times
			if result.status == 0 then
				local ok, decoded = pcall(tern.json.decode, result.stdout)
				if ok and type(decoded) == "table" then times = decoded end
			end
			update(current, history_view(rows, times))
		end)
	end)
	if not started and not just_opened then update(cx, history_view(rows)) end
end

local function upper_right(tree: TabTree): number
	return tree.pane or upper_right(tree[if tree.split == "right" then 2 else 1])
end

-- The sidebar column is the sidebar leaf, or a down split holding it and the scratch pad.
local function in_column(tree: TabTree, pane: number): boolean
	if tree.pane then return tree.pane == pane end
	return tree.split == "down" and (in_column(tree[1], pane) or in_column(tree[2], pane))
end

local function share(tree: TabTree?, sidebar: number): number?
	if not tree or tree.pane then return nil end
	if tree.split == "right" and in_column(tree[2], sidebar) and tree.ratio then return 1 - tree.ratio end
	return share(tree[2], sidebar) or share(tree[1], sidebar)
end

local function layout_share(cx: Cx, tab: number, pane: number): number?
	local layout = cx.session:layout(tab)
	return if layout then share(layout.root, pane) else nil
end

local function saved_width(): number
	return tern.kv.get("width") or 0.24
end

local function remember_width(cx: Cx)
	local current = shown
	if not current then return end
	local actual = layout_share(cx, current.tab, current.pane)
	if actual and current.width and math.abs(actual - current.width) > 0.01 then
		tern.kv.set("width", actual)
	end
end

local function apply_width(cx: Cx, tab: number, pane: number): number?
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

local function poll_view(mode: string?)
	local current = poll
	if current and current.mode == mode then return end
	if current then current.timer:cancel(); poll = nil end
	local delay = if mode then ({ todo = 1000, scratch = 1000, changes = 3000, servers = 5000 })[mode] else nil
	if not delay then return end
	poll = { mode = mode :: string, timer = tern.timer(delay, function(cx: Cx?)
		poll = nil
		if cx then refresh(cx) end
	end) }
end

local function workspace_pane(cx: Cx, tab: number, focused: number?, agent: AgentBlock?): number?
	local pane = if focused then cx.session:pane(focused) else nil
	if pane and (pane.kind == "terminal" or pane.kind == "agent") and pane.cwd ~= "" then return focused end
	local last = work[tab]
	if last and cx.session:tab_of(last) == tab then return last end
	if agent then return agent.pane end
	for _, other in cx.session:panes() do
		if other.tab == tab and (other.kind == "terminal" or other.kind == "agent") and other.cwd ~= "" then
			return other.pane
		end
	end
	return nil
end

local function scan_servers(cx: Cx, sidebar: number, target: number?, update: Update)
	local request = revision
	local function show(current: Cx, data: ServerData?)
		if request ~= revision then return end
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
		server_state = { pane = sidebar, target = target, data = result }
		update(current, servers_view(result))
	end
	if not target then
		show(cx, failure("Focus a local terminal in a project."))
		return
	end
	local state = server_state
	if not state or state.pane ~= sidebar or state.target ~= target then
		update(cx, servers_view())
	end
	local owned: { [string]: { number } } = {}
	for id, record in managed_panes(cx) do
		local panes = owned[record.root]
		if not panes then panes = {}; owned[record.root] = panes end
		table.insert(panes, tonumber(id) :: number)
	end
	if not local_helper({ "/usr/bin/python3", "servers.py", tostring(target), "scan" }, tern.json.encode(owned), show) then
		show(cx, nil)
	end
end

local function run_when_ready(cx: Cx, pane: number, command: string, interrupt: boolean)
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
		refresh(current)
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
	run_when_ready(cx, pane, command, false)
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

local function server_action(cx: Cx, event: CanvasAction): boolean
	local state = server_state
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
	local server = if n then data.listeners[n] else nil
	if server then
		cx:open("http://localhost:" .. server.port)
		return true
	end
	n = tonumber(event.act:match("^stop%-server%-(%d+)$"))
	server = if n then data.listeners[n] else nil
	if not server then return false end
	local input = tern.json.encode({ root = root, pid = server.pid, port = server.port, birth = server.birth })
	local started = local_helper({ "/usr/bin/python3", "servers.py", tostring(target), "stop" }, input, function(current, result)
		if not result or result.error then
			current:toast("error", "Could not stop server", result and result.error)
		end
		refresh(current)
	end)
	if not started then cx:toast("error", "Could not stop server") end
	return true
end

local function open_project(cx: Cx, label: string, app: string)
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	local pane = tab and workspace_pane(cx, tab, focused, source(cx, tab, focused))
	local started = pane and project_root(cx, pane, function(current, root)
		-- Desktop's CLI starts a new instance to pass arguments when the app is already open.
		local argv = if app == "GitHub Desktop"
			then { "/usr/bin/open", "-n", "-a", app, "--args", "--cli-open=" .. root }
			else { "/usr/bin/open", "-a", app, root }
		local message = "Could not open " .. label
		local ok = pcall(function()
			tern.process.run(argv, { timeout_ms = 5000 }, function(result: ProcessResult, after: Cx?)
				if after and result.status ~= 0 then after:toast("error", message, result.stderr) end
			end)
		end)
		if not ok then current:toast("error", message) end
	end)
	if not started then cx:toast("error", "Focus a terminal in a project first") end
end

local CHANGE_TONES = { added = "success", deleted = "error", modified = "info" }

-- The view, and the repo-relative path each row's button opens.
local function changes_view(status: GitStatus?, err: string?): (Node, { string })
	local paths: { string } = {}
	if not status then
		return ui.node("empty", { icon = "diff", title = "Could not read changes", text = err, tone = "error" }), paths
	end
	local children = {}
	local function section(label: string, files: { GitFile }, staged: boolean)
		if #files == 0 then return end
		table.insert(children, ui.rule(`{label} ({#files})`))
		for _, file in files do
			table.insert(paths, file.path)
			local kind = file.conflict or (if staged then file.staged else file.unstaged) or ""
			local stat = if staged then file.staged_stat else file.unstaged_stat
			local name = file.path:match("[^/]+/?$") or file.path
			local facts = {}
			if stat then
				table.insert(facts, ui.text({ ui.span("+" .. stat[1], "success"), ui.span(" −" .. stat[2], "error") }))
			end
			table.insert(facts, ui.badge(kind, CHANGE_TONES[kind] or "neutral"))
			table.insert(children, ui.node("row", { justify = "between", align = "center" }, {
				ui.row({
					button(name, "open-change-" .. #paths, { variant = "quiet", title = file.path }),
					ui.node("text", { text = file.path:sub(1, #file.path - #name), tone = "muted" }),
				}),
				ui.row(facts),
			}))
		end
	end
	section("Conflicts", status.conflicts, false)
	section("Staged", status.staged, true)
	section("Changes", status.unstaged, false)
	if #paths == 0 then
		return ui.node("empty", { icon = "check", title = "No changes", text = "The working tree is clean." }), paths
	end
	table.insert(children, 1, ui.node("row", { justify = "between", align = "center" }, {
		ui.text(if #paths == 1 then "1 changed file" else `{#paths} changed files`),
		button("Open Git", "open-git", { icon = "branch" }),
	}))
	return ui.col(children), paths
end

local function scan_changes(cx: Cx, sidebar: number, target: number?, update: Update)
	local request = revision
	local started = target and project_root(cx, target, function(current, root)
		current.git:status(root):next(function(status, err, latest)
			if not latest or request ~= revision then return end
			local body, paths = changes_view(status, err)
			change_state = { pane = sidebar, root = root, paths = paths }
			update(latest, body)
		end)
	end)
	if not started then
		update(cx, ui.node("empty", { icon = "diff", title = "No project here", text = "Focus a terminal in a project." }))
	end
end

local function request_view(cx: Cx, sidebar: number, tab: number, mode: string, agent: AgentBlock?, target: number?, rows: { Row }?, just_opened: boolean)
	local function update(current: Cx, body: Node)
		if current.session:tab_of(sidebar) == tab then
			current.canvas:set(sidebar, { view = view(mode, body) })
		end
	end
	-- Covers view switches and plugin reloads.
	if mode ~= "scratch" then
		local docked = docked_scratch(cx, tab, sidebar)
		if docked then close_scratch(cx, docked) end
	end
	if mode == "history" then
		history_times(cx, agent, rows, update, just_opened)
	elseif mode == "todo" then
		if not just_opened then update(cx, todo_view(cx, agent)) end
	elseif mode == "scratch" then
		local request = revision
		local started = target and project_root(cx, target, function(current, root)
			if request ~= revision or selected[tab] ~= "scratch" or current.session:tab_of(sidebar) ~= tab then return end
			local state = scratches[tab]
			if not state or state.root ~= root or state.sidebar ~= sidebar then
				local fresh: Scratch = { root = root, sidebar = sidebar, tasks = listing[tab] == true, version = 0 }
				scratches[tab] = fresh
				state = fresh
				update(current, ui.text("Opening scratch pad…"))
			end
			if not state.tasks and not state.busy then
				local pane = dock_scratch(current, sidebar, tab, root)
				local file = if pane then current.session:read(pane, { lines = 1 }) else nil
				if type(file) == "table" and file.kind == "file" and file.dirty then
					save_scratch(current, state, root .. "/" .. SCRATCH_NAME)
				end
			end
			read_scratch(current, tab, state)
		end)
		if not started then update(cx, ui.text("Focus a terminal in a project to open its scratch pad.")) end
	elseif mode == "changes" then
		scan_changes(cx, sidebar, target, update)
	else
		scan_servers(cx, sidebar, target, update)
	end
end

local function schedule()
	if queued then return end
	queued = true
	tern.timer(120, function(cx: Cx?)
		queued = false
		if cx then refresh(cx) end
	end)
end

refresh = function(cx: Cx)
	revision += 1
	if tern.kv.get("enabled") ~= true then poll_view(nil); return end
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	if shown and shown.tab ~= tab then
		remember_width(cx)
		shown = nil
	end
	local sidebar: number? = nil
	local listed: { [number]: boolean } = {}
	for _, canvas in cx.canvas:list() do
		listed[canvas.pane] = true
		if canvas.owner ~= OWNER then continue end
		local owner_tab = cx.session:tab_of(canvas.pane)
		local layout = if owner_tab then cx.session:layout(owner_tab) else nil
		if layout and layout.root.pane == canvas.pane and #layout.floats == 0 then
			cx.layout:close(canvas.pane)
		elseif owner_tab == tab then
			if sidebar then cx.layout:close(canvas.pane) else sidebar = canvas.pane end
		end
	end
	if not tab then poll_view(nil); return end
	local agent = source(cx, tab, focused)
	if agent then preferred[tab] = agent.pane end
	local target = workspace_pane(cx, tab, focused, agent)
	-- Seeds the work pane before any focus event, e.g. right after a reload.
	if target and (target == focused or not work[tab]) then work[tab] = target end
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
		local current = shown
		if not current or current.pane ~= sidebar or not current.width then
			shown = { tab = tab, pane = sidebar, width = if width then apply_width(cx, tab, sidebar) else nil }
		end
		set_dock(cx, sidebar, agent)
		request_view(cx, sidebar, tab, mode, agent, target, rows, false)
		return
	end
	-- A canvas pane can show before its state arrives (after a restart, or just opened); it may be the sidebar,
	-- so opening now would add a second.
	for _, pane in cx.session:panes() do
		if pane.block == "tern.canvas" and pane.tab == tab and not listed[pane.pane] then
			schedule()
			return
		end
	end
	local layout = cx.session:layout(tab)
	if not layout then return end
	-- shortcut: Tern splits a leaf, not the entire tab; use a window rail if Tern exposes one.
	local pane, err = cx.canvas:open({
		title = TITLE,
		target = upper_right(layout.root), dir = "right", ratio = saved_width(), focus = false,
		view = view(mode, if mode == "history" then history_view(rows)
			elseif mode == "todo" then todo_view(cx, agent)
			elseif mode == "servers" then servers_view() else ui.col({})),
		dock = status_bar(agent),
	})
	if not pane then
		cx:toast("error", "Could not open OMP History", err)
		return
	end
	mounted[tab] = true
	shown = { tab = tab, pane = pane, width = layout_share(cx, tab, pane) }
	request_view(cx, pane, tab, mode, agent, target, rows, true)
end

local function toggle(cx: Cx)
	if tern.kv.get("enabled") == true then
		revision += 1
		remember_width(cx)
		tern.kv.set("enabled", false)
		poll_view(nil)
		for _, canvas in cx.canvas:list() do
			if canvas.owner == OWNER then
				local tab = cx.session:tab_of(canvas.pane)
				local docked = if tab then docked_scratch(cx, tab, canvas.pane) else nil
				if docked then close_scratch(cx, docked) end
				cx.layout:close(canvas.pane)
			end
		end
		shown = nil
		server_state = nil
		change_state = nil
		dock_key = nil
		table.clear(mounted)
		table.clear(scratches)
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
	render = function(): WidgetView?
		local enabled = tern.kv.get("enabled") == true
		return {
			text = "Sidebar",
			title = if enabled then "Hide OMP sidebar" else "Show OMP sidebar",
			tone = if enabled then "accent" else "muted",
			command = "plugin.omp-sidebar.toggle",
		}
	end,
})

for _, launcher in {
	{ id = "zed", label = "Zed", app = "Zed" },
	{ id = "vscode", label = "VS Code", app = "Visual Studio Code" },
	{ id = "github-desktop", label = "GitHub Desktop", app = "GitHub Desktop" },
} do
	local id = "open-" .. launcher.id
	local title = "Open project in " .. launcher.label
	tern.command({
		id = id,
		title = title,
		icon = "folder-open",
		run = function(cx: Cx) open_project(cx, launcher.label, launcher.app) end,
	})

	tern.chrome.widget(launcher.id, {
		name = "Open in " .. launcher.label,
		description = "Open the focused project in " .. launcher.label,
		icon = "folder-open",
		render = function(): WidgetView?
			return { text = launcher.label, title = title, command = "plugin.omp-sidebar." .. id }
		end,
	})
end

tern.on("window_start", refresh)
-- A window reload skips window_start for plugins that already ran it, so redraw from here too.
schedule()
tern.on("focus", function(event: { pane: number, tab: number }, cx: Cx)
	local info = cx.session:pane(event.pane)
	if info and (info.kind == "terminal" or info.kind == "agent") then work[event.tab] = event.pane end
	schedule()
end)
for _, event in { "agent_state", "agent_finished" } do
	tern.on(event, schedule)
end
tern.on("pane_closed", function(event: { pane: number })
	pending[event.pane] = nil
	local records: { [string]: Record }? = tern.kv.get("server-panes")
	local id = tostring(event.pane)
	if records and records[id] then
		records[id] = nil
		tern.kv.set("server-panes", records)
	end
	schedule()
end)
tern.on("tab_closed", function(event: { tab: number })
	mounted[event.tab] = nil
	preferred[event.tab] = nil
	if selected[event.tab] or listing[event.tab] then
		selected[event.tab] = nil
		listing[event.tab] = nil
		save_views()
	end
	scratches[event.tab] = nil
	work[event.tab] = nil
end)

-- Clicks focus the sidebar, and the Files pane follows focus, so hand focus back to the work pane.
local function refocus(cx: Cx, tab: number)
	local pane = work[tab]
	if pane and cx.session:tab_of(pane) == tab then cx.layout:focus(pane) end
end

-- Submits prompts or slash commands to the tab's omp session by pasting each into its prompt; false when it can't.
-- `cx.agents:ask` won't do: a slash command starts no turn, so Tern keeps it as the pending prompt and refuses
-- every later one.
local function paste_prompts(cx: Cx, tab: number, prompts: { string }): boolean
	local agent = source(cx, tab, nil)
	if not agent then cx:toast("error", "No OMP session in this tab"); return false end
	local surface = cx.session:surface(agent.pane, { root = "dock", nodes = 400 })
	local draft = if type(surface) == "table" then composer_text(surface.main) else nil
	if not draft then
		cx:toast("error", "OMP can't take a prompt right now")
		return false
	elseif draft ~= "" then
		-- The paste would join the draft and send both.
		cx:toast("error", "OMP's prompt has a draft", "Send or clear it, then try again.")
		return false
	end
	local keys = {}
	for _, prompt in prompts do
		-- Bracketed, so the text lands whole; control characters could end the paste early.
		table.insert(keys, "\27[200~" .. (prompt:gsub("%c", " ")) .. "\27[201~\r")
	end
	cx:run(agent.pane, table.concat(keys))
	return true
end

local function send_task(cx: Cx, tab: number, state: Scratch, version: number?, line: number?)
	local scan = state.scan
	if not scan or version ~= state.version then return end
	for _, task in scan.open do
		if task.line == line then
			paste_prompts(cx, tab, { task.label })
			return
		end
	end
end

-- Adds the pad's open tasks that OMP's todo list lacks, under a Scratch phase.
local function push_tasks(cx: Cx, tab: number, state: Scratch)
	local scan = state.scan
	local agent = source(cx, tab, nil)
	if not scan or not agent then cx:toast("error", "No OMP session in this tab"); return end
	local have: { [string]: boolean } = {}
	for _, phase in omp_phases(cx, agent.pane) do
		for _, item in phase.items or {} do
			if type(item.text) == "string" then have[item.text:lower()] = true end
		end
	end
	local commands = {}
	for _, task in scan.open do
		local key = task.label:lower()
		if not have[key] then
			have[key] = true
			table.insert(commands, "/todo append Scratch " .. quoted(task.label))
		end
	end
	if #commands == 0 then
		cx:toast("info", "Nothing to add", "OMP's todo list already has every open task.")
	elseif paste_prompts(cx, tab, commands) then
		cx:toast("success", if #commands == 1 then "Added 1 task to OMP's todo list" else `Added {#commands} tasks to OMP's todo list`)
	end
end

-- Appends OMP's unfinished todos that the pad lacks as open tasks.
local function pull_tasks(cx: Cx, tab: number, state: Scratch)
	local scan = state.scan
	local agent = source(cx, tab, nil)
	if not scan or not agent then cx:toast("error", "No OMP session in this tab"); return end
	local have: { [string]: boolean } = {}
	for _, task in scan.open do have[task.label:lower()] = true end
	local lines = {}
	for _, phase in omp_phases(cx, agent.pane) do
		for _, item in phase.items or {} do
			local text = if type(item.text) == "string" then item.text else ""
			if text ~= "" and item.status ~= "done" and item.status ~= "dropped" and not have[text:lower()] then
				have[text:lower()] = true
				table.insert(lines, "- [ ] " .. text)
			end
		end
	end
	if #lines == 0 then
		cx:toast("info", "Nothing to save", "OMP has no unfinished todos the pad lacks.")
	else
		scratch_action(cx, tab, state, "scratch-append", table.concat(lines, "\n"))
	end
end

tern.on("canvas_action", function(event: CanvasAction, cx: Cx): boolean
	if event.owner ~= OWNER then return false end
	local tab = cx.session:tab_of(event.pane)
	if not tab then return false end
	if event.act == "hide-sidebar" then
		toggle(cx)
	elseif event.act == "focus-omp" then
		local agent = source(cx, tab, cx.session:focused())
		if agent then cx.layout:focus(agent.pane) end
	elseif event.act == "stop-omp" then
		local agent = source(cx, tab, nil)
		if agent then cx.agents:interrupt(agent.pane) end
		refocus(cx, tab)
	-- A bare `/todo done` would close every item.
	elseif event.act == "todo-done" and event.value and event.value:find("%S") then
		paste_prompts(cx, tab, { "/todo done " .. event.value })
		refocus(cx, tab)
	elseif event.act == "todo-add" then
		cx:prompt({ placeholder = "New todo", icon = "plus", action = "add" }):next(function(text, _err, current)
			if not current or not text or not text:find("%S") then return end
			-- One quoted argument appends to the last phase.
			paste_prompts(current, tab, { "/todo append " .. quoted(text) })
			refocus(current, tab)
		end)
	elseif event.act:match("^select%-") then
		selected[tab] = event.act:sub(8)
		save_views()
		server_state = nil
		-- Scratch moves focus into its editor itself.
		if selected[tab] ~= "scratch" then refocus(cx, tab) end
		refresh(cx)
	elseif selected[tab] == "servers" then
		if event.act == "servers-refresh" then
			refocus(cx, tab)
			refresh(cx)
			return true
		end
		local handled = server_action(cx, event)
		-- Show deliberately focuses the server's output.
		if handled and not event.act:match("^show%-output") then refocus(cx, tab) end
		return handled
	elseif selected[tab] == "changes" then
		local state = change_state
		if not state or state.pane ~= event.pane then return false end
		if event.act == "open-git" then
			cx.git:open(state.root):next(function(_pane, err, current)
				if err and current then current:toast("error", "Could not open Git", err) end
			end)
			return true
		end
		local path = state.paths[tonumber(event.act:match("^open%-change%-(%d+)$")) or 0]
		if not path then return false end
		local full = state.root .. "/" .. path
		if tern.fs.exists(full) then cx:open(full) else cx:toast("info", "That file is gone", path) end
	elseif selected[tab] == "scratch" then
		local state = scratches[tab]
		if not state or state.sidebar ~= event.pane then return false end
		local version, line = event.act:match("^scratch%-send%-(%d+)%-(%d+)$")
		if version then
			send_task(cx, tab, state, tonumber(version), tonumber(line))
			return true
		elseif event.act == "scratch-push" then
			push_tasks(cx, tab, state)
			return true
		elseif event.act == "scratch-pull" then
			pull_tasks(cx, tab, state)
			return true
		elseif event.act == "scratch-add" then
			cx:prompt({ placeholder = "New task", icon = "plus", action = "add" }):next(function(text, _err, current)
				local task = if text then text:gsub("%c", " "):match("^%s*(.-)%s*$") else nil
				if not current or not task or task == "" or scratches[tab] ~= state then return end
				scratch_action(current, tab, state, "scratch-append", "- [ ] " .. task)
				-- In the pad the caret stays in the editor.
				if state.tasks then refocus(current, tab) end
			end)
			return true
		end
		return scratch_action(cx, tab, state, event.act)
	else
		return false
	end
	return true
end)
