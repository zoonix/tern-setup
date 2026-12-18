--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")
local Scratch = require("./scratch")
local Handoff = require("./handoff")
local checkpoints = require("./checkpoints")

type Cx = WindowCx
local ui = tern.ui
local M = {}

export type Row = { prompt: string, reply: string?, key: string?, open: boolean? }

type HistoryMessage = { text: string, prompt: boolean, match: number?, checkpoint: number?, other: string?, key: string?, open: boolean? }
type History = {
	generation: number, tail: string?, watching: boolean?,
	pane: number, query: string?, results: { HistoryMessage }?, visible: { [string]: HistoryMessage },
	expanded: HistoryMessage?, page: number,
	localProject: boolean?, idle: boolean?, promptsOnly: boolean?, older: boolean?,
	start: number, head: number?, toggles: { [string]: boolean }, probe: number, marks: { [string]: boolean }?,
	saved: { cwd: string, back: (Cx) -> (), open: (Cx) -> () }?,
}

local generation = 0
function M.new(pane: number): History
	generation += 1
	return { pane = pane, generation = generation, visible = {}, page = 0, start = 0, toggles = {}, probe = 0 }
end
M.state = M.new(0)

-- Search once per query, not on each focus, timestamp or agent update.

function M.search(messages: { AgentMessage }, query: string, promptsOnly: boolean?, pending: boolean?): { HistoryMessage }
	local matches: { HistoryMessage } = {}
	local needle = query:lower()
	local reply: string? = nil
	local first = 1
	for i = #messages, 1, -1 do
		local message = messages[i]
		local prompt = message.role == "user"
		if prompt then
			for j = first, #matches do matches[j].other = message.text end
		elseif not pending and not reply and message.text:find("%S") then
			reply = message.text
		end
		if prompt or not promptsOnly then
			local at = message.text:lower():find(needle, 1, true)
			if at and message.text ~= "" then
				local result: HistoryMessage = { text = message.text, prompt = prompt, match = at,
					key = `{i}-{tern.sha256(message.text)}`, other = if prompt then reply else nil }
				table.insert(matches, result)
			end
		end
		if prompt then first, reply, pending = #matches + 1, nil, false end
	end
	return matches
end

-- Tern doesn't expose a conversation ID. Compare a small tail, including replies
-- so resuming another conversation with the same last prompt still invalidates it.
local PROBE = 8
local function signature(messages: { AgentMessage }, last: number?): string
	local parts = {}
	local stop = last or #messages
	for i = math.max(1, stop - PROBE + 1), stop do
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

local TURNS = 10

function M.read(cx: Cx, agent: AgentBlock?, workspace: number?): { Row }?
	local state = M.state
	if not agent then
		state.localProject = Sidebar.local_cwd(cx, workspace) ~= nil
		state.idle = false
		return nil
	end
	local localProject = Sidebar.local_cwd(cx, agent.pane) ~= nil
	local idle = agent.state == "idle"
	local browsing = state.pane == agent.pane and (state.results ~= nil or state.expanded ~= nil)
	if browsing and not changed(cx, state) then
		state.localProject, state.idle = localProject, idle
		watch(state)
		return {}
	end
	local limit = if state.start > 0 then 1000 else 60
	local messages = cx.agents:transcript(agent.pane, { last = limit })
	if limit == 60 and #messages == limit then
		local prompts = 0
		for _, message in messages do if message.role == "user" then prompts += 1 end end
		if prompts <= TURNS then messages = cx.agents:transcript(agent.pane, { last = 1000 }) end
	end
	local tail = signature(messages)
	local opening = state.pane ~= agent.pane or state.tail ~= tail
	if opening then
		-- Retain the reader only for a verified append, never a replaced tail.
		local appended = false
		if state.pane == agent.pane and state.probe > 0 and (browsing or state.start > 0 or next(state.toggles)) then
			for stop = #messages - 1, math.max(state.probe, #messages - PROBE), -1 do
				if signature(messages, stop) == state.tail then
					appended = true
					if state.start > 0 then
						for i = stop + 1, #messages do
							if messages[i].role == "user" then state.start += 1 end
						end
					end
					break
				end
			end
		end
		if not appended then
			state = M.new(agent.pane)
			M.state = state
			Sidebar.offset = 0
		end
		state.tail, state.probe = tail, math.min(PROBE, #messages)
		-- Keep the older page anchored; a partial newest page must not repeat its neighbours.
		local remainder = state.start % TURNS
		state.head = if remainder > 0 then remainder else nil
	end
	state.localProject, state.idle = localProject, idle
	if state.results or state.expanded then watch(state); return {} end
	local empty = opening and #messages == 0
	if idle or empty then watch(state, if empty then 500 else nil) end
	local rows: { Row } = {}
	local reply: string?, shown_reply = nil, false
	local pending, count = not idle, 0
	state.older = false
	local stop = if state.start == 0 and state.head then state.head else state.start + TURNS
	for i = #messages, 1, -1 do
		local message = messages[i]
		if message.role == "user" then
			count += 1
			if count > stop then state.older = true; break end
			if count > state.start then
				local completed = if not pending then reply else nil
				local key = if completed then `{i}-{tern.sha256(message.text)}-{tern.sha256(completed)}` else nil
				local open = if key then state.toggles[key] else nil
				table.insert(rows, { prompt = message.text, reply = completed, key = key,
					open = if open ~= nil then open else not shown_reply and state.start == 0 })
				if completed then shown_reply = true end
			end
			reply, pending = nil, false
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

local function digest(text: string, prompt: boolean): string
	local body = if prompt then text:gsub(utf8.char(0xF03E) .. "%s*#%d+", "") else Agents.reply_text(text)
	return tern.sha256((body:gsub("%s+$", "")))
end

local function history_message(message: HistoryMessage, cwd: string?, time: string?): Node
	local state = M.state
	local text, prompt = message.text, message.prompt
	local id = `{state.generation}-{if prompt then "p" else "r"}-{message.key or tern.sha256(text)}`
	state.visible[id] = message
	local target = (if prompt then " · Prompt: " else " · Reply: ") .. Sidebar.clip(text, 48):gsub("%s+", " ")
	local actions = {
		{ act = "history-copy-" .. id, icon = "copy", title = "Copy full text" .. target },
	}
	if not message.checkpoint then
		if state.localProject then
			if state.marks and state.marks[(if prompt then "user" else "assistant") .. digest(text, prompt)] then
				time = if time then `Bookmarked · {time}` else "Bookmarked"
			end
			table.insert(actions, { act = "history-mark-" .. id, icon = "pin", title = "Save checkpoint" .. target })
			table.insert(actions, { act = "history-note-" .. id, icon = "file", title = "Save as Scratch note" .. target })
		end
		if prompt then
			table.insert(actions, { act = "history-reuse-" .. id, icon = "arrow-left", title = "Reuse in OMP without sending" .. target })
		end
	end
	local part = text
	local body: Node
	if state.expanded then
		local first = utf8.offset(text, 0, state.page * M.READER_BYTES + 1) or 1
		local last = utf8.offset(text, 0, math.min(#text, (state.page + 1) * M.READER_BYTES) + 1) or #text + 1
		part = text:sub(first, last - 1)
	elseif message.match or #text > (if prompt then 420 else 1800) then
		table.insert(actions, { act = "history-expand-" .. id, icon = "expand", title = "Read full message" .. target })
		if not message.match then part = Sidebar.clip(text, if prompt then 420 else 1800) end
	end
	if message.match and not state.expanded then
		local at = message.match
		local first = utf8.offset(text, 0, math.max(1, at - 90)) or 1
		local after = at + #(state.query or "")
		local spans: { Span | string } = { (if first > 1 then "…" else "") .. text:sub(first, at - 1),
			{ t = Sidebar.clip(text:sub(at, after - 1), 180), s = "strong accent" },
			Sidebar.clip(text:sub(after, after + 183), 180) }
		body = ui.text(spans)
	elseif prompt or (message.checkpoint and not state.saved) then
		body = ui.text(part)
	else
		body = ui.md(part, { cwd = cwd, run = false })
	end
	return ui.node("message", {
		side = if prompt then "end" else nil, author = if prompt then "You" else "omp",
		time = time, actions = actions, reveal = if prompt then nil else "always",
	}, { body })
end

function M.view(rows: { Row }?, cwd: string?, times: { any }?): Node
	local state = M.state
	table.clear(state.visible)
	if cwd == "" then cwd = nil end
	local expanded = state.expanded
	if expanded and expanded.checkpoint and expanded.checkpoint ~= Sidebar.revision then
		state.expanded, state.saved, expanded = nil, nil, nil
	end
	if expanded then
		local controls = { Sidebar.button("Back", "history-back") }
		if expanded.other then
			table.insert(controls, Sidebar.button(if expanded.prompt then "Show reply" else "Show prompt", "history-other"))
		end
		if state.saved then
			cwd = state.saved.cwd
			table.insert(controls, Sidebar.button("Open session", "history-open"))
		end
		local pages = math.ceil(#expanded.text / M.READER_BYTES)
		if pages > 1 then
			table.insert(controls, Sidebar.button("Previous", "history-prev", { disabled = state.page == 0 }))
			table.insert(controls, ui.text(`{state.page + 1}/{pages}`))
			table.insert(controls, Sidebar.button("Next", "history-next", { disabled = state.page + 1 >= pages }))
		end
		return ui.col({ ui.node("row", { wrap = true, gap = "xs" }, controls), history_message(expanded, cwd, nil) })
	end
	local results = state.results
	local tools: { Node } = {}
	if rows or state.localProject then
		table.insert(tools, Sidebar.button("Search", if rows then "history-scope" else "history-saved", { icon = "search" }))
	end
	if results then table.insert(tools, Sidebar.button("Clear", "history-clear")) end
	if state.localProject then
		table.insert(tools, Sidebar.button("Sessions", "history-sessions", { title = "Open, organize or fork a saved project conversation" }))
		table.insert(tools, Sidebar.button("Checkpoints", "history-checkpoints"))
	end
	if rows and state.idle then table.insert(tools, Sidebar.button("More", "history-more", { title = "Hand off or fork" })) end
	local children = { ui.node("row", { wrap = true, gap = "xs" }, tools) }
	if not rows then table.insert(children, Sidebar.no_session()); return ui.col(children) end
	if results then
		local count = if #results == 1 then "1 match" else `{#results} matches`
		local scope = if state.promptsOnly then "Prompts only" else "Current"
		table.insert(children, ui.text(`{scope} · {count} · {Sidebar.clip(state.query or "", 64)}`))
		if #results == 0 then
			table.insert(children, ui.node("empty", { icon = "search", title = "Try fewer words or change the search scope." }))
		end
		Sidebar.clamp_page(#results)
		Sidebar.pagination(children, #results)
		for i = Sidebar.offset + 1, math.min(#results, Sidebar.offset + Sidebar.PAGE) do
			table.insert(children, history_message(results[i], cwd, nil))
		end
	else
		if state.start > 0 then table.insert(children, Sidebar.button("Newer turns", "history-newer")) end
		if #rows == 0 then table.insert(children, ui.node("empty", { icon = "message", title = "No prompts yet" })) end
		local day: string? = nil
		for i, row in rows do
			local stamp = times and times[i]
			if type(stamp) == "table" and stamp.day ~= day then
				day = stamp.day
				table.insert(children, ui.text({ t = day or "", s = "strong" }))
			end
			local prompt: HistoryMessage = { text = row.prompt, prompt = true, key = row.key, open = row.open }
			table.insert(children, history_message(prompt, cwd, if type(stamp) == "table" then stamp.time else nil))
			if row.reply then
				if row.key then
					local label = if row.open then "Hide reply" else "Show reply"
					local target = `{label} for turn {state.start + i}: {Sidebar.clip(row.prompt, 48)}`
					table.insert(children, Sidebar.button(label, `history-toggle-{state.generation}-p-{row.key}`,
						{ variant = "quiet", title = target, aria = target }))
				end
				if row.open ~= false then table.insert(children, history_message({ text = row.reply, prompt = false }, cwd, nil)) end
			end
		end
		if state.older then table.insert(children, Sidebar.button("Older turns", "history-older")) end
	end
	return ui.col(children)
end

local history_cache: { key: string, times: { any }?, expires: number }? = nil
local history_pending: string? = nil

function M.times(cx: Cx, agent: AgentBlock?, rows: { Row }?, update: Sidebar.Update, just_opened: boolean)
	local cwd = if agent then agent.cwd else nil
	if not agent or not rows or not Sidebar.is_local(cx, agent.pane) then
		if not just_opened then update(cx, M.view(rows, cwd)) end
		return
	end
	local request = M.state.generation
	local folder = Sidebar.local_cwd(cx, agent.pane)
	local root = folder and Sidebar.roots[folder]
	if folder and not root then
		Sidebar.project_root(cx, agent.pane, function(current, resolved)
			if resolved and M.state.generation == request then Sidebar.refresh(current) end
		end)
	end
	local hashes = {}
	for i, row in rows do hashes[i] = digest(row.prompt, true) end
	local bookmarks = if root then tern.kv.get("history-checkpoints:" .. tern.sha256(root.path)) else nil
	local tokens: { [string]: { [string]: string } } = {}
	local ids = {}
	for _, mark in bookmarks or {} do
		local session = mark.session
		if not tokens[session] then tokens[session] = {} end
		tokens[session][mark.token] = mark.role
		table.insert(ids, session .. mark.token)
	end
	if #ids == 0 then M.state.marks = nil end
	if #rows == 0 and (#ids == 0 or not (M.state.results or M.state.expanded)) then
		if not just_opened then update(cx, M.view(rows, cwd)) end
		return
	end
	local key = tostring(request) .. ":" .. table.concat(hashes) .. ":" .. table.concat(ids)
	local cache = history_cache
	if cache and cache.key == key and cache.expires > tern.now() then
		update(cx, M.view(rows, cwd, cache.times))
		return
	end
	if not just_opened then update(cx, M.view(rows, cwd)) end
	if history_pending == key then return end
	history_pending = key
	local started = pcall(function()
		tern.process.run({ "/usr/bin/python3", "-B", "prompt-times.py", tostring(agent.pane), tern.plugin.data }, {
			stdin = tern.json.encode({ hashes = hashes, tokens = tokens }), timeout_ms = 2500,
		}, function(result: ProcessResult, current: Cx?)
			if history_pending ~= key then return end
			history_pending = nil
			if not current or M.state.generation ~= request then return end
			-- Don't start a process/refresh loop while the reply is streaming.
			if agent.state == "working" and changed(current, M.state) then return end
			local times
			local marks = {}
			if result.status == 0 then
				local ok, decoded = pcall(tern.json.decode, result.stdout)
				if ok and type(decoded) == "table" then
					times = decoded.times
					local active = tokens[decoded.session]
					if active then
						for token, hash in decoded.marks or {} do
							if active[token] then marks[active[token] .. hash] = true end
						end
					end
				end
			end
			M.state.marks = if next(marks) then marks else nil
			local ready = times and (#hashes == 0 or type(times[1]) == "table")
			history_cache = { key = key, times = times, expires = tern.now() + (if ready then 60000 else 3000) }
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
	if act == "history-more" or act == "history-scope" then
		local items: { PickItem } = {}
		if act == "history-scope" then
			table.insert(items, { label = "Current", key = "history-search", detail = "Latest 1,000 prompts and replies" })
			if cwd then table.insert(items, { label = "Project", key = "history-saved", detail = "Saved local conversations" }) end
			table.insert(items, { label = "Prompts only", key = "history-prompts", detail = "Your instructions in this session" })
		elseif agent and agent.state == "idle" and agent.pane == state.pane then
			table.insert(items, { label = "Hand off", key = `history-handoff-{state.generation}`, detail = "Draft the latest completed exchange in another OMP session" })
			table.insert(items, { label = "Fork", key = `history-fork-{state.generation}`, detail = "Fork this conversation into a neighbouring pane" })
		end
		if #items == 0 then cx:toast("info", "Choose a local project or an idle OMP session."); return end
		cx:pick({ placeholder = if act == "history-scope" then "Search in…" else "History actions", items = items }):next(function(choice, _, current)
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
		if query and key then table.insert(argv, "exchange") end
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
	local projectQuery: string? = nil
	local function show(current: Cx, result: any, mode: string?)
		if #result.items == 0 then
			current:toast("info", if search then "No matching saved conversations. Try fewer words." else "No saved OMP conversations in this project.")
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
		local count = if #result.items == 1 then "1 conversation" else `{#result.items} conversations`
		local hint = if mode then hints[mode] elseif result.truncated then "Newest 100 matches · narrow your search"
			elseif search then `{count} · {Sidebar.clip(projectQuery or "", 48)}` else "Project sessions · Filter titles, tags or actions"
		current:pick({ placeholder = hint .. " · " .. Sidebar.clip(result.root, 100), items = items,
			action = if mode == "fork" then "fork" elseif mode then "edit" else "open" }):next(function(choice, _, after)
			if not after or not choice or not active(after) then return end
			if choice.mode then show(after, result, choice.mode); return end
			local key = choice.key
			local needle = projectQuery
			if not mode and needle then
				request(after, key, function(latest, exchange)
					if result.root ~= exchange.root then return end
					local prompt = exchange.role == "user"
					local text = if prompt then exchange.prompt else exchange.reply
					M.state.expanded = { text = text, prompt = prompt, checkpoint = revision,
						other = if prompt then exchange.reply else exchange.prompt }
					M.state.page = math.floor(((text:lower():find(needle:lower(), 1, true) or 1) - 1) / M.READER_BYTES)
					M.state.saved = { cwd = exchange.cwd,
						back = function(fresh) if active(fresh) then show(fresh, result) end end,
						open = function(fresh) if active(fresh) then request(fresh, key, open_session) end end }
					Sidebar.refresh(latest)
				end, needle)
				return
			end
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
		projectQuery = query
		request(current, nil, show, query)
	end)
end

function M.action(cx: Cx, tab: number, act: string)
	local agent = Agents.source(cx, tab, nil)
	if act == "history-sessions" or act == "history-more" or act == "history-scope" or act == "history-saved" or act == "history-checkpoints" then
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
	if act == "history-open" and M.state.saved then M.state.saved.open(cx); return end
	if act == "history-other" and reading and reading.other then
		M.state.expanded = { text = reading.other, prompt = not reading.prompt, other = reading.text, checkpoint = reading.checkpoint }
		M.state.page = 0
		Sidebar.refresh(cx)
		return
	end
	if act == "history-back" or act == "history-next" or act == "history-prev" then
		if not reading then return end
		if act == "history-back" then
			local saved = M.state.saved
			M.state.expanded, M.state.saved = nil, nil
			if saved then saved.back(cx) end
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
	elseif act == "history-older" or act == "history-newer" then
		local state = M.state
		if act == "history-older" then
			if not state.older then return end
			state.start += if state.start == 0 then state.head or TURNS else TURNS
		else
			state.start = math.max(0, state.start - TURNS)
		end
	elseif act == "history-search" or act == "history-prompts" then
		local state = M.state
		local hint = if act == "history-prompts" then "Search your prompts" else "Search prompts and replies"
		cx:prompt({ placeholder = hint, value = state.query, icon = "search", action = "search" }):next(function(input, _, current)
			if not current or not input or M.state ~= state or Agents.preferred[tab] ~= agent.pane
				or current.session:tab_of(agent.pane) ~= tab then return end
			local query = input:match("^%s*(.-)%s*$") or ""
			local messages = current.agents:transcript(agent.pane, { last = if query ~= "" then 1000 else PROBE })
			if signature(messages) ~= state.tail then Sidebar.refresh(current); return end
			state.expanded = nil
			state.query = if query ~= "" then query else nil
			state.promptsOnly = act == "history-prompts"
			state.results = if query ~= "" then M.search(messages, query, state.promptsOnly, agent.state ~= "idle") else nil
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
		if action == "toggle" and message.key then
			M.state.toggles[message.key] = not message.open
		elseif action == "expand" then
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
