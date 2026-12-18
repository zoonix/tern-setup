--!strict
local Sidebar = require("./sidebar")

type Cx = WindowCx
export type Config = { [string]: string }
local M = {}
local request = 0

local function key(root: string): string
	return "server-runs:" .. tern.sha256(root)
end

function M.list(root: string): { Config }
	return tern.kv.get(key(root)) or {}
end

function M.token(root: string, run: Config): string
	return tern.sha256(table.concat({ root, run.name, run.command, run.args, run.cwd, run.env }, "\0"))
end

-- Only remember the configuration fingerprint, never another copy of the environment.
function M.launch(cx: Cx, token: string, launch: Launch, background: boolean)
	local pane = cx.layout:new_tab(launch, { focus = not background })
	if not pane then cx:toast("error", "Could not open the run terminal."); return end
	local active = tern.kv.get("run-panes") or {}
	active[tostring(pane)] = token
	tern.kv.set("run-panes", active)
end

local fields = {
	{ "name", "Name", "Configuration name" },
	{ "command", "Command", "Executable only · npm or ./bin/dev" },
	{ "args", "Arguments", 'Space-separated · run dev -- --title "My app"' },
	{ "cwd", "Working directory", "Project-relative directory · . for project root" },
	{ "env", "Environment", 'Plain text, not secrets · PORT=3000 TITLE="My app"' },
}

function M.action(cx: Cx, event: CanvasAction, root: string, cwd: string, visible: (Cx, boolean) -> boolean)
	local act = event.act
	local adding = act == "runs-add"
	if not adding and act ~= "runs-edit" and act ~= "runs-run" and act ~= "runs-delete" then return end
	request += 1
	local serial = request
	local function snapshot(current: Cx): ({ Config }?, number)
		if serial ~= request or not visible(current, false) then return nil, 0 end
		local runs = M.list(root)
		if adding then
			if event.value == tern.sha256(root) then return runs, 0 end
		else
			for i, run in runs do
				if event.value == M.token(root, run) then return runs, i end
			end
		end
		visible(current, true)
		current:toast("info", "Run configuration changed. Try again.")
		return nil, 0
	end
	local initial, index = snapshot(cx)
	if not initial then return end
	local draft: Config = if adding then { name = "", command = "", args = "", cwd = ".", env = "" }
		elseif act == "runs-edit" then table.clone(initial[index]) else initial[index]
	local edit: (Cx) -> ()
	local function finish(current: Cx)
		local deleting = act == "runs-delete"
		local input = if deleting then "" else tern.json.encode(draft)
		local operation = if deleting then "delete" elseif act == "runs-run" then "run" else "save"
		local argv = { "/usr/bin/python3", "-B", "runs.py", cwd, root, operation }
		local started = Sidebar.local_helper(argv, input, function(latest, result)
			local runs, position = snapshot(latest)
			if not runs then return end
			if not result or result.error or result.root ~= root then
				latest:toast("error", (result and result.error) or "Could not verify the project.")
				if result and result.root == root and (adding or act == "runs-edit") then edit(latest) end
				return
			end
			if act == "runs-run" then
				if not Sidebar.local_host(latest.hosts:current()) then return end
				M.launch(latest, M.token(root, draft), { cwd = result.cwd, command = result.command }, false)
				return
			end
			if deleting then
				table.remove(runs, position)
			else
				for i, run in runs do
					if i ~= position and run.name == draft.name then
						latest:toast("error", "Choose a different configuration name.")
						edit(latest)
						return
					end
				end
				if adding then table.insert(runs, 1, draft); Sidebar.offset = 0 else runs[position] = draft end
			end
			tern.kv.set(key(root), if #runs > 0 then runs else nil)
			visible(latest, true)
		end)
		if not started then current:toast("error", "Could not validate the run configuration.") end
	end
	local function prompt(current: Cx, field: { string }, next_step: (Cx) -> ())
		local id, label, hint = field[1], field[2], field[3]
		current:prompt({ value = draft[id], placeholder = hint, action = "set " .. label:lower() }):next(function(input, _, latest)
			if not input or not latest or not snapshot(latest) then return end
			if id == "name" or id == "command" then input = input:match("^%s*(.-)%s*$") or "" end
			draft[id] = if id == "cwd" and input == "" then "." else input
			next_step(latest)
		end)
	end
	edit = function(current: Cx)
		local items: { PickItem } = { { label = "Save configuration", save = true } }
		for _, field in fields do
			local id, label = field[1], field[2]
			local value = draft[id]
			local detail = if value == "" then "Not set" elseif id == "env" then "Set · plain text" else Sidebar.clip(value, 120)
			table.insert(items, { label = label, detail = detail, field = id })
		end
		current:pick({ placeholder = "Edit run configuration · Esc discards changes", items = items }):next(function(item, _, latest)
			if not item or not latest or not snapshot(latest) then return end
			if item.save then finish(latest); return end
			for _, field in fields do
				if item.field == field[1] then prompt(latest, field, edit); return end
			end
		end)
	end
	if adding then
		prompt(cx, fields[1], function(current) prompt(current, fields[2], edit) end)
	elseif act == "runs-edit" then
		edit(cx)
	elseif act == "runs-delete" then
		cx:pick({ placeholder = "Delete run configuration?", items = {
			{ label = "Cancel" }, { label = "Delete · " .. Sidebar.clip(draft.name, 120), delete = true },
		} }):next(function(item, _, latest)
			if item and item.delete and latest and snapshot(latest) then finish(latest) end
		end)
	else
		finish(cx)
	end
end

return M
