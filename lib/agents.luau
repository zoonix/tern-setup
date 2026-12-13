--!strict
local Sidebar = require("./sidebar")

type Cx = WindowCx
local ui = tern.ui
local M = {}

M.preferred = {} :: { [number]: number }

M.dock_key = nil :: string?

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

function M.omp_phases(cx: Cx, pane: number): { any }?
	local surface = cx.session:surface(pane, { root = "dock", nodes = 400 })
	-- OMP omits the checklist for both hidden and empty plans.
	return if type(surface) == "table" then checklist(surface.main) else nil
end

function M.source(cx: Cx, tab: number, focused: number?, choices: { PickItem }?): AgentBlock?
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
		if choices then
			table.insert(choices, { label = agent.cwd, detail = `Pane {agent.pane} · {agent.state}`,
				pane = agent.pane, current = M.preferred[tab] == agent.pane })
		elseif agent.pane == focused then return agent end
		first = first or agent
		if agent.pane == M.preferred[tab] then last = agent end
	end
	return last or first
end

local STATES = {
	working = { "Working", "pending" }, waiting_input = { "Needs you", "warning" }, idle = { "Idle", "muted" },
}

-- The sidebar's bottom bar: the tab's omp session, whichever view shows.

function M.status_bar(agent: AgentBlock?): Node
	if not agent then return ui.node("text", { text = "No OMP in this tab", tone = "muted" }) end
	local state = STATES[agent.state]
	local status = { ui.badge(state[1], state[2]) }
	-- Unknown metadata is tern.json.null, not nil.
	local folder = agent.cwd:match("[^/]+$") or agent.cwd
	local target = `OMP · {Sidebar.clip(agent.cwd, 160)} · pane {agent.pane}`
	table.insert(status, Sidebar.button(Sidebar.clip(folder, 16), "choose-omp", {
		title = "Choose session · " .. target, aria = "Choose session · " .. target, variant = "quiet",
	}))
	local controls = { Sidebar.button("Focus", "focus-omp", { title = "Focus " .. target, aria = "Focus " .. target }) }
	if agent.state == "working" then
		table.insert(controls, 1, Sidebar.button("", "stop-omp-" .. agent.pane, { icon = "stop", title = "Stop " .. target, aria = "Stop " .. target }))
	end
	local row = ui.node("row", { justify = "between", align = "center", wrap = true }, { ui.row(status), ui.row(controls) })
	if type(agent.model) ~= "string" then return row end
	return ui.col({ row, ui.node("text", { text = Sidebar.clip(agent.model, 48), tone = "muted" }) })
end

M.waiting_count = 0
M.unread = 0
M.inbox = false

-- Keep reply previews in this window only. A pane can finish several turns.
type Completion = { id: number, pane: number, project: string, failed: boolean, preview: string?, unread: boolean, at: number }
local completions: { Completion } = {}
local serial = 0

local function refresh_count()
	local count = 0
	for _, item in completions do
		if item.unread then count += 1 end
	end
	M.unread = count
	tern.chrome.refresh()
end

function M.update_attention(cx: Cx, finished: AgentFinishedEvent?)
	local count = 0
	local completed: AgentBlock? = nil
	for _, agent in cx.agents:list() do
		if agent.state == "waiting_input" then count += 1 end
		if finished and finished.pane == agent.pane then completed = agent end
	end
	local changed = count ~= M.waiting_count
	M.waiting_count = count
	if finished and (finished.result == "done" or finished.result == "failed") then
		local cwd = if completed then completed.cwd else ""
		local message = if completed then completed.last_message else nil
		serial += 1
		table.insert(completions, 1, {
			id = serial, pane = finished.pane, at = tern.now(), failed = finished.result == "failed",
			project = Sidebar.clip(cwd:match("[^/]+/?$") or "Agent", 36),
			preview = if type(message) == "string" then (Sidebar.clip(message, 240):gsub("%s+", " ")) else nil,
			unread = cx.session:focused() ~= finished.pane,
		})
		if #completions > 20 then table.remove(completions) end
		refresh_count()
	elseif changed then
		tern.chrome.refresh()
	end
end

local priority = { waiting_input = 1, working = 2, idle = 3 }

function M.live(cx: Cx): { AgentBlock }
	local agents = {}
	for _, agent in cx.agents:list() do
		if agent.state ~= "exited" then table.insert(agents, agent) end
	end
	table.sort(agents, function(a: AgentBlock, b: AgentBlock)
		if a.state == b.state then return a.pane < b.pane end
		return priority[a.state] < priority[b.state]
	end)
	return agents
end

function M.focus(cx: Cx, pane: number): boolean
	local info = cx.session:pane(pane)
	if not info or info.exited then cx:toast("info", "That agent has exited."); return false end
	if info.parked then
		local ok, err = cx.layout:unpark(pane)
		if not ok then cx:toast("error", "Could not show agent", err) end
		return ok
	end
	cx.layout:focus(pane)
	return true
end

function M.focus_live(cx: Cx, pane: number): boolean
	for _, agent in cx.agents:list() do
		if agent.pane == pane and agent.state ~= "exited" then return M.focus(cx, pane) end
	end
	cx:toast("info", "That agent has exited.")
	return false
end

function M.next_waiting(cx: Cx)
	local focused = cx.session:focused()
	local first: number? = nil
	local after_focus = false
	for _, agent in M.live(cx) do
		if agent.state ~= "waiting_input" then break end
		first = first or agent.pane
		if after_focus then M.focus(cx, agent.pane); return end
		after_focus = agent.pane == focused
	end
	if first then M.focus(cx, first) else cx:toast("info", "No agents need input.") end
end

function M.inbox_action(cx: Cx, act: string)
	if act == "inbox-toggle" then
		M.inbox = not M.inbox
	else
		local action, id = act:match("^inbox%-(%a+)%-(%d+)$")
		for index, item in completions do
			if item.id ~= tonumber(id) then continue end
			if action == "dismiss" then
				table.remove(completions, index)
			elseif action == "read" then
				item.unread = false
			elseif action == "focus" then
				if M.focus_live(cx, item.pane) then item.unread = false end
			end
			refresh_count()
			break
		end
	end
	Sidebar.refresh(cx)
end

local function inbox_view(agents: { AgentBlock }): Node
	local children = { ui.node("row", { justify = "between", align = "center" }, {
		ui.text(`Inbox ({M.unread} unread)`), Sidebar.button("Live agents", "inbox-toggle"),
	}) }
	if #completions == 0 then
		table.insert(children, ui.text("Completed and failed turns will appear here."))
	end
	local live: { [number]: boolean } = {}
	for _, agent in agents do live[agent.pane] = true end
	local now = tern.now()
	for _, item in completions do
		local mins = math.floor((now - item.at) / 60000)
		local age = if mins < 1 then "just now" elseif mins < 60 then `{mins}m ago` else `{math.floor(mins / 60)}h ago`
		local target = `{item.project} · #{item.pane}`
		table.insert(children, ui.rule(target))
		local result = if item.failed then "Failed" else "Done"
		table.insert(children, ui.row({
			ui.badge(if item.unread then "New · " .. result else result, if item.failed then "error" else "success"),
			ui.node("text", { text = age, tone = "muted" }),
		}))
		if item.preview and item.preview ~= "" then table.insert(children, ui.text(item.preview)) end
		local actions = {}
		if live[item.pane] then
			table.insert(actions, Sidebar.button("Focus", "inbox-focus-" .. item.id, { aria = "Focus " .. target }))
		end
		if item.unread then
			table.insert(actions, Sidebar.button("Mark read", "inbox-read-" .. item.id, { aria = "Mark read · " .. target }))
		end
		table.insert(actions, Sidebar.button("Dismiss", "inbox-dismiss-" .. item.id, { variant = "quiet", aria = "Dismiss · " .. target }))
		table.insert(children, ui.node("row", { wrap = true, gap = "xs" }, actions))
	end
	return ui.col(children)
end

function M.view(cx: Cx): Node
	local agents = M.live(cx)
	if M.inbox then return inbox_view(agents) end
	Sidebar.clamp_page(#agents)
	local children = { ui.node("row", { justify = "between", align = "center", wrap = true }, {
		ui.text(`Agents ({#agents})`),
		Sidebar.button(if M.unread > 0 then `Inbox ({M.unread})` else "Inbox", "inbox-toggle"),
		Sidebar.button("New agent", "new-agent", { icon = "plus" }),
	}) }
	if #agents == 0 then
		table.insert(children, ui.text("No active agents in this window."))
		return ui.col(children)
	end
	local sessions: { [number]: string } = {}
	for _, session in cx.session:sessions() do
		for _, tab in session.tabs do sessions[tab] = session.name end
	end
	local last = math.min(#agents, Sidebar.offset + Sidebar.PAGE)
	for i = Sidebar.offset + 1, last do
		local agent = agents[i]
		if i == Sidebar.offset + 1 or agents[i - 1].state ~= agent.state then
			local heading = if agent.state == "waiting_input" then "Needs attention" else STATES[agent.state][1]
			table.insert(children, ui.rule(heading))
		end
		local tab = cx.session:tab_of(agent.pane)
		local session = if tab then sessions[tab] or "Session" else "Parked"
		local folder = agent.cwd:match("[^/]+$") or agent.cwd
		local state = STATES[agent.state]
		local focus = `Focus {Sidebar.clip(session, 48)} · {Sidebar.clip(agent.cwd, 160)} · pane {agent.pane}`
		local program = if type(agent.command) == "string" then agent.command:match("^%s*(%S+)") else nil
		local label = if type(agent.model) == "string" then agent.model
			elseif program then program:match("[^/]+$") or program else "OMP"
		table.insert(children, ui.node("row", { justify = "between", align = "center" }, {
			ui.node("text", { text = Sidebar.clip(folder, 32), tone = state[2], title = Sidebar.clip(agent.cwd, 240) }),
			Sidebar.button("Focus", "agent-focus-" .. agent.pane, { title = focus, aria = focus }),
		}))
		table.insert(children, ui.node("text", {
			text = `{Sidebar.clip(session, 24)} · #{agent.pane} · {Sidebar.clip(label, 36)}`, tone = "muted",
		}))
		local total, closed = 0, 0
		local active: string? = nil
		local phases = M.omp_phases(cx, agent.pane)
		if phases then
			for _, phase in phases do
				for _, item in phase.items or {} do
					total += 1
					if item.status == "done" or item.status == "dropped" then closed += 1 end
					if item.status == "active" and type(item.text) == "string" then active = item.text end
				end
			end
		end
		local message = if agent.state == "working" and active then active else agent.last_message
		if type(message) == "string" and message ~= "" then
			table.insert(children, ui.text((Sidebar.clip(message, 180):gsub("%s+", " "))))
		end
		if total > 0 then table.insert(children, ui.progress(closed / total, `{closed}/{total}`)) end
	end
	Sidebar.pagination(children, #agents)
	return ui.col(children)
end

function M.set_dock(cx: Cx, sidebar: number, agent: AgentBlock?)
	local key = if agent then `{sidebar}:{agent.pane}:{agent.cwd}:{agent.state}:{tostring(agent.model)}` else tostring(sidebar)
	if key == M.dock_key then return end
	M.dock_key = key
	cx.canvas:set(sidebar, { dock = M.status_bar(agent) })
end

-- Paste into an empty composer. History reuse omits the final Enter.
-- `cx.agents:ask` won't do: a slash command starts no turn, so Tern keeps it as the pending prompt and refuses
-- every later one.

function M.paste_prompts(cx: Cx, agent: AgentBlock, prompts: { string }, draft_only: boolean?): boolean
	local tab = cx.session:tab_of(agent.pane)
	if not tab or M.preferred[tab] ~= agent.pane then
		cx:toast("error", "OMP session changed. Try again.")
		return false
	end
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
		local text = if draft_only then prompt:gsub("\r\n?", "\n"):gsub("[%z\1-\8\11-\31\127]", " ") else prompt:gsub("%c", " ")
		table.insert(keys, "\27[200~" .. text .. "\27[201~" .. (if draft_only then "" else "\r"))
	end
	cx:run(agent.pane, table.concat(keys))
	return true
end

return M
