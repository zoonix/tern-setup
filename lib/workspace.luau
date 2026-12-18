--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")
local Servers = require("./servers")
local Runs = require("./runs")

type Cx = WindowCx
local storage = "project-workspaces"
local request = 0

-- Store named branches: JSON cannot represent TabSpec's mixed numeric and string keys.
local function inventory(cx: Cx, tab: number, root: string, snapshot: any, selected: { [string]: boolean? })
	local managed = tern.kv.get("server-panes") or {}
	local running = tern.kv.get("run-panes") or {}
	local host = cx.hosts:current()
	local agents: { [number]: boolean } = {}
	for _, agent in cx.agents:list() do agents[agent.pane] = true end
	local busy: { [string]: boolean } = {}
	local function tree(node: TabTree): any
		local id = node.pane
		if id then
			if not table.find(host.panes, id) or managed[tostring(id)] then return nil end
			local info = cx.session:pane(id)
			if not info or info.exited or info.error or (info.kind ~= "agent" and info.kind ~= "terminal") then return nil end
			local token = running[tostring(id)]
			if token then busy[token] = true; return nil end
			if not info.cwd or info.cwd:sub(1, 1) ~= "/" then return nil end
			return { pane = id, cwd = info.cwd, agent = info.kind == "agent" or agents[id] == true }
		end
		local left, right = tree(node[1]), tree(node[2])
		if not left or not right then return left or right end
		return { split = node.split, ratio = node.ratio or 0.5, left = left, right = right }
	end
	local tabs = {}
	local all = cx.session:tabs()
	local session: number? = nil
	for _, item in all do if item.id == tab then session = item.session; break end end
	for _, item in all do
		if item.session ~= session then continue end
		local layout = cx.session:layout(item.id)
		local branch = if layout then tree(layout.root) else nil
		if branch then table.insert(tabs, { tree = branch, name = item.name or "" }) end
	end
	local configs, runs = {}, {}
	for _, run in Runs.list(root) do
		local token = Runs.token(root, run)
		if not snapshot then table.insert(runs, { id = token, name = run.name })
		elseif selected[token] and not busy[token] then configs[token] = run end
	end
	return { root = root, tabs = tabs, snapshot = snapshot, selected = selected, configs = configs, runs = runs,
		scripts = if not snapshot then Servers.workspace_scripts(cx, root) else nil, busy = busy }
end

local function spec(tree: any): TabSpec
	if tree.split then
		return { split = tree.split, ratio = tree.ratio, spec(tree.left), spec(tree.right) }
	end
	return { launch = { cwd = tree.cwd, command = tree.command } }
end

local function restore(cx: Cx, root: string, result: any)
	local opened, skipped = 0, result.skipped
	for _, item in result.tabs do
		local tab = spec(item.tree)
		if item.name ~= "" then tab.name = item.name end
		local id, err = cx.layout:tab(tab, { focus = opened == 0 })
		if id then opened += 1 end
		if err or not id then skipped += 1 end
	end
	Servers.restore_scripts(cx, root, result.scripts)
	for _, run in result.runs do
		Runs.launch(cx, run.id, { cwd = run.cwd, command = run.command }, true)
	end
	local servers = #result.runs + #result.scripts
	cx:toast("info", `Workspace · {opened} new tabs · {servers} server requests`,
		if skipped > 0 then `{skipped} changed, busy or unavailable. Check the saved workspace.` else "Existing panes were left open.")
end

local function show(cx: Cx)
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	local target = if tab then Sidebar.workspace_pane(cx, tab, focused, Agents.source(cx, tab, nil)) else nil
	local cwd = Sidebar.local_cwd(cx, target)
	if not tab or not target or not cwd or not Sidebar.local_host(cx.hosts:current()) then
		cx:toast("info", "Focus a local project terminal first.")
		return
	end
	request += 1
	local serial, host = request, cx.hosts:current().id
	local function active(current: Cx): boolean
		local machine = current.hosts:current()
		return serial == request and machine.id == host and Sidebar.local_host(machine) and current.session:focused() == focused
			and current.session:tab_of(target) == tab and Sidebar.local_cwd(current, target) == cwd
	end
	Sidebar.project_root(cx, target, function(current, origin, err)
		if not active(current) then return end
		if not origin then current:toast("error", "Could not resolve project", err); return end
		local saved = tern.kv.get(storage) or {}
		local items: { PickItem } = { { label = if saved[origin] then "Replace this project's snapshot" else "Save this project", detail = origin, save = true } }
		local roots = {}
		for root in saved do table.insert(roots, root) end
		table.sort(roots)
		for _, root in roots do
			local item = saved[root]
			table.insert(items, { label = root, group = "Restore", root = root,
				detail = `{item.agents} agents · {item.shells} terminals · {#item.options} servers` })
		end
		current:pick({ placeholder = "Project workspaces", items = items }):next(function(choice, _, after)
			if not after or not choice or not active(after) then return end
			local root = choice.root or origin
			local prior = saved[root]
			local snapshot = if choice.save then nil else prior
			local selected: { [string]: boolean? } = {}
			local function unchanged(latest: Cx): boolean
				if not active(latest) then return false end
				local now = (tern.kv.get(storage) or {})[root]
				if (now and now.version) == (prior and prior.version) then return true end
				latest:toast("info", "Workspace changed. Open it again.")
				return false
			end
			local function apply(latest: Cx)
				local function payload(context: Cx): string
					local data: any = inventory(context, tab, root, snapshot, selected)
					data.origin = origin
					return tern.json.encode(data)
				end
				local input = payload(latest)
				local started = Sidebar.local_helper({ "/usr/bin/python3", "-B", "workspace.py", cwd }, input, function(fresh, result)
					if not unchanged(fresh) then return end
					if not result or result.error then fresh:toast("error", (result and result.error) or "Could not prepare the workspace."); return end
					if payload(fresh) ~= input then fresh:toast("info", "Panes or configurations changed. Try again."); return end
					if snapshot then restore(fresh, root, result); return end
					local all = tern.kv.get(storage) or {}
					all[root] = result.snapshot
					tern.kv.set(storage, all)
					fresh:toast("success", "Workspace saved", if result.skipped > 0 then `{result.skipped} agents without saved OMP sessions skipped.` else root)
				end, 30000)
				if not started then latest:toast("error", "Could not start workspace lookup.") end
			end
			if not unchanged(after) then return end
			if choice.save and not prior then apply(after); return end
			local function review(context: Cx, count: number)
				local options: { PickItem } = if choice.save then { { label = "Cancel" }, { label = "Replace snapshot", apply = true } }
					else { { label = if count == 0 then "Restore without starting servers" else `Restore and start {count} selected servers`, apply = true } }
				if snapshot then
					for _, option in snapshot.options do
						table.insert(options, { label = Sidebar.clip(option.name, 140), token = option.id, current = selected[option.id] == true,
							group = "Toggle servers to start", detail = if option.version then "Script" else "Run configuration" })
					end
					table.insert(options, { label = "Forget snapshot…", group = "Manage", forget = true })
				end
				context:pick({ placeholder = root, items = options }):next(function(action, _, latest)
					if not action or not latest or not unchanged(latest) then return end
					if action.apply then apply(latest)
					elseif action.token then
						local checked = selected[action.token]
						selected[action.token] = if checked then nil else true
						review(latest, count + (if checked then -1 else 1))
					elseif action.forget then
						latest:pick({ placeholder = root, items = { { label = "Cancel" }, { label = "Forget snapshot", confirm = true } } }):next(function(answer, _, fresh)
							if not fresh or not answer or not answer.confirm or not unchanged(fresh) then return end
							local all = tern.kv.get(storage)
							all[root] = nil
							tern.kv.set(storage, all)
						end)
					end
				end)
			end
			review(after, 0)
		end)
	end)
end

tern.command({ id = "workspaces", title = "Save or restore project workspace", icon = "sidebar", run = show })
return { show = show }
