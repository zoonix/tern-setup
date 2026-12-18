--!strict
local Sidebar = require("./lib/sidebar")
local Agents = require("./lib/agents")
local Cache = require("./lib/cache")
local Timeline = require("./lib/timeline")
local Followups = require("./lib/followups")
require("./lib/usage")
local Todo = require("./lib/todo")
local Scratch = require("./lib/scratch")
local History = require("./lib/history")
local Changes = require("./lib/changes")
local Servers = require("./lib/servers")
local Workspace = require("./lib/workspace")
local register_actions = require("./lib/commands")

type Cx = WindowCx

local ui = tern.ui
local OWNER = tern.plugin.id
local TITLE = "OMP Sidebar"
local mounted: { [number]: boolean } = {}
local visibility_key: string? = nil
local enabled = false

local function is_enabled(cx: Cx): boolean
	local key = "enabled:" .. cx:window_key()
	if visibility_key ~= key then
		visibility_key = key
		local saved = tern.kv.get(key)
		enabled = if saved == nil then tern.kv.get("enabled") == true else saved == true
		tern.chrome.refresh()
	end
	return enabled
end
local scope = ""
local todo_key = ""
local poll: { delay: number, timer: TimerHandle }? = nil

-- Tern splits a leaf, but the saved width is a fraction of the whole tab.
local function upper_right(tree: TabTree, width: number): (number, number)
	if tree.pane then return tree.pane, width end
	if tree.split == "right" then return upper_right(tree[2], width * (1 - (tree.ratio or 0.5))) end
	return upper_right(tree[1], width)
end

-- A vertical split can share the sidebar's column.

local function in_column(tree: TabTree, pane: number): boolean
	if tree.pane then return tree.pane == pane end
	return tree.split == "down" and (in_column(tree[1], pane) or in_column(tree[2], pane))
end

local function share(tree: TabTree, sidebar: number, width: number): number?
	if tree.pane then return nil end
	if tree.split == "right" then
		local left = width * (tree.ratio or 0.5)
		if in_column(tree[2], sidebar) then return width - left end
		return share(tree[2], sidebar, width - left) or share(tree[1], sidebar, left)
	end
	return share(tree[2], sidebar, width) or share(tree[1], sidebar, width)
end

local function layout_share(cx: Cx, tab: number, pane: number): number?
	local layout = cx.session:layout(tab)
	return if layout then share(layout.root, pane, 1) else nil
end

local function saved_width(): number
	return tern.kv.get("width") or 0.24
end

local function remember_width(cx: Cx)
	local current = Sidebar.shown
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

local intervals = { agents = 3000, todo = 1000, scratch = 1000, changes = 10000, servers = 5000 }
local refresh_poll: (Cx) -> ()

local function poll_view(mode: string?, tab: number?)
	local delay = if mode then intervals[mode] else nil
	if mode == "scratch" and tab then
		local state = Scratch.by_tab[tab]
		if state and state.text and not state.editor then delay = 5000 end
	end
	local current = poll
	if current and current.delay == delay then return end
	if current then current.timer:cancel(); poll = nil end
	if not delay then return end
	poll = { delay = delay, timer = tern.timer(delay, function(cx: Cx?)
		poll = nil
		if cx then refresh_poll(cx) end
	end) }
end

local function with_project(cx: Cx, done: (Cx, string) -> ())
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	local pane = tab and Sidebar.workspace_pane(cx, tab, focused, Agents.source(cx, tab, focused))
	if not pane then cx:toast("error", "Focus a local terminal in a project."); return end
	Sidebar.project_root(cx, pane, function(current, root, err)
		if not root then current:toast("error", Sidebar.clip(err or "Could not resolve project", 512)); return end
		done(current, root)
	end)
end

local function open_project(cx: Cx, label: string, app: string)
	with_project(cx, function(current, root)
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
end

local function request_view(cx: Cx, sidebar: number, tab: number, mode: string, agent: AgentBlock?, target: number?, rows: { History.Row }?, just_opened: boolean)
	local function update(current: Cx, body: Node)
		if current.session:tab_of(sidebar) == tab then
			Sidebar.paint(current, sidebar, mode, body)
		end
	end
	if mode ~= "scratch" and Scratch.by_tab[tab] then Scratch.leave(cx, tab) end
	if mode == "agents" then
		local body = Agents.view(cx, true)
		if body then update(cx, body) end
	elseif mode == "history" then
		History.times(cx, agent, rows, update, just_opened)
	elseif mode == "todo" then
		local phases = if agent then Agents.omp_phases(cx, agent.pane) else nil
		local key = `{Sidebar.revision}:{Sidebar.offset}:` .. (if phases then tern.json.encode(phases) else "missing")
		if key ~= todo_key then
			update(cx, Todo.view(agent, phases))
			todo_key = key
		end
	elseif mode == "scratch" then
		Scratch.show(cx, sidebar, tab, target, update)
	elseif mode == "changes" then
		Changes.scan(cx, sidebar, target, update, agent)
	else
		Servers.scan(cx, sidebar, target, update)
	end
end

local function view_scope(cx: Cx, tab: number, sidebar: number?, mode: string, target: number?, agent: AgentBlock?): string
	local info = if target then cx.session:pane(target) else nil
	return `{tab}:{sidebar}:{mode}:{target}:{if agent then agent.pane else 0}:{if info then info.cwd else ""}`
end

-- A poll needs fresh data, not a walk of every tab's split tree.
refresh_poll = function(cx: Cx)
	local shown = Sidebar.shown
	local focused = cx.session:focused()
	if not shown or not focused or cx.session:tab_of(focused) ~= shown.tab
		or cx.session:tab_of(shown.pane) ~= shown.tab or not Sidebar.owns_canvas(cx, shown.pane) then
		Sidebar.refresh(cx)
		return
	end
	local tab = shown.tab
	local mode = Sidebar.selected[tab]
	local agent = Agents.source(cx, tab, if Agents.preferred[tab] then nil else focused)
	local target = Sidebar.workspace_pane(cx, tab, focused, agent)
	if not intervals[mode] or scope ~= view_scope(cx, tab, shown.pane, mode, target, agent) then
		Sidebar.refresh(cx)
		return
	end
	poll_view(mode, tab)
	Agents.set_dock(cx, shown.pane, agent)
	request_view(cx, shown.pane, tab, mode, agent, target, nil, false)
end

-- Canvas metadata reaches the local replica asynchronously after a tab transfer.
local function await_handoff(tab: number, pane: number)
	local revision, deadline = Sidebar.revision, tern.now() + 5000
	local function check(current: Cx?)
		if not current or revision ~= Sidebar.revision or current.session:tab_of(pane) ~= tab then return end
		local focused = current.session:focused()
		if not focused or current.session:tab_of(focused) ~= tab then return end
		if Sidebar.owns_canvas(current, pane) then
			Sidebar.refresh(current)
		elseif tern.now() < deadline then
			tern.timer(120, check)
		else
			current:toast("info", "Sidebar ownership changed. Select the view again.")
		end
	end
	tern.timer(120, check)
end

local function render(cx: Cx, claim: boolean?)
	if not is_enabled(cx) then Sidebar.clear_project(); poll_view(nil); return end
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	if Sidebar.shown and Sidebar.shown.tab ~= tab then
		remember_width(cx)
		Sidebar.shown = nil
	end
	local sidebar: number? = nil
	local foreign: CanvasInfo? = nil
	local window = Sidebar.canvas_owner(cx)
	local listed: { [number]: boolean } = {}
	for _, canvas in cx.canvas:list() do
		listed[canvas.pane] = true
		if canvas.owner ~= OWNER then continue end
		local owner_tab = cx.session:tab_of(canvas.pane)
		if canvas.about ~= window then
			if owner_tab == tab then foreign = canvas end
			continue
		end
		local layout = if owner_tab then cx.session:layout(owner_tab) else nil
		if layout and layout.root.pane == canvas.pane and #layout.floats == 0 then
			cx.layout:close(canvas.pane)
		elseif owner_tab == tab then
			if sidebar then cx.layout:close(canvas.pane) else sidebar = canvas.pane end
		end
	end
	if not tab then Sidebar.clear_project(); poll_view(nil); return end
	if not sidebar and foreign then
		-- Polls never take a shared canvas back. Only a user opening a view can claim it.
		Sidebar.clear_project()
		poll_view(nil)
		local take = claim or foreign.about == ""
		if scope ~= "" or take then
			Sidebar.shown, Agents.dock_key = nil, nil
			Sidebar.revision += 1
			scope = ""
			Changes.state, Servers.state = nil, nil
		end
		if take then
			if focused == foreign.pane then
				local target = Sidebar.workspace_pane(cx, tab, nil, Agents.source(cx, tab, nil))
				if target then cx.layout:focus(target) end
			end
			Sidebar.load_view(tab)
			cx.canvas:set(foreign.pane, { about = window, dock = ui.text(""),
				view = Sidebar.view(Sidebar.selected[tab], ui.text("Loading…")) })
			await_handoff(tab, foreign.pane)
		end
		return
	end
	local agent = Agents.source(cx, tab, if Agents.preferred[tab] then nil else focused)
	if agent then Agents.preferred[tab] = agent.pane else Agents.preferred[tab] = nil end
	local target = Sidebar.workspace_pane(cx, tab, focused, agent)
	-- Seeds the work pane before any focus event, e.g. right after a reload.
	if target and (target == focused or not Sidebar.work[tab]) then Sidebar.work[tab] = target end
	Sidebar.load_view(tab)
	if not sidebar then
		Sidebar.clear_project()
		if (not target and Sidebar.selected[tab] ~= "agents") or mounted[tab] then poll_view(nil); return end
	end
	local mode = Sidebar.selected[tab] or "history"
	local context = if agent and (mode == "history" or mode == "todo") then agent.pane else target
	if (mode ~= "history" or not agent) and History.state.pane ~= 0 then
		History.state = History.new(0)
	end
	local rows = if mode == "history" then History.read(cx, agent) else nil
	local next_scope = view_scope(cx, tab, sidebar, mode, target, agent)
	if scope ~= next_scope then
		scope = next_scope
		Sidebar.revision += 1
		Sidebar.offset = 0
		todo_key = ""
		Changes.state, Servers.state = nil, nil
	end
	poll_view(mode, tab)
	if sidebar then
		local width = layout_share(cx, tab, sidebar)
		if not width and agent and sidebar ~= agent.pane then
			cx.layout:move(sidebar, agent.pane, "right", { focus = false })
			width = layout_share(cx, tab, sidebar)
		end
		local current = Sidebar.shown
		if not current or current.pane ~= sidebar or not current.width then
			Sidebar.shown = { tab = tab, pane = sidebar, width = if width then apply_width(cx, tab, sidebar) else nil }
		end
		Sidebar.refresh_project(cx, sidebar, context, mode)
		Agents.set_dock(cx, sidebar, agent)
		request_view(cx, sidebar, tab, mode, agent, target, rows, false)
		return
	end
	-- A canvas pane can show before its state arrives (after a restart, or just opened); it may be the sidebar,
	-- so opening now would add a second.
	for _, pane in cx.session:panes() do
		if pane.block == "tern.canvas" and pane.tab == tab and not listed[pane.pane] then
			Sidebar.schedule()
			return
		end
	end
	local layout = cx.session:layout(tab)
	if not layout then return end
	-- shortcut: Tern splits a leaf, not the entire tab; use a window rail if Tern exposes one.
	local leaf, width = upper_right(layout.root, 1)
	local pane, err = cx.canvas:open({
		title = TITLE, about = window,
		target = leaf, dir = "right", ratio = math.min(saved_width() / width, 0.9), focus = false,
		view = Sidebar.view(mode, if mode == "history" then History.view(rows, if agent then agent.cwd else nil)
			elseif mode == "todo" then ui.text("Reading OMP checklist…")
			elseif mode == "servers" then Servers.view() else ui.col({})),
		dock = Agents.status_bar(agent),
	})
	if not pane then
		cx:toast("error", "Could not open OMP History", err)
		return
	end
	mounted[tab] = true
	Sidebar.shown = { tab = tab, pane = pane, width = layout_share(cx, tab, pane) }
	Sidebar.refresh_project(cx, pane, context, mode)
	request_view(cx, pane, tab, mode, agent, target, rows, true)
end
Sidebar.on_refresh(render)

local function toggle(cx: Cx)
	local next_enabled = not is_enabled(cx)
	tern.kv.set(visibility_key :: string, next_enabled)
	enabled = next_enabled
	if not enabled then
		Sidebar.revision += 1
		scope = ""
		Sidebar.clear_project()
		remember_width(cx)
		History.state = History.new(0)
		poll_view(nil)
		local window = Sidebar.canvas_owner(cx)
		for _, canvas in cx.canvas:list() do
			local legacy = (not canvas.about or canvas.about == "") and Sidebar.shown and Sidebar.shown.pane == canvas.pane
			if canvas.owner == OWNER and (canvas.about == window or legacy) then
				local tab = cx.session:tab_of(canvas.pane)
				if tab then Scratch.leave(cx, tab) end
				cx.layout:close(canvas.pane)
			end
		end
		Sidebar.shown = nil
		Servers.state = nil
		Changes.state = nil
		Agents.dock_key = nil
		table.clear(mounted)
		table.clear(Scratch.by_tab)
	else
		Sidebar.refresh(cx, true)
	end
	tern.chrome.refresh()
end

tern.command({ id = "toggle", title = "Toggle OMP sidebar", icon = "sidebar", run = toggle })

local function show_view(cx: Cx, mode: string)
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	if not tab then return end
	Sidebar.load_view(tab)
	Sidebar.selected[tab] = mode
	Sidebar.save_view(tab)
	local sidebar = Sidebar.shown
	if sidebar and sidebar.tab == tab
		and (mode == "scratch" or focused == sidebar.pane or focused == Scratch.editor(cx, tab)) then
		Sidebar.refocus(cx, tab)
	end
	mounted[tab] = nil
	if not is_enabled(cx) then toggle(cx) else Sidebar.refresh(cx, true) end
end

local function tests(cx: Cx)
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	local target = if tab then Sidebar.workspace_pane(cx, tab, focused, Agents.source(cx, tab, nil)) else nil
	local cwd = Sidebar.local_cwd(cx, target)
	if not target or not cwd then cx:toast("info", "Focus a local project to open tests."); return end
	-- The upstream palette action can focus an explorer for a different checkout.
	if focused ~= target then cx.layout:focus(target) end
	if not cx:new_block("testview.explorer", { cwd }, "beside", { ratio = 0.5 }) then
		cx:toast("info", "Install Test Explorer to open tests", "tern plugin install github.com/sneaky-bulgarian/tern-plugins/tern-testview")
	end
end

tern.command({ id = "tests", title = "Open workspace Test Explorer", icon = "list-checks", run = tests })
tern.command({ id = "follow-ups", title = "OMP follow-ups", icon = "app-omp", run = Followups.show })
register_actions(show_view)
for index, tab in Sidebar.VIEWS do
	local agents = tab[1] == "agents"
	tern.command({
		id = tab[1], title = if agents then "Show agent control center" else "Show OMP " .. tab[2],
		icon = if agents then "app-omp" else "sidebar", keys = if agents then nil else { "ctrl+cmd+" .. (index - 1) },
		run = function(cx: Cx)
			if agents then Agents.inbox = false end
			show_view(cx, tab[1])
		end,
	})
end
local function show_inbox(cx: Cx)
	Agents.inbox = true
	show_view(cx, "agents")
end
tern.command({
	id = "inbox", title = "Show agent completion inbox", icon = "app-omp", run = show_inbox,
})
tern.command({
	id = "notifications", title = "Configure OMP agent notifications", icon = "app-omp", run = Agents.notifications,
})
tern.command({
	id = "next-waiting", title = "Next waiting agent", icon = "app-omp", keys = { "ctrl+cmd+j" }, run = Agents.next_waiting,
})
tern.command({
	id = "quick-add", title = "Quick-add Scratch note", icon = "plus", keys = { "ctrl+cmd+a" },
	run = function(cx: Cx) with_project(cx, Scratch.prompt_note) end,
})
tern.chrome.widget("agents", {
	name = "Agent attention",
	description = "Focus waiting agents, check unread completions or open the agent control center",
	icon = "app-omp",
	render = function(): WidgetView
		if Agents.waiting_count > 0 then
			return { text = `{Agents.waiting_count} waiting`, tone = "warning", title = "Next waiting agent",
				command = "plugin.omp-sidebar.next-waiting" }
		end
		if Agents.unread > 0 then
			return { text = `{Agents.unread} unread`, title = "Show agent completion inbox", command = "plugin.omp-sidebar.inbox" }
		end
		return { text = "Agents", title = "Show agent control center", command = "plugin.omp-sidebar.agents" }
	end,
})

tern.chrome.widget("inbox", {
	name = "Inbox",
	description = "Review the latest agent completions without opening the sidebar",
	icon = "inbox",
	render = Agents.inbox_widget,
})
tern.on("widget_action", function(event: WidgetActionEvent, cx: Cx): boolean
	if event.widget ~= "inbox" then return false end
	if event.row == "full" and event.act == "open" then
		show_inbox(cx)
	elseif event.act == "focus" or event.act == "read" or event.act == "dismiss" then
		Agents.inbox_action(cx, `inbox-{event.act}-{event.row}`)
	else
		return false
	end
	return true
end)

tern.chrome.widget("toggle", {
	name = TITLE,
	description = "Show or hide the right-hand OMP sidebar",
	icon = "sidebar",
	render = function(): WidgetView?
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

tern.on("window_start", Sidebar.refresh)
tern.timer(120, function(cx: Cx?)
	if cx then Agents.update_attention(cx) end
end)
-- A window reload skips window_start for plugins that already ran it, so redraw from here too.
Sidebar.schedule()
tern.on("focus", function(event: { pane: number, tab: number }, cx: Cx)
	Agents.acknowledge(cx, event.pane)
	Servers.focused(event.pane)
	Scratch.restore_files(cx, event.tab)
	-- Files follows focus, and the canvas keeps the cwd it had when it opened.
	local shown = Sidebar.shown
	if shown and shown.tab == event.tab and shown.pane == event.pane and Sidebar.selected[event.tab] == "scratch"
		and cx.session:focused() == event.pane then
		Sidebar.refocus(cx, event.tab)
	end
	local info = cx.session:pane(event.pane)
	if info and (info.kind == "terminal" or info.kind == "agent") then
		Sidebar.work[event.tab] = event.pane
		local agent = Agents.source(cx, event.tab, event.pane)
		if agent and agent.pane == event.pane then Agents.preferred[event.tab] = agent.pane end
	end
	Cache.invalidate()
	Sidebar.schedule()
end)
for _, name in { "agent_state", "agent_finished", "cwd", "command_finished" } do
	tern.on(name, function(event: AgentStateEvent | AgentFinishedEvent | CommandFinishedEvent | CwdEvent, cx: Cx)
		if name ~= "command_finished" then Cache.invalidate(event.pane) end
		if name == "agent_finished" or name == "command_finished" then
			Timeline.finished(cx, event :: AgentFinishedEvent | CommandFinishedEvent)
		end
		if name == "agent_state" then
			Agents.agent_state(cx, event :: AgentStateEvent)
			Changes.agent_state(cx, event :: AgentStateEvent)
		end
		if name == "agent_state" or name == "agent_finished" then
			Agents.update_attention(cx, if name == "agent_finished" then event :: AgentFinishedEvent else nil)
			if name == "agent_finished" then Followups.finished(cx, event :: AgentFinishedEvent) end
		end
		if Sidebar.shown and Sidebar.selected[Sidebar.shown.tab] == "agents" and name ~= "command_finished" then Sidebar.schedule(); return end
		local tab = cx.session:tab_of(event.pane)
		if not tab or not Sidebar.shown or Sidebar.shown.tab ~= tab then return end
		if name == "command_finished" then
			if Sidebar.project and Sidebar.project.target == event.pane and not Sidebar.collapsed then Sidebar.project.git_due = 0
			elseif Sidebar.selected[tab] ~= "changes" then return end
		end
		Sidebar.schedule()
	end)
end
tern.on("pane_closed", function(event: { pane: number }, cx: Cx)
	Cache.invalidate(event.pane)
	Agents.reset_alert(cx, event.pane)
	Agents.update_attention(cx)
	Servers.pane_closed(event.pane)
	Scratch.pane_closed(event.pane)
	Changes.forget(event.pane)
	Followups.closed(event.pane)
	Sidebar.schedule()
end)
tern.on("tab_closed", function(event: { tab: number })
	mounted[event.tab] = nil
	Agents.preferred[event.tab] = nil
	Sidebar.selected[event.tab] = nil
	tern.kv.set("view:" .. tostring(event.tab), nil)
	Scratch.by_tab[event.tab] = nil
	Sidebar.work[event.tab] = nil
end)

tern.on("canvas_action", function(event: CanvasAction, cx: Cx): boolean
	if event.owner ~= OWNER then return false end
	local tab = cx.session:tab_of(event.pane)
	if not tab then return false end
	if not Sidebar.owns_canvas(cx, event.pane) or (event.about and event.about ~= Sidebar.canvas_owner(cx)) then
		local mode = event.act:match("^select%-(%a+)$")
		local focused = cx.session:focused()
		if mode and focused and cx.session:tab_of(focused) == tab then
			show_view(cx, mode)
		else
			cx:toast("info", "Select a sidebar view in this window first.")
		end
		return true
	end
	if event.act == "toggle-project" then
		local header = Sidebar.project
		if not header or header.sidebar ~= event.pane then return true end
		Sidebar.collapsed = not Sidebar.collapsed
		tern.kv.set("project-collapsed", Sidebar.collapsed)
		if header.timer then header.timer:cancel(); header.timer = nil end
		if not Sidebar.collapsed then header.git_due = 0 end
		Sidebar.paint_project(cx, header)
		Sidebar.refresh_project(cx, header.sidebar, header.target, Sidebar.selected[tab] or "history")
	elseif event.act == "page-prev" or event.act == "page-next" then
		Sidebar.offset = math.max(0, Sidebar.offset + (if event.act == "page-next" then Sidebar.PAGE else -Sidebar.PAGE))
		if Sidebar.selected[tab] == "servers" and Servers.state then
			Sidebar.paint(cx, event.pane, "servers", Servers.view(Servers.state.data))
		else
			Sidebar.refresh(cx)
		end
	elseif event.act:match("^history%-") and (Sidebar.selected[tab] or "history") == "history" then
		History.action(cx, tab, event.act)
	elseif event.act == "group-projects" and Sidebar.selected[tab] == "agents" then
		Agents.group_projects = not Agents.group_projects
		tern.kv.set("group-projects", Agents.group_projects)
		Sidebar.offset = 0
		Sidebar.refocus(cx, tab)
		Sidebar.refresh(cx)
	elseif event.act:match("^snooze%-%d+$") and Sidebar.selected[tab] == "agents" and not Agents.inbox then
		Agents.snooze(cx, tonumber(event.act:match("%d+$")) :: number, event.value)
	elseif event.act == "toggle-monitor" and Sidebar.selected[tab] == "agents" and not Agents.inbox then
		Agents.monitor_collapsed = not Agents.monitor_collapsed
		tern.kv.set("monitor-collapsed", Agents.monitor_collapsed)
		Sidebar.refocus(cx, tab)
		Sidebar.refresh(cx)
	elseif event.act:match("^inbox%-") and Sidebar.selected[tab] == "agents" then
		Agents.inbox_action(cx, event.act)
	elseif event.act == "follow-ups" then
		Followups.show(cx)
	elseif event.act == "workspaces" and Sidebar.selected[tab] == "servers" then
		Sidebar.refocus(cx, tab)
		Workspace.show(cx)
	elseif event.act == "timeline" or event.act == "cache" then
		Sidebar.refocus(cx, tab)
		if event.act == "timeline" then Timeline.show(cx) else Cache.show(cx) end
	elseif event.act == "workspace-tests" and Sidebar.selected[tab] == "changes" then
		local state = Changes.state
		if state and state.pane == event.pane and Sidebar.local_cwd(cx, state.target) == state.cwd
			and cx.session:tab_of(state.target) == tab and Sidebar.work[tab] == state.target then
			tests(cx)
		else
			cx:toast("info", "Workspace changed. Open tests again.")
		end
	elseif event.act == "new-agent" then
		Sidebar.refocus(cx, tab)
		cx:command("new_agent_block")
	elseif event.act:match("^agent%-focus%-%d+$") then
		local pane = tonumber(event.act:match("%d+$")) :: number
		if not Agents.focus_live(cx, pane) then Sidebar.refresh(cx) end
	elseif event.act == "hide-sidebar" then
		toggle(cx)
	elseif event.act == "choose-omp" then
		local choices: { PickItem } = {}
		Agents.source(cx, tab, nil, choices)
		if #choices == 0 then return true end
		cx:pick({ placeholder = "Choose an OMP session", items = choices }):next(function(choice, _, current)
			if current and choice and current.session:tab_of(choice.pane) == tab then
				Agents.preferred[tab] = choice.pane
				Cache.invalidate()
				Sidebar.refresh(current)
			end
		end)
	elseif event.act == "focus-omp" then
		local agent = Agents.source(cx, tab, cx.session:focused())
		if agent then cx.layout:focus(agent.pane) end
	elseif event.act:match("^stop%-omp%-%d+$") then
		local pane = tonumber(event.act:match("%d+$"))
		local agent = Agents.source(cx, tab, nil)
		if agent and agent.pane == pane and agent.pane == Agents.preferred[tab] and agent.state == "working" then
			cx.agents:interrupt(agent.pane)
		else
			cx:toast("info", "OMP selection or status changed. Try again.")
		end
		Sidebar.refocus(cx, tab)
	elseif Sidebar.selected[tab] == "todo" and event.act:match("^todo%-") then
		return Todo.action(cx, tab, event)
	elseif event.act == "project-servers" or event.act:match("^select%-") then
		if event.act == "project-servers" then
			local p = Sidebar.project
			if not p or p.sidebar ~= event.pane or cx.session:tab_of(p.target) ~= tab then return false end
			Sidebar.work[tab] = p.target
			Sidebar.selected[tab] = "servers"
		else
			Sidebar.selected[tab] = event.act:sub(8)
			if Sidebar.selected[tab] == "agents" then Agents.inbox = false end
		end
		Sidebar.save_view(tab)
		Servers.state = nil
		Sidebar.refocus(cx, tab)
		Sidebar.refresh(cx, true)
	elseif Sidebar.selected[tab] == "servers" then
		if event.act == "servers-refresh" then
			Servers.invalidate_scripts()
			Sidebar.refocus(cx, tab)
			Sidebar.refresh(cx)
			return true
		end
		local handled = Servers.action(cx, event)
		if handled and event.act ~= "servers-search" and not event.act:match("^show%-output")
			and not event.act:match("^runs%-") then Sidebar.refocus(cx, tab) end
		return handled
	elseif Sidebar.selected[tab] == "changes" then
		return Changes.action(cx, tab, event)
	elseif Sidebar.selected[tab] == "scratch" then
		return Scratch.action(cx, tab, event)
	else
		return false
	end
	return true
end)
