--!strict
local Sidebar = require("./sidebar")
local Projects = require("./projects")
local Motion = require("./motion")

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

local function dock(cx: Cx, pane: number): TspNode?
	local surface = cx.session:surface(pane, { root = "dock", nodes = 400 })
	return if type(surface) == "table" then surface.main else nil
end

function M.omp_phases(cx: Cx, pane: number): { any }?
	-- OMP omits the checklist for both hidden and empty plans.
	return checklist(dock(cx, pane))
end

function M.source(cx: Cx, tab: number, focused: number?, choices: { PickItem }?): AgentBlock?
	local first: AgentBlock?, last: AgentBlock?
	for _, agent in cx.agents:list() do
		if agent.state == "exited" or cx.session:tab_of(agent.pane) ~= tab then continue end
		local pane = cx.session:pane(agent.pane)
		local command = if type(agent.command) == "string" then agent.command else nil
		local program = if command then command:match("^%s*(%S+)") or "" else nil
		program = if program then program:match("[^/]+$") or program else nil
		-- Launchers can hide the executable. Only OMP exposes a chat transcript to Tern.
		if not pane or (program and pane.program ~= "omp" and pane.program ~= "oh-my-pi"
			and program ~= "omp" and program ~= "oh-my-pi" and not cx.agents:transcript(agent.pane, { last = 1 })[1]) then continue end
		if choices then
			table.insert(choices, { label = agent.cwd, detail = `Pane {agent.pane} · {agent.state}`,
				pane = agent.pane, current = M.preferred[tab] == agent.pane })
		elseif agent.pane == focused then return agent end
		first = first or agent
		if agent.pane == M.preferred[tab] then last = agent end
	end
	return last or first
end

-- Tern can append a usage footer to assistant text that isn't in the OMP journal.
function M.reply_text(text: string): string
	return (text:gsub("\n·\n[^\n]*tok this turn%s*$", ""))
end

local STATES = {
	working = { "Working", "pending" }, waiting_input = { "Needs you", "warning" }, idle = { "Idle", "muted" },
	later = { "Snoozed", "muted" },
	failed = { "Failed", "error" },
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
M.monitor_collapsed = tern.kv.get("monitor-collapsed") == true
M.group_projects = tern.kv.get("group-projects") == true

type Snooze = { timer: TimerHandle?, until_ms: number, question: string }
local snoozed: { [number]: Snooze } = {}
local episode: { [number]: number } = {}
local generation = 0

local function clear_snooze(pane: number)
	local item = snoozed[pane]
	if item and item.timer then item.timer:cancel() end
	snoozed[pane] = nil
	episode[pane] = nil
end

-- Keep reply previews in this window only. A pane can finish several turns.
type Completion = {
	id: number, pane: number, name: string, project: string, failed: boolean, preview: string?, expanded: boolean?,
	unread: boolean, at: number, live: boolean,
}
local completions: { Completion } = {}
local unread_only = false
local PREVIEW = 120
local serial = 0

-- Native alerts belong to panes, but Inbox actions belong to individual turns.
local latest: { [number]: Completion } = {}
local posted: { [number]: string } = {}

local function withdraw(cx: Cx, pane: number)
	local id = posted[pane]
	if id then
		cx:remove_notification(id)
		posted[pane] = nil
	end
end

function M.reset_alert(cx: Cx, pane: number)
	withdraw(cx, pane)
	latest[pane] = nil
end

local function notification_key(cx: Cx): string
	return "notifications:" .. cx:window_key()
end

function M.notifications(cx: Cx)
	if not cx.notify then cx:toast("info", "Agent notifications require Tern 0.9.58 or later."); return end
	local mode = tern.kv.get(notification_key(cx)) or "attention"
	cx:pick({ placeholder = "Sidebar notifications · Tern’s own alerts are separate", items = {
		{ label = "Needs input and failures", mode = "attention", current = mode == "attention" },
		{ label = "Also notify on success", mode = "all", current = mode == "all" },
		{ label = "Off", mode = "off", current = mode == "off" },
	} }):next(function(choice, _, current)
		if not current or not choice or choice.mode == mode then return end
		tern.kv.set(notification_key(current), choice.mode)
		for pane in posted do
			local item = latest[pane]
			if choice.mode == "off" or (item and not item.failed) then withdraw(current, pane) end
		end
	end)
end

local function notify(cx: Cx, pane: number, item: Completion?)
	if not cx.notify then return end
	local mode = tern.kv.get(notification_key(cx)) or "attention"
	if mode == "off" or (item and not item.failed and mode ~= "all") then return end
	if cx.settings:get(if item then "agents.notify_turn_finished" else "agents.notify_needs_attention") then return end
	local title = if not item then "Agent needs input" elseif item.failed then "Agent failed" else "Agent finished"
	local id = `{cx:window_key()}:{pane}:{serial}:{tern.now()}`
	if cx:notify({ id = id, pane = pane, title = title, body = `Pane {pane}` }) then
		posted[pane] = id
		if item then item.unread = true end
	end
end

local working_since: { [number]: number } = {}
local details: { [number]: boolean? } = {}
local signal = ""
local levels = { idle = "▁", working = "▆", waiting_input = "█", exited = "▂" }

function M.agent_state(cx: Cx, event: AgentStateEvent)
	clear_snooze(event.pane)
	-- Keep the last 16 transitions, one three-byte block per event.
	signal = (signal .. levels[event.new]):sub(-48)
	if event.new == "idle" and latest[event.pane] then return end
	M.reset_alert(cx, event.pane)
	if event.new == "waiting_input" then notify(cx, event.pane, nil) end
end

local function refresh_count()
	local count = 0
	for _, item in completions do
		if item.unread then count += 1 end
	end
	M.unread = count
	tern.chrome.refresh()
end

function M.acknowledge(cx: Cx, pane: number)
	local item = latest[pane]
	M.reset_alert(cx, pane)
	if item and item.unread then
		item.unread = false
		refresh_count()
		Sidebar.schedule()
	end
end

-- Before 0.9.58 an unknown event raises during plugin registration.
local registered, reason = pcall(function()
	tern.on("notification_action", function(event: NotificationActionEvent, cx: Cx)
		if event.pane and posted[event.pane] == event.id then M.acknowledge(cx, event.pane) end
	end)
	return nil
end)
if not registered and not tostring(reason):find("unknown window event", 1, true) then error(reason) end

function M.update_attention(cx: Cx, finished: AgentFinishedEvent?)
	local count = 0
	local completed: AgentBlock? = nil
	local live: { [number]: boolean }? = if #completions > 0 then {} else nil
	local working: { [number]: number } = {}
	local waiting: { [number]: boolean }? = if next(episode) then {} else nil
	for _, agent in cx.agents:list() do
		if agent.state == "working" then working[agent.pane] = working_since[agent.pane] or tern.now() end
		if agent.state == "waiting_input" then
			if waiting then waiting[agent.pane] = true end
			if not snoozed[agent.pane] then count += 1 end
		end
		if finished and finished.pane == agent.pane then completed = agent end
		if live and agent.state ~= "exited" then live[agent.pane] = true end
	end
	if waiting then
		for pane in episode do
			if not waiting[pane] then clear_snooze(pane) end
		end
	end
	working_since = working
	for pane in details do
		if not cx.session:pane(pane) then details[pane] = nil end
	end
	local changed = count ~= M.waiting_count
	M.waiting_count = count
	if live then
		for _, item in completions do
			local active = live[item.pane] == true
			if item.live ~= active then item.live = active; changed = true end
		end
	end
	if finished then M.reset_alert(cx, finished.pane) end
	if finished and (finished.result == "done" or finished.result == "failed") then
		local cwd = if completed then completed.cwd else ""
		local message = if completed then completed.last_message else nil
		serial += 1
		table.insert(completions, 1, {
			id = serial, pane = finished.pane, at = tern.now(), failed = finished.result == "failed",
			name = if completed and completed.state ~= "exited" then M.selected_name(cx, completed) else `Agent #{finished.pane}`,
			project = Sidebar.clip(cwd:match("[^/]+/?$") or "Agent", 36),
			preview = if type(message) == "string" then (Sidebar.clip(message, 1200):gsub("%s+", " ")) else nil,
			unread = cx.session:focused() ~= finished.pane, live = completed ~= nil and completed.state ~= "exited",
		})
		if completed and completed.state == "idle" then
			latest[finished.pane] = completions[1]
			notify(cx, finished.pane, completions[1])
		end
		if #completions > 20 then
			local oldest = completions[21]
			if latest[oldest.pane] == oldest then M.reset_alert(cx, oldest.pane) end
			table.remove(completions)
		end
		refresh_count()
	elseif changed then
		tern.chrome.refresh()
	end
end

local priority = { failed = 0, waiting_input = 1, working = 2, idle = 3, later = 4 }

local function status_of(agent: AgentBlock): string
	if snoozed[agent.pane] then return "later" end
	local item = latest[agent.pane]
	if agent.state == "idle" and item and item.failed then return "failed" end
	return agent.state
end

function M.live(cx: Cx, projects: { [number]: string }?): { AgentBlock }
	local agents = {}
	for _, agent in cx.agents:list() do
		if agent.state ~= "exited" then table.insert(agents, agent) end
	end
	if projects then Projects.local_roots(cx, agents, projects) end
	table.sort(agents, function(a: AgentBlock, b: AgentBlock)
		if projects and projects[a.pane] ~= projects[b.pane] then return projects[a.pane] < projects[b.pane] end
		local left, right = priority[status_of(a)], priority[status_of(b)]
		return if left == right then a.pane < b.pane else left < right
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
		if status_of(agent) ~= "waiting_input" then continue end
		first = first or agent.pane
		if after_focus then M.focus(cx, agent.pane); return end
		after_focus = agent.pane == focused
	end
	if first then M.focus(cx, first) else cx:toast("info", "No agents need input.") end
end

local function clear_completion(cx: Cx, item: Completion, idle: { [number]: boolean })
	if latest[item.pane] ~= item then return end
	M.reset_alert(cx, item.pane)
	if cx.session.clear_alert and idle[item.pane] then cx.session:clear_alert(item.pane) end
end

function M.inbox_action(cx: Cx, act: string)
	if act == "inbox-toggle" then
		M.inbox = not M.inbox
	elseif act == "inbox-unread" then
		unread_only = not unread_only
	else
		local action, ids = act:match("^inbox%-(%a+)%-([%d%-]+)$")
		if not ids then return end
		-- Bulk buttons carry just the turn IDs visible when the user clicked.
		local selected: { [number]: boolean } = {}
		for id in ids:gmatch("%d+") do selected[tonumber(id) :: number] = true end
		local idle: { [number]: boolean } = {}
		if action == "dismiss" or action == "read" or action == "clear" then
			for _, agent in cx.agents:list() do idle[agent.pane] = agent.state == "idle" end
		end
		for index = #completions, 1, -1 do
			local item = completions[index]
			if not selected[item.id] then continue end
			if action == "dismiss" or (action == "clear" and not item.unread) then
				clear_completion(cx, item, idle)
				table.remove(completions, index)
			elseif action == "read" and item.unread then
				clear_completion(cx, item, idle)
				item.unread = false
			elseif action == "preview" then
				item.expanded = not item.expanded
			elseif action == "focus" and M.focus_live(cx, item.pane) then
				item.unread = false
				if latest[item.pane] == item then M.reset_alert(cx, item.pane) end
			end
		end
		if action ~= "preview" then refresh_count() end
	end
	Sidebar.refresh(cx)
end

function M.inbox_widget(): WidgetView
	local card: { WidgetCardRow } = {}
	for i = 1, math.min(3, #completions) do
		local item = completions[i]
		local actions: { WidgetCardButton } = {}
		if item.live then table.insert(actions, { id = "focus", label = "Focus" }) end
		if item.unread then table.insert(actions, { id = "read", label = "Mark read" }) end
		table.insert(actions, { id = "dismiss", label = "Dismiss" })
		local result = if item.failed then "Failed" else "Done"
		local status = if item.unread then "New · " .. result else result
		table.insert(card, { id = tostring(item.id), text = `{status} · {item.name}`, actions = actions,
			tone = if item.failed then "error" else nil })
		if item.preview and item.preview ~= "" then
			table.insert(card, { text = Sidebar.clip(item.preview, 197), tone = "muted" })
		end
	end
	if #card == 0 then table.insert(card, { text = "No completed turns yet." }) end
	table.insert(card, { id = "full", text = `Inbox · {#completions} recent`, actions = {{ id = "open", label = "Open full inbox" }} })
	return { text = if M.unread > 0 then `{M.unread} unread` else "Inbox", card = card }
end

local last_inputs = ""
local function unchanged(inputs: any): boolean
	local key = `{Sidebar.revision}:{M.inbox}:{M.unread}:` .. tern.json.encode(inputs)
	if key == last_inputs then return true end
	last_inputs = key
	return false
end

local function inbox_view(agents: { AgentBlock }, only_changed: boolean?): Node?
	local live: { [number]: boolean } = {}
	for _, agent in agents do live[agent.pane] = true end
	local now = tern.now()
	if only_changed then
		local inputs = {}
		for _, item in completions do
			table.insert(inputs, { id = item.id, unread = item.unread, expanded = item.expanded, live = live[item.pane] == true,
				minutes = math.floor((now - item.at) / 60000) })
		end
		if unchanged({ unreadOnly = unread_only, turns = inputs }) then return nil end
	end
	local children = { ui.node("row", { justify = "between", align = "center", wrap = true }, {
		ui.text(`Inbox ({M.unread} unread)`), Sidebar.button("Live agents", "inbox-toggle"),
	}) }
	local unread, read = {}, {}
	for _, item in completions do
		table.insert(if item.unread then unread else read, tostring(item.id))
	end
	local tools = { Sidebar.button("Unread only", "inbox-unread", { on = unread_only }) }
	if #unread > 0 then table.insert(tools, Sidebar.button("Mark all read", "inbox-read-" .. table.concat(unread, "-"))) end
	if #read > 0 and not unread_only then
		table.insert(tools, Sidebar.button("Clear read", "inbox-clear-" .. table.concat(read, "-"), { variant = "quiet" }))
	end
	if #completions > 0 or unread_only then
		table.insert(children, ui.node("row", { wrap = true, gap = "xs" }, tools))
	end
	if unread_only and #unread == 0 then
		table.insert(children, ui.text("No unread turns. Turn off Unread only to see recent completions."))
	elseif #completions == 0 then
		table.insert(children, ui.text("Completed and failed turns will appear here."))
	end
	for _, item in completions do
		if unread_only and not item.unread then continue end
		local mins = math.floor((now - item.at) / 60000)
		local age = if mins < 1 then "just now" elseif mins < 60 then `{mins}m ago` else `{math.floor(mins / 60)}h ago`
		local target = `{item.name} · pane {item.pane} · turn {item.id}`
		table.insert(children, ui.rule(`{item.name} · {age}`))
		local result = if item.failed then "Failed" else "Done"
		table.insert(children, ui.node("row", { wrap = true, gap = "xs" }, {
			ui.badge(if item.unread then "New · " .. result else result, if item.failed then "error" else "success"),
			ui.node("text", { text = `{item.project} · #{item.pane}`, tone = "muted" }),
		}))
		local actions = {}
		if item.preview and item.preview ~= "" then
			table.insert(children, ui.text(if item.expanded then item.preview else Sidebar.clip(item.preview, PREVIEW)))
			if #item.preview > PREVIEW then
				local label = if item.expanded then "Less" else "More"
				table.insert(actions, Sidebar.button(label, "inbox-preview-" .. item.id, { aria = `{label} · {target}` }))
			end
		end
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

local function by_role(node: TspNode?, role: string): TspNode?
	if not node or (node.p and (node.p.hidden or node.p.quiet)) then return nil end
	if node.p and node.p.role == role then return node end
	if node.c then
		for _, child in node.c do
			local found = by_role(child, role)
			if found then return found end
		end
	end
	return nil
end

-- Only read named display fields, never editor contents, folded answers or job output.
local function display_text(node: TspNode?, limit: number): string
	local props = node and node.p
	if not props then return "" end
	local text = props.text or props.spans
	if type(text) == "table" then
		local parts = {}
		if type(text.t) == "string" then return (Sidebar.clip(text.t, limit):gsub("%s+", " ")) end
		for _, span in text do
			local part = if type(span) == "table" then span.t else span
			if type(part) == "string" then table.insert(parts, part) end
		end
		text = table.concat(parts)
	end
	return if type(text) == "string" then (Sidebar.clip(text, limit):gsub("%s+", " ")) else ""
end

local function ask_text(card: TspNode): string
	local swipe = by_role(card, "omp.swipe.card")
	if swipe then return display_text(by_role(swipe, "omp.swipe.title"), 180) end
	local open = by_role(card, "omp.ask.open")
	if not open then return "" end
	local prompt = by_role(open, "omp.ask.question")
	if prompt then return display_text(prompt, 180) end
	-- HTML forms can put the question in a legend or paragraph before the active field.
	local caption: TspNode? = nil
	if not open.c then return "" end
	for _, part in open.c do
		local props = part.p
		if not props or props.hidden or props.quiet then continue end
		if props.role == "omp.ask.field" then
			return display_text(by_role(part, "omp.ask.label") or caption, 180)
		end
		if props.role == "omp.ask.text" or props.role == "omp.ask.heading" or props.role == "omp.ask.legend" then
			caption = part
		elseif props.role == "omp.ask.fold" then
			caption = nil
		end
	end
	return ""
end

local function pending_question(cx: Cx, pane: number, root: TspNode?): string
	local dialog = by_role(root, "omp.dock.dialog")
	if dialog then
		local approval = by_role(dialog, "omp.approval.title")
		if approval then return "Approval: " .. display_text(approval, 160) end
		for _, role in { "omp.ask.question", "omp.hook-select.title", "omp.hook-input.title", "omp.hook-editor.title" } do
			local prompt = by_role(dialog, role)
			if prompt then return display_text(prompt, 180) end
		end
	end

	-- Native OMP appends live questions after the transcript. Read only the tail card's subtree.
	local surface = cx.session:surface(pane, { root = "main", depth = 1, nodes = 5000 })
	if type(surface) ~= "table" or not surface.main or not surface.main.c or surface.main.more
		or surface.surface.role ~= "omp.session" then return "" end
	local tail = surface.main.c[#surface.main.c]
	if not tail or not tail.p or tail.p.role ~= "omp.ask.card" or tail.p.hidden or tail.p.quiet then return "" end
	local detail = cx.session:surface(pane, { root = tail.id, nodes = 400 })
	if type(detail) ~= "table" or detail.surface.id ~= surface.surface.id or not detail.main
		or detail.main.id ~= tail.id or not detail.main.p or detail.main.p.role ~= "omp.ask.card" then return "" end
	return ask_text(detail.main)
end

local function question_token(pane: number, question: string): string
	if not episode[pane] then
		generation += 1
		episode[pane] = generation
	end
	return `{episode[pane]}-{tern.sha256(question)}`
end

function M.snooze(cx: Cx, pane: number, token: string?)
	for _, agent in cx.agents:list() do
		if agent.pane ~= pane or agent.state ~= "waiting_input" then continue end
		local question = pending_question(cx, pane, dock(cx, pane))
		if token ~= question_token(pane, question) then break end
		local resume = snoozed[pane] ~= nil
		clear_snooze(pane)
		if not resume then
			local item: Snooze = { until_ms = tern.now() + 600000, question = question }
			snoozed[pane] = item
			withdraw(cx, pane)
			item.timer = tern.timer(600000, function(current: Cx?)
				if not current or snoozed[pane] ~= item then return end
				snoozed[pane], episode[pane] = nil, nil
				for _, live in current.agents:list() do
					if live.pane == pane and live.state == "waiting_input" then notify(current, pane, nil); break end
				end
				M.update_attention(current)
				Sidebar.schedule()
			end)
		end
		M.update_attention(cx)
		Sidebar.schedule()
		return
	end
	cx:toast("info", "The waiting prompt changed. Choose again.")
end

local filter: string? = nil
local folded: { [string]: boolean? } = {}

function M.roster_action(cx: Cx, act: string)
	local action, key = act:match("^roster%-(%a+)%-(.+)$")
	if not key then return end
	if action == "filter" and priority[key] then
		filter = if filter == key then nil else key
		Sidebar.offset = 0
	elseif action == "group" then
		folded[key] = if folded[key] then nil else true
	elseif action == "activity" then
		local pane = tonumber(key)
		if not pane then return end
		details[pane] = if details[pane] then nil else true
	else return end
	Sidebar.refresh(cx)
end

type Card = { name: string, label: string, queued: boolean, detail: string, duration: string, age: number? }
local function activity(root: TspNode?, expanded: boolean?): ({ Card }?, boolean, number)
	local tray = by_role(root, "omp.tray")
	if not tray or not tray.c then return nil, false, 0 end
	local cards: { Card }? = if expanded then {} else nil
	local count = 0
	for _, card in tray.c do
		local props = card.p
		if not props or props.hidden or props.quiet or props.role ~= "omp.tray.card" or (props.item ~= "agent" and props.item ~= "job")
			or (props.status ~= "running" and props.status ~= "queued") then continue end
		count += 1
		if not cards or count > 4 then continue end
		local job = props.item == "job"
		local name = display_text(by_role(card, "omp.tray.name"), 56)
		if name == "" and type(props.ref) == "string" then name = Sidebar.clip(props.ref, 56) end
		local kind = if job then "Job" else "Subagent"
		local label = if props.status == "queued" then kind .. " · queued" else kind .. " · running"
		local time = by_role(card, "omp.tray.time")
		local age = if time and time.k == "elapsed" and time.p and type(time.p.age) == "number" then time.p.age else nil
		table.insert(cards, { name = name, label = label, queued = props.status == "queued", age = age,
			duration = if age then "" else display_text(time, 20),
			detail = display_text(by_role(card, if job then "omp.tray.stage" else "omp.tray.doing"), 100) })
	end
	return cards, count > 4 or tray.more ~= nil, count
end

local function draw_activity(children: { Node }, cards: { Card })
	for _, card in cards do
		local head = { ui.badge(card.label, if card.queued then "neutral" else "info") }
		if card.name ~= "" then table.insert(head, ui.text(card.name)) end
		if card.age then
			table.insert(head, ui.node("elapsed", { age = card.age, format = "clock" }))
		elseif card.duration ~= "" then
			table.insert(head, ui.text(card.duration))
		end
		table.insert(children, ui.node("row", { wrap = true, align = "center", gap = "xs" }, head))
		if card.detail ~= "" and card.detail ~= card.name then
			table.insert(children, ui.node("text", { text = card.detail, tone = "muted" }))
		end
	end
end

local function monitor_names(cx: Cx, agents: { AgentBlock }, tabs: { [number]: number? }): { [number]: string }
	local assigned: { [number]: string? } = {}
	for _, tab in cx.session:tabs() do
		if tab.name then assigned[tab.id] = tab.name:match("^%s*(%S.-)%s*$") end
	end
	local groups: { [string]: { number } } = {}
	for _, agent in agents do
		local tab = cx.session:tab_of(agent.pane)
		tabs[agent.pane] = tab
		local name = (tab and assigned[tab]) or agent.cwd:match("[^/\\]+[/\\]*$") or "Agent"
		local base = Sidebar.clip(name, 14)
		if not groups[base] then groups[base] = {} end
		table.insert(groups[base], agent.pane)
	end

	-- Number across pages in pane order, independent of the live status sort.
	local names: { [number]: string } = {}
	for base, panes in groups do
		if #panes == 1 then
			names[panes[1]] = base
		else
			table.sort(panes)
			local n = 0
			for _, pane in panes do
				repeat n += 1 until not groups[`{base} {n}`]
				names[pane] = `{base} {n}`
			end
		end
	end
	return names
end

function M.selected_name(cx: Cx, agent: AgentBlock): string
	local names = monitor_names(cx, M.live(cx), {})
	return names[agent.pane] or `OMP #{agent.pane}`
end

type AgentRow = {
	pane: number, cwd: string, state: string, session: string, pose: string, label: string, name: string,
	total: number, done: number, dropped: number, cards: { Card }?, more: boolean, activity: number, message: string,
	task: string?, elapsed: string?, selected: boolean, project: string?, token: string?, minutes: number?,
}

-- A reload can join a running turn. Report only time observed in this window.
local function working_time(pane: number): string?
	local start = working_since[pane]
	if not start then return nil end
	local seconds = math.floor((tern.now() - start) / 1000)
	if seconds < 10 then return "<10s" end
	if seconds < 60 then return `{math.floor(seconds / 10) * 10}s` end
	return `{math.floor(seconds / 60)}m`
end

-- Keep the same silhouette across status changes, tab renames and plugin reloads.
local chassis = { "scout", "relay", "pilot", "rover", "spark" }

local filters = {
	{ "failed", "FAULT", "FAULT" }, { "working", "RUN", "run" }, { "waiting_input", "WAIT", "wait" },
	{ "later", "LATER", "wait" }, { "idle", "IDLE", "id" },
}

local function monitor(rows: { AgentRow }, counts: { [string]: number }): Node
	local bots: {Node} = {}
	local status = if counts.failed > 0 then "FAULT" elseif counts.waiting_input > 0 then "INPUT" else "ONLINE"
	for _, row in rows do
		if M.monitor_collapsed then continue end
		local state = if row.pose == "done" then "Completed" elseif row.pose == "failed" then "Failed" else STATES[row.state][1]
		if row.selected then state ..= " · selected" end
		if row.state == "working" and row.pose ~= "working" then state ..= " · " .. row.pose end
		if row.minutes then state ..= ` · {row.minutes}m left` end
		if row.elapsed then state ..= ` ({row.elapsed} observed)` end
		local title = `Focus {row.name} · {state} · {row.label} · pane {row.pane}\n{row.cwd}`
		if row.total > 0 then title ..= `\nChecklist: {row.done}/{row.total}` end
		if row.dropped > 0 then title ..= `\nDropped: {row.dropped}` end
		if row.task then title ..= `\nTask: {row.task}` end
		if row.token then title ..= "\n" .. row.message end
		local unit = {
			Sidebar.button(" ", "agent-focus-" .. row.pane, {
				role = "omp-bot-" .. row.pose, title = title, aria = title, variant = "quiet",
			}),
			ui.node("text", { role = "omp-monitor-id", text = row.name, title = title }),
		}
		if row.total > 0 then
			table.insert(unit, ui.node("col", { role = "omp-monitor-plan", title = title }, {
				ui.progress(row.done / row.total, ""),
			}))
			table.insert(unit, ui.node("text", { role = "omp-monitor-id", text = `{row.done}/{row.total}` }))
		end
		local style = chassis[row.pane % #chassis + 1]
		if row.selected then style ..= "-selected" end
		table.insert(bots, ui.node("col", { role = "omp-unit-" .. style, align = "center" }, unit))
	end
	local title = if M.monitor_collapsed then "Expand agent monitor" else "Collapse agent monitor"
	local toggle = Sidebar.button((if M.monitor_collapsed then "▸ " else "▾ ") .. status, "toggle-monitor", {
		role = "omp-monitor-" .. status, variant = "quiet", title = title, aria = title .. " · " .. status,
	})
	local controls = {}
	if M.monitor_collapsed then table.insert(controls, toggle) end
	for _, spec in filters do
		local key, label, role = spec[1], spec[2], spec[3]
		local count = counts[key]
		if count == 0 and filter ~= key and (key == "failed" or key == "later") then continue end
		local hint = if filter == key then "Show all agents" else `Filter agents: {STATES[key][1]}`
		local caption = `{count} {label}` .. (if filter == key then " ×" else "")
		table.insert(controls, Sidebar.button(caption, "roster-filter-" .. key, {
			role = "omp-monitor-" .. role, variant = "quiet", on = filter == key, disabled = count == 0 and filter ~= key,
			aria = `{count} {label} · {hint}`, title = hint,
		}))
	end
	local children = {}
	if not M.monitor_collapsed then
		table.insert(children, ui.node("row", { wrap = true, justify = "between", align = "center" }, {
			toggle, ui.node("text", { role = "omp-monitor-wave", text = signal, title = "Recent agent state changes" }),
		}))
		if #bots > 0 then table.insert(children, ui.node("row", { wrap = true, role = "omp-monitor-grid" }, bots)) end
	end
	table.insert(children, ui.node("row", { wrap = true, justify = "between", gap = "xs" }, controls))
	return ui.node("col", { role = "omp-monitor", gap = "sm" }, children)
end

function M.view(cx: Cx, only_changed: boolean?): Node?
	-- A changed question must rejoin the queue even outside the current page or filter.
	for pane, item in snoozed do
		if cx.session:pane(pane) and pending_question(cx, pane, dock(cx, pane)) ~= item.question then
			clear_snooze(pane)
			M.update_attention(cx)
			notify(cx, pane, nil)
		end
	end
	local projects: { [number]: string }? = if M.group_projects and not M.inbox then {} else nil
	local agents = M.live(cx, projects)
	if M.inbox then return inbox_view(agents, only_changed) end
	local focused = cx.session:focused()
	local current = if focused then cx.session:tab_of(focused) else nil
	local selected = (current and M.preferred[current]) or focused
	local totalAgents = #agents
	local counts = { failed = 0, working = 0, waiting_input = 0, idle = 0, later = 0 }
	local groups: { [string]: number } = {}
	local tabs: { [number]: number? } = {}
	local names = if totalAgents > 0 then monitor_names(cx, agents, tabs) else {}
	local matched = 0
	for _, agent in agents do
		local status = status_of(agent)
		counts[status] += 1
		if filter and filter ~= status then continue end
		matched += 1
		agents[matched] = agent
		local group = if projects then projects[agent.pane] else status
		groups[group] = (groups[group] or 0) + 1
	end
	Sidebar.clamp_page(matched)
	local sessions: { [number]: string } = {}
	if #agents > 0 then
		for _, session in cx.session:sessions() do
			for _, tab in session.tabs do sessions[tab] = session.name end
		end
	end
	local rows: { AgentRow } = {}
	local last = math.min(matched, Sidebar.offset + Sidebar.PAGE)
	for i = Sidebar.offset + 1, last do
		local agent = agents[i]
		local tab = tabs[agent.pane]
		local session = if tab then sessions[tab] or "Session" else "Parked"
		local program = if type(agent.command) == "string" then agent.command:match("^%s*(%S+)") else nil
		local label = if type(agent.model) == "string" then agent.model
			elseif program then program:match("[^/]+$") or program else "OMP"
		local total, done, dropped = 0, 0, 0
		local active: string? = nil
		local root = dock(cx, agent.pane)
		local phases = checklist(root)
		if phases then
			for _, phase in phases do
				for _, item in phase.items or {} do
					if item.status == "dropped" then dropped += 1; continue end
					total += 1
					if item.status == "done" then done += 1 end
					if item.status == "active" and type(item.text) == "string" then active = item.text end
				end
			end
		end
		local task = if active then (Sidebar.clip(active, 180):gsub("%s+", " ")) else nil
		local message = if agent.state == "working" and task then task else agent.last_message
		local token: string? = nil
		local later: Snooze? = snoozed[agent.pane]
		if agent.state == "waiting_input" then
			local question = if later then later.question else pending_question(cx, agent.pane, root)
			token = question_token(agent.pane, question)
			message = if question ~= "" then question else "Focus this agent to respond."
		end
		local cards, more, count = activity(root, details[agent.pane])
		if count == 0 then details[agent.pane] = nil end
		local item = latest[agent.pane]
		local pose = if agent.state == "idle" and item then (if item.failed then "failed" else "done") else agent.state
		local animated = not M.monitor_collapsed and agent.state == "working"
		if animated then pose = Motion.activity(cx, agent.pane, root, task) or pose end
		if later then pose = "later" end
		local row: AgentRow = { pane = agent.pane, cwd = agent.cwd, state = status_of(agent), session = session,
			selected = selected == agent.pane, project = if projects then projects[agent.pane] else nil,
			token = token, minutes = if later then math.max(1, math.ceil((later.until_ms - tern.now()) / 60000)) else nil,
			pose = pose, label = label, name = names[agent.pane],
			total = total, done = done, dropped = dropped, cards = cards, more = more, activity = count,
			task = task, elapsed = if agent.state == "working" then working_time(agent.pane) else nil,
			message = if type(message) == "string" then (Sidebar.clip(message, 180):gsub("%s+", " ")) else "" }
		table.insert(rows, row)
	end
	if only_changed and unchanged({ counts = counts, groups = groups, filter = filter, folded = folded, offset = Sidebar.offset, rows = rows,
		grouped = M.group_projects, collapsed = M.monitor_collapsed, signal = if M.monitor_collapsed then nil else signal }) then return nil end
	local children = { ui.node("row", { justify = "between", align = "center", wrap = true }, {
		ui.text(if filter then `Agents ({matched}/{totalAgents})` else `Agents ({totalAgents})`),
		Sidebar.button(if M.unread > 0 then `Inbox ({M.unread})` else "Inbox", "inbox-toggle"),
		Sidebar.button("By project", "group-projects", { on = M.group_projects, title = "Group agents by project" }),
		Sidebar.button("New agent", "new-agent", { icon = "plus" }),
	}) }
	if totalAgents == 0 then
		table.insert(children, ui.node("empty", { icon = "app-omp", title = "Choose New agent to start a session in this tab." }))
		return ui.col(children)
	end
	table.insert(children, monitor(rows, counts))
	if matched == 0 then table.insert(children, ui.text("No matching agents. Click the active count to show all.")) end
	local previous: string? = nil
	local hidden = false
	for _, row in rows do
		local state = STATES[row.state]
		local group = row.project or row.state
		if previous ~= group then
			previous = group
			local key = if row.project then tern.sha256(group) else group
			hidden = folded[key] == true
			local label = if row.project then Sidebar.clip(group, 72) elseif row.state == "waiting_input" then "Needs attention" else state[1]
			local hint = (if hidden then "Expand " else "Collapse ") .. (if row.project then Sidebar.clip(group, 240) else label)
			table.insert(children, Sidebar.button(`{if hidden then "▸" else "▾"} {label} ({groups[group]})`, "roster-group-" .. key,
				{ variant = "quiet", aria = hint, title = hint }))
		end
		if hidden then continue end
		local info = `{Sidebar.clip(row.session, 48)} · {Sidebar.clip(row.label, 64)} · pane {row.pane}\n{Sidebar.clip(row.cwd, 240)}`
		local label = if row.state == "waiting_input" then "Respond" else "Focus"
		local focus = `{label} · {row.name} · {info}`
		local name = if row.project then `{row.name} · {state[1]}` else row.name
		local controls = { ui.node("text", { text = name, tone = state[2], title = info }) }
		if row.selected then table.insert(controls, ui.badge("Selected", "info")) end
		if row.token then
			local later = if row.minutes then `Resume · {row.minutes}m` else "Later · 10m"
			table.insert(controls, Sidebar.button(later, `snooze-{row.pane}={row.token}`, { aria = `{later} · pane {row.pane}` }))
		end
		table.insert(controls, Sidebar.button(label, "agent-focus-" .. row.pane, { title = focus, aria = focus }))
		local card = { ui.node("row", { justify = "between", align = "center", wrap = true, gap = "xs" }, controls) }
		local meta = Sidebar.clip(row.label, 36)
		if row.elapsed then meta ..= ` · {row.elapsed} observed` end
		if row.total > 0 then meta ..= ` · {row.done}/{row.total} tasks` end
		if row.dropped > 0 then meta ..= ` · {row.dropped} dropped` end
		table.insert(card, ui.node("text", { text = meta, tone = "muted", title = info }))
		if row.state == "waiting_input" or row.state == "failed" then
			table.insert(card, ui.node("text", { text = if row.message == "" then "Turn failed. Focus to inspect." else row.message, tone = state[2] }))
		elseif row.message ~= "" then
			table.insert(card, ui.text(if row.state == "idle" then Sidebar.clip(row.message, 84) else row.message))
		end
		if M.monitor_collapsed and row.total > 0 then table.insert(card, ui.progress(row.done / row.total, "")) end
		if row.activity > 0 then
			local summary = `{if row.cards then "▾" else "▸"} Activity ({row.activity})`
			table.insert(card, Sidebar.button(summary, `roster-activity-{row.pane}`, {
				variant = "quiet", aria = `{summary} · {row.name} · pane {row.pane}`, title = "Running and queued subagents and jobs",
			}))
			if row.cards then
				draw_activity(card, row.cards)
				if row.more then table.insert(card, ui.text("More work in OMP · Focus to view")) end
			end
		end
		local role = if row.selected then "omp-agent-selected" elseif row.state == "failed" then "omp-agent-failed"
			elseif row.state == "waiting_input" then "omp-agent-waiting" else "omp-agent-card"
		table.insert(children, ui.node("col", { role = role, gap = "xs" }, card))
	end
	Sidebar.pagination(children, matched)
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
