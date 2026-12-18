--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")
local M = {}

type Activity = { root: string, at: number, label: string }
local recent: { Activity } = {}
local request = 0

local runners: { [string]: boolean } = { pytest = true, jest = true, vitest = true }
local packages: { [string]: boolean } = { npm = true, yarn = true, pnpm = true, bun = true }
local tools: { [string]: boolean } = { cargo = true, go = true, swift = true, dotnet = true, make = true }

-- A compound command has one exit status for the whole line, not the test runner.
local function runner(line: string): string?
	if line:find("[;&|`\r\n]") or line:find("$(", 1, true) then return nil end
	local program, arg, sub = line:match("^%s*(%S+)%s*(%S*)%s*(%S*)")
	if not program or not arg or not sub then return nil end
	local name = program:match("^.*/([^/]*)$") or program
	if name == "uv" and arg == "run" and runners[sub] then return sub end
	if (name == "npx" or name == "bunx") and runners[arg] then return arg end
	if runners[name] then return name end
	if name:match("^python[%d.]*$") and arg == "-m" and (sub == "pytest" or sub == "unittest") then return sub end
	if packages[name] and (arg == "test" or (arg == "run" and sub == "test")) then return name .. " test" end
	if tools[name] and arg == "test" then return name .. " test" end
	if name == "node" and arg == "--test" then return "node --test" end
	return nil
end

function M.finished(cx: WindowCx, event: AgentFinishedEvent | CommandFinishedEvent)
	local result: string? = (event :: AgentFinishedEvent).result
	local label: string
	if result then
		label = `Agent #{event.pane} · {result}`
	else
		local command = event :: CommandFinishedEvent
		local name = runner(command.line)
		if not name then return end
		local outcome = if command.status == 0 then "exit 0" else `failed (exit {command.status})`
		label = `Tests · {name} · {outcome} · pane #{event.pane}`
	end
	local cwd = Sidebar.local_cwd(cx, event.pane)
	if not cwd then return end
	-- Keep arrival order even if project lookups finish in reverse order.
	local entry: Activity = { root = cwd, at = os.time(), label = label }
	if #recent == 100 then table.remove(recent, 1) end
	table.insert(recent, entry)
	Sidebar.project_root(cx, event.pane, function(_, root)
		if root then entry.root = root end
	end)
end

local function display(cx: WindowCx, root: string, snapshot: any)
	local items: { PickItem } = {}
	local function add(at: number, label: string)
		local stamp = os.date("%Y-%m-%d %H:%M:%S", at) :: string
		table.insert(items, { group = stamp:sub(1, 10), label = stamp:sub(12) .. " · " .. Sidebar.clip(label, 280),
			at = at, order = #items })
	end
	for i = #recent, 1, -1 do
		local entry = recent[i]
		if entry.root == root then add(entry.at, entry.label) end
	end
	if snapshot then
		for _, entry in snapshot.rows do add(entry.at, entry.label) end
	end
	local status = if not snapshot then " · Git and CI unavailable" elseif not snapshot.ci then " · CI unavailable" else ""
	if #items == 0 then cx:toast("info", "No project activity yet" .. status); return end
	table.sort(items, function(a: PickItem, b: PickItem) return if a.at == b.at then a.order < b.order else a.at > b.at end)
	local folder = Sidebar.clip(root:match("[^/]+$") or root, 48)
	cx:pick({ items = items, placeholder = `Activity · {folder}{status}`, icon = "history", action = "close" })
end

local function workspace(cx: WindowCx, tab: number, focused: number): number?
	return Sidebar.workspace_pane(cx, tab, focused, Agents.source(cx, tab, focused))
end

function M.show(cx: WindowCx)
	request += 1
	local id = request
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	local pane = if tab and focused then workspace(cx, tab, focused) else nil
	local cwd = Sidebar.local_cwd(cx, pane)
	if not focused or not tab or not pane or not cwd then cx:toast("info", "Focus a local project to see activity."); return end
	local function current(now: WindowCx): boolean
		return request == id and now.session:focused() == focused and now.session:tab_of(focused) == tab
			and workspace(now, tab, focused) == pane and Sidebar.local_cwd(now, pane) == cwd
	end
	Sidebar.project_root(cx, pane, function(now, root, err)
		if not current(now) then return end
		if not root then now:toast("error", Sidebar.clip(err or "Could not resolve project", 512)); return end
		local function done(latest: WindowCx, snapshot: any)
			local project = Sidebar.roots[cwd]
			if current(latest) and (not project or project.path == root) then display(latest, root, snapshot) end
		end
		local known = Sidebar.roots[cwd]
		if known and not known.git then display(now, root, nil); return end
		if not Sidebar.local_helper({ "/usr/bin/python3", "timeline.py", root }, "", done) then display(now, root, nil) end
	end)
end

tern.command({ id = "timeline", title = "Show project activity timeline", icon = "history", run = M.show })
return M
