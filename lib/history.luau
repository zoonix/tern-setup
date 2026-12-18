--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")
local Scratch = require("./scratch")
local Handoff = require("./handoff")
local checkpoints = require("./checkpoints")

type Cx = WindowCx
local ui = tern.ui
local M = {}

export type Row = { prompt: string, reply: string? }

type HistoryMessage = { text: string, prompt: boolean, match: number?, checkpoint: number? }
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
	}
	if not message.checkpoint then
		table.insert(actions, { act = "history-mark-" .. id, icon = "pin", title = "Save checkpoint" .. target })
		table.insert(actions, { act = "history-note-" .. id, icon = "file", title = "Save as Scratch note" .. target })
		if prompt then
			table.insert(actions, { act = "history-reuse-" .. id, icon = "arrow-left", title = "Reuse in OMP without sending" .. target })
		end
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
	}, { if prompt or message.match or message.checkpoint or #text > M.READER_BYTES then ui.text(part)
		else ui.md(part, { cwd = cwd, run = false }) })
end

function M.view(rows: { Row }?, cwd: string?, times: { any }?): Node
	table.clear(M.state.visible)
	if cwd == "" then cwd = nil end
	local expanded = M.state.expanded
	if expanded and expanded.checkpoint and expanded.checkpoint ~= Sidebar.revision then
		M.state.expanded, expanded = nil, nil
	end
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
	local tools: { Node } = {}
	if rows then
		table.insert(tools, Sidebar.button("Search", "history-search", { icon = "search", title = "Search the latest 1,000 messages" }))
		if results then table.insert(tools, Sidebar.button("Clear", "history-clear")) end
	end
	table.insert(tools, Sidebar.button("Sessions", "history-sessions", { title = "Open, organize or fork a saved project conversation" }))
	table.insert(tools, Sidebar.button("More", "history-more", { title = "More History actions" }))
	local children = { ui.node("row", { wrap = true, gap = "xs" }, tools) }
	if not rows then table.insert(children, Sidebar.no_session()); return ui.col(children) end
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

local function project_sessions(cx: Cx, tab: number, agent: AgentBlock?, act: string, message: HistoryMessage?)
	local search = act == "history-saved"
	local state = M.state
	local target = if agent then agent.pane else Sidebar.workspace_pane(cx, tab, cx.session:focused(), nil)
	local cwd = Sidebar.local_cwd(cx, target)
	if not target then cx:toast("info", "Project sessions require a local project."); return end
	session_request += 1
	local serial, revision = session_request, Sidebar.revision
	local function active(current: Cx): boolean
		local shown = Sidebar.shown
		local focused = current.session:focused()
		if serial ~= session_request or revision ~= Sidebar.revision or not shown or shown.tab ~= tab
			or (Sidebar.selected[tab] or "history") ~= "history" or not focused or current.session:tab_of(focused) ~= tab
			or current.session:tab_of(shown.pane) ~= tab or current.session:tab_of(target) ~= tab
			or not Sidebar.owns_canvas(current, shown.pane) or Sidebar.local_cwd(current, target) ~= cwd then return false end
		if message and (state ~= M.state or changed(current, state)) then return false end
		local selected = Agents.source(current, tab, nil)
		return (if selected then selected.pane else Sidebar.workspace_pane(current, tab, focused, nil)) == target
	end
	if act == "history-more" then
		local items: { PickItem } = {}
		if cwd then
			table.insert(items, { label = "Search saved", key = "history-saved", detail = "Search prompts and replies across local project sessions" })
			table.insert(items, { label = "Checkpoints", key = "history-checkpoints", detail = "Read or fork from a bookmarked message" })
		end
		if agent and agent.state == "idle" and agent.pane == state.pane then
			table.insert(items, { label = "Hand off", key = `history-handoff-{state.generation}`, detail = "Draft the latest completed exchange in another OMP session" })
			table.insert(items, { label = "Fork", key = `history-fork-{state.generation}`, detail = "Fork this conversation into a neighbouring pane" })
		end
		if #items == 0 then cx:toast("info", "Choose a local project or an idle OMP session."); return end
		cx:pick({ placeholder = "History actions", items = items }):next(function(choice, _, current)
			if not current or not choice or state ~= M.state or not active(current) then return end
			M.action(current, tab, choice.key)
		end)
		return
	end
	if not cwd then cx:toast("info", "Project sessions require a local project."); return end
	local function request(current: Cx, key: string?, done: (Cx, any) -> (), query: string?, fork: boolean?)
		local argv = { "/usr/bin/python3", "-B", if query then "session_search.py" else "sessions.py", cwd }
		if key then table.insert(argv, key) end
		if fork then table.insert(argv, "fork") end
		local started = Sidebar.local_helper(argv, query or "", function(latest, result)
			if not active(latest) then return end
			if not result or result.error then
				latest:toast("error", if result then result.error else "Could not read project sessions.")
				return
			end
			done(latest, result)
		end, if query then 30000 else nil)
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
	local function fork_session(latest: Cx, session: any)
		if not latest.layout:split(target, "right", { cwd = session.cwd, command = session.command }) then
			latest:toast("error", "Could not split the pane for this fork.")
		end
	end
	if act == "history-checkpoints" or message then
		checkpoints(cx, target, cwd, active, function(latest, text, prompt)
			M.state.expanded = { text = text, prompt = prompt, checkpoint = Sidebar.revision }
			M.state.page = 0
			Sidebar.refresh(latest)
		end, fork_session, if message then message.text else nil, if message then message.prompt else nil)
		return
	end
	local function show(current: Cx, result: any, mode: string?)
		if #result.items == 0 then
			current:toast("info", if search then "No matching saved conversations." else "No saved OMP conversations in this project.")
			return
		end
		local project = tern.sha256(result.root)
		local storage = "history-pins:" .. project
		local metadata = "history-labels:" .. project
		local pins = tern.kv.get(storage) or {}
		local labels = tern.kv.get(metadata) or {}
		local items: { PickItem } = {}
		for _, group in { "Pinned", "Recent" } do
			for _, item in result.items do
				local pinned = pins[item.key] == true
				if pinned ~= (group == "Pinned") then continue end
				local meta = labels[item.key]
				local label = item.label
				if meta and meta.name then label = meta.name .. " · " .. label end
				if meta and meta.tags then label = meta.tags .. " · " .. label end
				if mode == "pin" then label = (if pinned then "Unpin · " else "Pin · ") .. label end
				table.insert(items, { label = label, detail = item.detail, key = item.key, group = group })
			end
		end
		local hints = { pin = "Pin or unpin", name = "Rename conversation", tags = "Edit tags", fork = "Fork into a new pane" }
		if not mode then
			table.insert(items, { label = "Manage pins…", group = "Actions", mode = "pin" })
			table.insert(items, { label = "Rename conversation…", group = "Actions", mode = "name" })
			table.insert(items, { label = "Edit tags…", group = "Actions", mode = "tags" })
			table.insert(items, { label = "Fork saved conversation…", group = "Actions", mode = "fork" })
		end
		local hint = if mode then hints[mode] elseif result.truncated then "Newest 100 matches · narrow your search"
			elseif search then "Saved message matches" else "Project sessions · Filter titles, tags or actions"
		current:pick({ placeholder = hint .. " · " .. Sidebar.clip(result.root, 100), items = items,
			action = if mode == "fork" then "fork" elseif mode then "edit" else "open" }):next(function(choice, _, after)
			if not after or not choice or not active(after) then return end
			if choice.mode then show(after, result, choice.mode); return end
			local key = choice.key
			if not mode then request(after, key, open_session); return end
			if mode == "fork" then request(after, key, fork_session, nil, true); return end
			local previous = labels[key] or {}
			local function save(ready: Cx, value: string?)
				-- Recheck journal and prior field without acquiring its session lease.
				request(ready, nil, function(latest, updated)
					if updated.root ~= result.root then return end
					for _, item in updated.items do
						if item.key ~= key then continue end
						local store = if mode == "pin" then storage else metadata
						local data = tern.kv.get(store) or {}
						if mode == "pin" then
							data[key] = if pins[key] then nil else true
						else
							local fields = data[key] or {}
							if fields[mode] ~= previous[mode] then
								latest:toast("info", "Conversation labels changed. Open Sessions again.")
								return
							end
							fields[mode] = value
							data[key] = if next(fields) then fields else nil
						end
						tern.kv.set(store, if next(data) then data else nil)
						show(latest, if search then result else updated)
						return
					end
					latest:toast("info", "Conversation changed or disappeared. Open Sessions again.")
				end)
			end
			if mode == "pin" then save(after, nil); return end
			after:prompt({ placeholder = if mode == "tags" then "Space-separated tags · blank to clear" else "Local display name · blank to reset",
				value = previous[mode], action = "save" }):next(function(input, _, ready)
				if not ready or not input or not active(ready) then return end
				local value = input:match("^%s*(.-)%s*$") or ""
				if mode == "tags" then
					local tags, seen = {}, {}
					for tag in value:gmatch("[^,%s#]+") do
						if not seen[tag:lower()] then table.insert(tags, "#" .. tag); seen[tag:lower()] = true end
					end
					value = table.concat(tags, " ")
				end
				if #value > 160 or value:find("%c") then ready:toast("error", "Use one line of at most 160 bytes."); return end
				save(ready, if value ~= "" then value else nil)
			end)
		end)
	end
	if not search then request(cx, nil, show); return end
	cx:prompt({ placeholder = "Search saved project prompts and replies", icon = "search", action = "search" }):next(function(input, _, current)
		if not current or not input or not active(current) then return end
		local query = input:match("^%s*(.-)%s*$")
		if not query or query == "" then return end
		request(current, nil, show, query)
	end)
end

function M.action(cx: Cx, tab: number, act: string)
	local agent = Agents.source(cx, tab, nil)
	if act == "history-sessions" or act == "history-more" or act == "history-saved" or act == "history-checkpoints" then
		project_sessions(cx, tab, agent, act, nil)
		return
	end
	local reading = M.state.expanded
	if reading and reading.checkpoint then
		if reading.checkpoint ~= Sidebar.revision then return end
		local id = act:match("^history%-copy%-(.+)$")
		if id and M.state.visible[id] == reading then
			cx:copy(reading.text)
			return
		end
	end
	if act == "history-back" or act == "history-next" or act == "history-prev" then
		if not reading then return end
		if act == "history-back" then M.state.expanded = nil
		else M.state.page = math.clamp(M.state.page + (if act == "history-next" then 1 else -1), 0, math.ceil(#reading.text / M.READER_BYTES) - 1) end
		Sidebar.refresh(cx)
		return
	end
	if not agent or Agents.preferred[tab] ~= agent.pane or M.state.pane ~= agent.pane then return end
	if changed(cx, M.state) then
		Sidebar.refresh(cx)
		cx:toast("info", "History changed. Select the message again.")
		return
	end
	if act == `history-handoff-{M.state.generation}` then
		Handoff.start(cx, agent)
		return
	elseif act == `history-fork-{M.state.generation}` then
		if agent.state ~= "idle" then cx:toast("info", "Wait for OMP to be idle before forking."); return end
		if Agents.paste_prompts(cx, agent, { "/fork pane" }) then Agents.focus(cx, agent.pane) end
		return
	elseif act == "history-search" then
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
		elseif action == "mark" then
			project_sessions(cx, tab, agent, act, message)
			return
		elseif action == "note" then
			save_message(cx, agent, message)
			return
		else return end
	end
	Sidebar.refresh(cx)
end

return M
