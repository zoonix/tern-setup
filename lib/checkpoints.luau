--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")

type Cx = WindowCx
type Mark = { session: string, role: string, token: string, name: string }

return function(cx: Cx, target: number, cwd: string, active: (Cx) -> boolean,
	read: (Cx, string, boolean) -> (), fork: (Cx, any) -> (), text: string?, prompt: boolean?)
	local function request(current: Cx, args: { string }, done: (Cx, any) -> ())
		local started = Sidebar.local_helper({ "/usr/bin/python3", "-B", "checkpoints.py", cwd, table.unpack(args) }, "", function(latest, result)
			if not active(latest) then return end
			if not result or result.error then
				latest:toast("error", if result then result.error else "Could not read the checkpoint.")
				return
			end
			done(latest, result)
		end, 15000)
		if not started then current:toast("error", "Could not start checkpoint lookup.") end
	end
	local function storage(root: string): string
		return "history-checkpoints:" .. tern.sha256(root)
	end
	if text then
		local body = if prompt then text:gsub(utf8.char(0xF03E) .. "%s*#%d+", "") else Agents.reply_text(text)
		local digest = tern.sha256((body:gsub("%s+$", "")))
		cx:prompt({ placeholder = "Checkpoint name", action = "bookmark" }):next(function(input, _, current)
			if not input or not current or not active(current) then return end
			local name = input:match("^%s*(.-)%s*$") or ""
			if name == "" or #name > 160 then current:toast("info", "Use a name of 1–160 bytes."); return end
			request(current, { "mark", tostring(target), if prompt then "user" else "assistant", digest }, function(latest, result)
				local key = storage(result.root)
				local marks: { Mark } = tern.kv.get(key) or {}
				for i, mark in marks do
					if mark.session == result.session and mark.token == result.token then table.remove(marks, i); break end
				end
				table.insert(marks, 1, { session = result.session, role = result.role, token = result.token, name = name })
				tern.kv.set(key, marks)
				latest:toast("success", "Checkpoint saved", name)
				Sidebar.refresh(latest)
			end)
		end)
		return
	end
	Sidebar.project_root(cx, target, function(current, root, err)
		if not active(current) then return end
		if not root then current:toast("error", "Could not find the project", err); return end
		local key = storage(root)
		local marks: { Mark } = tern.kv.get(key) or {}
		if #marks == 0 then current:toast("info", "Use the bookmark on a History message to save a checkpoint."); return end
		local items: { PickItem } = {}
		for i, mark in marks do
			table.insert(items, { label = mark.name, detail = (if mark.role == "user" then "Prompt" else "Reply") .. " · " .. mark.token:sub(1, 8), index = i })
		end
		current:pick({ placeholder = "Project checkpoints", items = items }):next(function(choice, _, after)
			if not choice or not after or not active(after) then return end
			local mark = marks[choice.index]
			after:pick({ placeholder = mark.name, items = {
				{ label = "Read bookmarked message", op = "read" }, { label = "Fork through this message", op = "fork" },
				{ label = "Remove checkpoint", op = "remove" },
			} }):next(function(action, _, latest)
				if not action or not latest or not active(latest) then return end
				local function find(): ({ Mark }, number?)
					local saved: { Mark } = tern.kv.get(key) or {}
					for i, item in saved do
						if item.session == mark.session and item.token == mark.token and item.name == mark.name then return saved, i end
					end
					return saved, nil
				end
				if action.op == "remove" then
					local saved, i = find()
					if not i then return end
					table.remove(saved, i)
					tern.kv.set(key, if #saved > 0 then saved else nil)
					latest:toast("success", "Checkpoint removed")
					Sidebar.refresh(latest)
					return
				end
				request(latest, { action.op, mark.session, mark.role, mark.token }, function(fresh, result)
					local _, i = find()
					if not i or result.root ~= root then fresh:toast("info", "Checkpoint changed. Try again."); return end
					if action.op == "fork" then fork(fresh, result) else read(fresh, result.text, mark.role == "user") end
				end)
			end)
		end)
	end)
end
