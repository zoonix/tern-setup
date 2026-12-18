--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")
local Scratch = require("./scratch")

type Cx = WindowCx
local ui = tern.ui
local M = {}

export type Row = { prompt: string, reply: string? }

type HistoryMessage = { text: string, prompt: boolean, match: number? }
type History = {
	generation: number, tail: string?, watching: boolean?,
	pane: number, query: string?, results: { HistoryMessage }?, visible: { [string]: HistoryMessage },
	expanded: HistoryMessage?, page: number,
}

local generation = 0
function M.new(pane: number): History
	generation += 1
	return { pane = pane, generation = generation, visible = {}, page = 0 }
end
M.state = M.new(0)

-- Search once per query, not on each focus, timestamp or agent update.

function M.search(messages: { AgentMessage }, query: string): { HistoryMessage }
	local matches = {}
	local needle = query:lower()
	for i = #messages, 1, -1 do
		local message = messages[i]
		local at = message.text:lower():find(needle, 1, true)
		if at and message.text ~= "" then
			table.insert(matches, { text = message.text, prompt = message.role == "user", match = at })
		end
	end
	return matches
end

-- Tern doesn't expose a conversation ID. Compare a small tail, including replies
-- so resuming another conversation with the same last prompt still invalidates it.
local PROBE = 8
local function signature(messages: { AgentMessage }): string
	local parts = {}
	for i = math.max(1, #messages - PROBE + 1), #messages do
		local message = messages[i]
		table.insert(parts, message.role .. tern.sha256(message.text))
	end
	return table.concat(parts)
end

local function changed(cx: Cx, state: History): boolean
	return state.tail ~= signature(cx.agents:transcript(state.pane, { last = PROBE }))
end

-- Idle /new and /resume need not emit an agent state event.
local function watch(state: History, delay: number?)
	if state.watching then return end
	state.watching = true
	tern.timer(delay or 1500, function(current: Cx?)
		state.watching = nil
		local shown = Sidebar.shown
		if not current or state ~= M.state or not shown or Sidebar.selected[shown.tab] ~= "history"
			or current.session:tab_of(shown.pane) ~= shown.tab or current.session:tab_of(state.pane) ~= shown.tab then return end
		if changed(current, state) then Sidebar.refresh(current) else watch(state) end
	end)
end

function M.read(cx: Cx, agent: AgentBlock?): { Row }?
	if not agent then return nil end
	local state = M.state
	if state.pane == agent.pane and (state.results or state.expanded) and not changed(cx, state) then
		watch(state)
		return {}
	end
	local messages = cx.agents:transcript(agent.pane, { last = 60 })
	local tail = signature(messages)
	local opening = state.pane ~= agent.pane or state.tail ~= tail
	if opening then
		state = M.new(agent.pane)
		state.tail = tail
		M.state = state
		Sidebar.offset = 0
	end
	-- Working agents emit state changes; avoid polling a streaming reply unless nothing has arrived yet.
	local empty = opening and #messages == 0
	if agent.state == "idle" or empty then watch(state, if empty then 500 else nil) end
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

local function save_message(cx: Cx, agent: AgentBlock, message: HistoryMessage)
	local state = M.state
	Sidebar.project_root(cx, agent.pane, function(current, root, reason)
		if state ~= M.state then return end
		if changed(current, state) then Sidebar.refresh(current); return end
		if not root then current:toast("error", "Could not find the agent's project", reason); return end
		-- Quote every line so sample checklists never become actionable tasks.
		local author = if message.prompt then "You" else "OMP"
		local body = message.text:gsub("\r\n?", "\n"):gsub("\n", "\n> ")
		Scratch.append(current, root, `> **{author}**\n> {body}`)
	end)
end

-- Stay under the canvas byte limit even when JSON escapes every character.
M.READER_BYTES = 24000

local function history_message(message: HistoryMessage, cwd: string?, time: any): Node
	local text, prompt = message.text, message.prompt
	local id = `{M.state.generation}-{if prompt then "p" else "r"}-{tern.sha256(text)}`
	M.state.visible[id] = message
	local target = (if prompt then " · Prompt: " else " · Reply: ") .. Sidebar.clip(text, 48):gsub("%s+", " ")
	local actions = {
		{ act = "history-copy-" .. id, icon = "copy", title = "Copy full text" .. target },
		{ act = "history-note-" .. id, icon = "file", title = "Save as Scratch note" .. target },
	}
	if prompt then
		table.insert(actions, { act = "history-reuse-" .. id, icon = "arrow-left", title = "Reuse in OMP without sending" .. target })
	end
	local part = text
	if M.state.expanded then
		local first = utf8.offset(text, 0, M.state.page * M.READER_BYTES + 1) or 1
		local last = utf8.offset(text, 0, math.min(#text, (M.state.page + 1) * M.READER_BYTES) + 1) or #text + 1
		part = text:sub(first, last - 1)
	else
		local limit = if message.match then 600 elseif prompt then 1000 else 8000
		if #text > limit then
			local start = math.max(1, (message.match or 1) - 100)
			local first = utf8.offset(text, 0, start) or 1
			part = (if first > 1 then "…" else "") .. Sidebar.clip(text:sub(first, first + limit + 3), limit)
			table.insert(actions, { act = "history-expand-" .. id, icon = "expand", title = "Read full message" .. target })
		end
	end
	return ui.node("message", {
		side = if prompt then "end" else nil, author = if prompt then nil else "omp",
		time = if type(time) == "string" then time else nil, actions = actions,
		reveal = if prompt then nil else "always",
	}, { if prompt or message.match or #text > M.READER_BYTES then ui.text(part)
		else ui.md(part, { cwd = cwd, run = false }) })
end

function M.view(rows: { Row }?, cwd: string?, times: { any }?): Node
	table.clear(M.state.visible)
	local sessions = Sidebar.button("Project sessions", "history-sessions", { title = "Find, pin or resume a local OMP conversation" })
	if not rows then return ui.col({ ui.row({ sessions }), Sidebar.no_session() }) end
	if cwd == "" then cwd = nil end
	local expanded = M.state.expanded
	if expanded then
		local controls = { Sidebar.button("Back", "history-back") }
		local pages = math.ceil(#expanded.text / M.READER_BYTES)
		if pages > 1 then
			table.insert(controls, Sidebar.button("Previous", "history-prev", { disabled = M.state.page == 0 }))
			table.insert(controls, ui.text(`{M.state.page + 1}/{pages}`))
			table.insert(controls, Sidebar.button("Next", "history-next", { disabled = M.state.page + 1 >= pages }))
		end
		return ui.col({ ui.row(controls), history_message(expanded, cwd, nil) })
	end
	local results = M.state.results
	local tools = { Sidebar.button("Search", "history-search", { icon = "search", title = "Search the latest 1,000 messages" }) }
	if results then table.insert(tools, Sidebar.button("Clear", "history-clear")) end
	table.insert(tools, sessions)
	local children = { ui.node("row", { wrap = true, gap = "xs" }, tools) }
	if results then
		local count = if #results == 1 then "1 match" else `{#results} matches`
		table.insert(children, ui.text(`{count} · {Sidebar.clip(M.state.query or "", 64)}`))
		Sidebar.clamp_page(#results)
		Sidebar.pagination(children, #results)
		for i = Sidebar.offset + 1, math.min(#results, Sidebar.offset + Sidebar.PAGE) do
			table.insert(children, history_message(results[i], cwd, nil))
		end
	else
		if #rows == 0 then table.insert(children, ui.node("empty", { icon = "message", title = "No prompts yet" })) end
		for i, row in rows do
			table.insert(children, history_message({ text = row.prompt, prompt = true }, cwd, times and times[i]))
			if row.reply then table.insert(children, history_message({ text = row.reply, prompt = false }, cwd, nil)) end
		end
	end
	return ui.col(children)
end

local history_cache: { key: string, times: { any }?, expires: number }? = nil
local history_pending: string? = nil

function M.times(cx: Cx, agent: AgentBlock?, rows: { Row }?, update: Sidebar.Update, just_opened: boolean)
	local cwd = if agent then agent.cwd else nil
	if not agent or not rows or #rows == 0 or not Sidebar.is_local(cx, agent.pane) then
		if not just_opened then update(cx, M.view(rows, cwd)) end
		return
	end
	local hashes = {}
	for i, row in rows do
		-- Tern flattens attached images into numbered image glyphs in transcript text.
		local text = row.prompt:gsub(utf8.char(0xF03E) .. "%s*#%d+", ""):gsub("%s+$", "")
		hashes[i] = tern.sha256(text)
	end
	local request = M.state.generation
	local key = tostring(request) .. ":" .. table.concat(hashes)
	local cache = history_cache
	if cache and cache.key == key and cache.expires > tern.now() then
		update(cx, M.view(rows, cwd, cache.times))
		return
	end
	if not just_opened then update(cx, M.view(rows, cwd)) end
	if history_pending == key then return end
	history_pending = key
	local started = pcall(function()
		tern.process.run({ "/usr/bin/python3", "prompt-times.py", tostring(agent.pane), tern.plugin.data }, {
			stdin = tern.json.encode(hashes), timeout_ms = 2500,
		}, function(result: ProcessResult, current: Cx?)
			if history_pending ~= key then return end
			history_pending = nil
			if not current or M.state.generation ~= request then return end
			-- Don't start a process/refresh loop while the reply is streaming.
			if agent.state == "working" and changed(current, M.state) then return end
			local times
			if result.status == 0 then
				local ok, decoded = pcall(tern.json.decode, result.stdout)
				if ok and type(decoded) == "table" then times = decoded end
			end
			history_cache = { key = key, times = times, expires = tern.now() + (if times and times[1] and type(times[1]) == "string" then 60000 else 3000) }
			Sidebar.refresh(current)
		end)
	end)
	if not started then history_pending = nil end
end

local function reuse(cx: Cx, agent: AgentBlock, text: string)
	if Agents.paste_prompts(cx, agent, { text }, true) then Agents.focus(cx, agent.pane) end
end

function M.latest(cx: Cx, agent: AgentBlock, prompt: boolean)
	local messages = cx.agents:transcript(agent.pane, { last = 1000 })
	local pending = agent.state ~= "idle"
	for i = #messages, 1, -1 do
		local message = messages[i]
		if message.role == "user" then
			if prompt then
				if not message.text:find("%S") then break end
				reuse(cx, agent, message.text)
				return
			end
			pending = false
		elseif not prompt and not pending and message.text:find("%S") then
			cx:copy(message.text)
			cx:toast("success", "OMP reply copied")
			return
		end
	end
	cx:toast("info", if prompt then "No prompt to reuse." else "No completed OMP reply to copy.")
end

local session_request = 0

local function project_sessions(cx: Cx, tab: number, agent: AgentBlock?)
	local target = if agent then agent.pane else Sidebar.workspace_pane(cx, tab, cx.session:focused(), nil)
	local cwd = Sidebar.local_cwd(cx, target)
	if not target or not cwd then cx:toast("info", "Project sessions require a local project."); return end
	session_request += 1
	local serial, revision = session_request, Sidebar.revision
	local function active(current: Cx): boolean
		local shown = Sidebar.shown
		local focused = current.session:focused()
		if serial ~= session_request or revision ~= Sidebar.revision or not shown or shown.tab ~= tab
			or (Sidebar.selected[tab] or "history") ~= "history" or not focused or current.session:tab_of(focused) ~= tab
			or current.session:tab_of(shown.pane) ~= tab or current.session:tab_of(target) ~= tab
			or Sidebar.local_cwd(current, target) ~= cwd then return false end
		local selected = Agents.source(current, tab, nil)
		return (if selected then selected.pane else Sidebar.workspace_pane(current, tab, focused, nil)) == target
	end
	local function request(current: Cx, key: string?, done: (Cx, any) -> ())
		local argv = { "/usr/bin/python3", "-B", "sessions.py", cwd }
		if key then table.insert(argv, key) end
		local started = Sidebar.local_helper(argv, "", function(latest, result)
			if not active(latest) then return end
			if not result or result.error then
				latest:toast("error", if result then result.error else "Could not read project sessions.")
				return
			end
			done(latest, result)
		end)
		if not started then current:toast("error", "Could not start project session lookup.") end
	end
	local function open_session(latest: Cx, session: any)
		if session.pane then
			local destination = latest.session:tab_of(session.pane)
			if not destination or not Sidebar.is_local(latest, session.pane) then
				latest:toast("info", "Conversation is open in another window.")
			elseif Agents.focus_live(latest, session.pane) then
				Agents.preferred[destination] = session.pane
				Sidebar.refresh(latest)
			end
		elseif not latest.layout:new_tab({ cwd = session.cwd, command = session.command }) then
			latest:toast("error", "Could not open the conversation.")
		end
	end
	local function show(current: Cx, result: any, managing: boolean?)
		if #result.items == 0 then current:toast("info", "No saved OMP conversations in this project."); return end
		local storage = "history-pins:" .. tern.sha256(result.root)
		local pins = tern.kv.get(storage) or {}
		local items: { PickItem } = {}
		-- Preserve newest-first order in each group, and keep Enter on a conversation for opening.
		for _, group in { "Pinned", "Recent" } do
			for _, item in result.items do
				local pinned = pins[item.key] == true
				if pinned ~= (group == "Pinned") then continue end
				item.group = group
				if managing then item.label = (if pinned then "Unpin · " else "Pin · ") .. item.label end
				table.insert(items, item)
			end
		end
		if not managing then table.insert(items, { label = "Manage pins…", group = "Actions", manage = true }) end
		local hint = if managing then "Pin or unpin" else "Project sessions · Type “manage pins”"
		current:pick({ placeholder = hint .. " · " .. Sidebar.clip(result.root, 100),
			items = items, action = if managing then "update" else "open" }):next(function(choice, _, after)
			if not after or not choice or not active(after) then return end
			if choice.manage then show(after, result, true); return end
			if not managing then request(after, choice.key, open_session); return end

			-- Recheck the journal identity without requiring an OMP lease to pin it.
			local pin = not pins[choice.key]
			request(after, nil, function(latest, updated)
				if updated.root ~= result.root then return end
				for _, item in updated.items do
					if item.key ~= choice.key then continue end
					local saved = tern.kv.get(storage) or {}
					saved[item.key] = pin or nil
					tern.kv.set(storage, if next(saved) then saved else nil)
					show(latest, updated)
					return
				end
				latest:toast("info", "Conversation changed or disappeared. Open Project sessions again.")
			end)
		end)
	end
	request(cx, nil, show)
end

function M.action(cx: Cx, tab: number, act: string)
	local agent = Agents.source(cx, tab, nil)
	if act == "history-sessions" then project_sessions(cx, tab, agent); return end
	if not agent or Agents.preferred[tab] ~= agent.pane or M.state.pane ~= agent.pane then return end
	if changed(cx, M.state) then
		Sidebar.refresh(cx)
		cx:toast("info", "History changed. Select the message again.")
		return
	end
	if act == "history-search" then
		local state = M.state
		cx:prompt({ placeholder = "Search prompts and replies", value = state.query, icon = "search", action = "search" }):next(function(input, _, current)
			if not current or not input or M.state ~= state or Agents.preferred[tab] ~= agent.pane
				or current.session:tab_of(agent.pane) ~= tab then return end
			local query = input:match("^%s*(.-)%s*$") or ""
			local messages = current.agents:transcript(agent.pane, { last = if query ~= "" then 1000 else PROBE })
			if signature(messages) ~= state.tail then Sidebar.refresh(current); return end
			state.expanded = nil
			state.query = if query ~= "" then query else nil
			state.results = if query ~= "" then M.search(messages, query) else nil
			Sidebar.offset = 0
			Sidebar.refresh(current)
		end)
		return
	elseif act == "history-clear" then
		M.state.query, M.state.results, Sidebar.offset = nil, nil, 0
	elseif act == "history-back" then
		M.state.expanded = nil
	elseif act == "history-next" or act == "history-prev" then
		local expanded = M.state.expanded
		if not expanded then return end
		M.state.page = math.clamp(M.state.page + (if act == "history-next" then 1 else -1), 0, math.ceil(#expanded.text / M.READER_BYTES) - 1)
	else
		local action, id = act:match("^history%-(%a+)%-(.+)$")
		local message = if id then M.state.visible[id] else nil
		if not message then cx:toast("info", "History changed. Select the message again."); return end
		if action == "expand" then
			M.state.expanded = message
			M.state.page = math.floor(((message.match or 1) - 1) / M.READER_BYTES)
		elseif action == "copy" then
			cx:copy(message.text)
			return
		elseif action == "reuse" and message.prompt then
			reuse(cx, agent, message.text)
			return
		elseif action == "note" then
			save_message(cx, agent, message)
			return
		else return end
	end
	Sidebar.refresh(cx)
end

return M
