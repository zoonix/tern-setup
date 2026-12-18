--!strict
type Cx = WindowCx
local ui = tern.ui
local M = {}

export type Update = (cx: Cx, body: Node) -> ()

M.shown = nil :: { tab: number, pane: number, width: number? }?
local queued = false
M.revision = 0

M.selected = {} :: { [number]: string }

function M.load_view(tab: number)
	if M.selected[tab] then return end
	local id = tostring(tab)
	local value = tern.kv.get("view:" .. id)
	if value then
		M.selected[tab] = value.mode
	else
		M.selected[tab] = (tern.kv.get("views") or {})[id] or "history"
	end
end

function M.save_view(tab: number)
	tern.kv.set("view:" .. tostring(tab), { mode = M.selected[tab] })
end

-- The entry point owns the render loop; views request a refresh without requiring it.
local render: (cx: Cx, claim: boolean?) -> ()

function M.on_refresh(callback: (cx: Cx, claim: boolean?) -> ())
	render = callback
end

function M.refresh(cx: Cx, claim: boolean?)
	render(cx, claim)
end

function M.canvas_owner(cx: Cx): string
	local key = cx:window_key()
	return "OMP Sidebar for window " .. (if key == "" then "1" else key)
end

local function listed(cx: Cx, pane: number): CanvasInfo?
	for _, canvas in cx.canvas:list() do
		if canvas.pane == pane then return canvas end
	end
	return nil
end

-- A queued reply can arrive after another window has taken over this canvas.
function M.owns_canvas(cx: Cx, pane: number): boolean
	local canvas = listed(cx, pane)
	return canvas ~= nil and canvas.owner == tern.plugin.id and canvas.about == M.canvas_owner(cx)
end

M.work = {} :: { [number]: number } -- the terminal or agent pane last focused in each tab
M.roots = {} :: { [string]: { path: string, expires: number, git: boolean } }

local ROOT_TTL = 30000
local prune_due = 0

function M.cache_root(cwd: string, root: string, now: number, git: boolean)
	-- Sweep on writes at most once per TTL, without keeping an idle timer.
	if now >= prune_due then
		prune_due = now + ROOT_TTL
		for dir, entry in M.roots do
			if entry.expires <= now then M.roots[dir] = nil end
		end
	end
	M.roots[cwd] = { path = root, expires = now + ROOT_TTL, git = git }
end

local function pane_host(cx: Cx, pane: number): ManagedHost?
	for _, host in cx.hosts:list() do
		if table.find(host.panes, pane) then return host end
	end
	return nil
end

function M.local_host(host: ManagedHost?): boolean
	if not host or host.kind ~= "local" then return false end
	local hops = if host.identity then host.identity.hops else nil
	if hops then
		for _, hop in hops do
			if hop.method ~= "local" then return false end
		end
	end
	return true
end

function M.is_local(cx: Cx, pane: number): boolean
	return M.local_host(pane_host(cx, pane))
end

function M.local_cwd(cx: Cx, pane: number?): string?
	local info = if pane and M.is_local(cx, pane) then cx.session:pane(pane) else nil
	if info and info.cwd and info.cwd:sub(1, 1) == "/" then return info.cwd end
	return nil
end

function M.button(label: string, action: string, props: ButtonProps?): Node
	local p: ButtonProps = props or {}
	p.size = "sm"
	p.actions = { click = action }
	return ui.button(label, p)
end

function M.clip(text: string, limit: number): string
	if #text <= limit then return text end
	local boundary = utf8.offset(text, 0, limit + 1)
	return string.sub(text, 1, (boundary or limit + 1) - 1) .. "…"
end

-- Keep both the row count and repeated labels within the canvas node and byte limits.
M.PAGE = 40
M.offset = 0

function M.clamp_page(total: number)
	M.offset = math.min(M.offset, math.floor(math.max(0, total - 1) / M.PAGE) * M.PAGE)
end

function M.pagination(children: { Node }, total: number)
	if total <= M.PAGE and M.offset == 0 then return end
	table.insert(children, ui.row({
		M.button("Previous", "page-prev", { disabled = M.offset == 0 }),
		ui.text(`{math.min(total, M.offset + 1)}–{math.min(total, M.offset + M.PAGE)} of {total}`),
		M.button("Next", "page-next", { disabled = M.offset + M.PAGE >= total }),
	}))
end

type Project = {
	sidebar: number, target: number, cwd: string, root: string, host: string, is_local: boolean,
	repo: GitRepo?, added: number?, removed: number?, servers: number?,
	git_due: number, servers_due: number, timer: TimerHandle?,
}
M.project = nil :: Project?
M.collapsed = tern.kv.get("project-collapsed") == true

function M.project_header(p: Project?): Node
	local items: { Node } = {}
	local hide = M.button("", "hide-sidebar", { icon = "sidebar", variant = "quiet", title = "Hide OMP sidebar", aria = "Hide OMP sidebar" })
	if not p then
		table.insert(items, ui.node("row", { role = "omp-sidebar-line", align = "center" }, { ui.text("OMP Sidebar"), hide }))
	else
		local name = p.root:match("[^/]+/?$") or p.root
		local title = if M.collapsed then "Expand project" else "Collapse project"
		table.insert(items, ui.node("row", { role = "omp-sidebar-line", align = "center", gap = "xs" }, {
			M.button((if M.collapsed then "▸ " else "▾ ") .. M.clip(name, 26), "toggle-project", {
				variant = "quiet", title = title .. " · " .. M.clip(p.root, 400), aria = title .. ": " .. M.clip(name, 80),
			}),
			ui.node("row", { align = "center", gap = "xs" }, {
				ui.badge(M.clip(p.host, 18), if p.is_local then "neutral" else "info"), hide,
			}),
		}))
		if not M.collapsed and p.is_local then
			local facts = {}
			local repo = p.repo
			if repo then
				local branch = if type(repo.branch) == "string" and repo.branch ~= "" then repo.branch
					elseif type(repo.head) == "string" then repo.head:sub(1, 8) else "HEAD"
				local ahead = if repo.ahead > 0 then ` ↑{repo.ahead}` else ""
				local behind = if repo.behind > 0 then ` ↓{repo.behind}` else ""
				table.insert(facts, ui.node("text", {
					text = M.clip(branch, 20) .. ahead .. behind, title = M.clip(branch, 256), tone = "accent",
				}))
			end
			if p.added and p.removed then
				table.insert(facts, ui.text({ ui.span(`+{p.added}`, "success"), ui.span(` −{p.removed}`, "error") }))
			end
			if p.servers and p.servers > 0 then
				table.insert(facts, M.button(if p.servers == 1 then "1 server" else `{p.servers} servers`, "project-servers", {
					variant = "quiet", title = "Local TCP listeners in this project",
				}))
			end
			table.insert(items, ui.node("row", { role = "omp-sidebar-line", align = "center", gap = "xs" }, facts))
		end
	end
	return ui.node("col", { key = "project", role = if M.collapsed then nil else "omp-project-expanded" }, items)
end

local function header_patch(p: Project?): CanvasChange
	local nodes: { [string]: Node | false } = { project = M.project_header(p) }
	return { set = nodes }
end

function M.paint_project(cx: Cx, p: Project)
	if M.project == p and M.owns_canvas(cx, p.sidebar) then
		cx.canvas:set(p.sidebar, header_patch(p))
	end
end

function M.line_totals(status: GitStatus): (number, number)
	local added, removed = 0, 0
	for _, file in status.staged do
		local stat = file.staged_stat
		if stat then added += stat[1]; removed += stat[2] end
	end
	for _, file in status.unstaged do
		local stat = file.unstaged_stat
		if stat then added += stat[1]; removed += stat[2] end
	end
	return added, removed
end

M.VIEWS = {
	{ "agents", "Agents" }, { "history", "History" }, { "todo", "Todo" },
	{ "changes", "Changes" }, { "servers", "Servers" }, { "scratch", "Scratch" },
}

local function key_body(body: Node)
	local props: { [string]: any } = body.p or {}
	props.key = "body"
	body.p = props
end

function M.view(mode: string, body: Node): Node
	key_body(body)
	local tabs = {}
	for _, tab in M.VIEWS do
		table.insert(tabs, M.button(tab[2], "select-" .. tab[1], { on = mode == tab[1], grow = 1, basis = "content" }))
	end
	local rows = {
		M.project_header(M.project),
		ui.node("row", { wrap = true, gap = "xs" }, tabs),
		ui.rule(""),
		body,
	}
	if mode == "scratch" then return ui.node("col", { gap = "sm", role = "omp-sidebar-scratch" }, rows) end
	return ui.col(rows)
end

local painted: { pane: number, revision: number, mode: string, digest: string? }? = nil
local retrying = false

-- A canvas just opened can take paints before Tern lists it. Views cache their inputs, so repaint once it appears.
local function retry_paint(pane: number)
	if retrying then return end
	retrying = true
	M.revision += 1
	local deadline = tern.now() + 5000
	local function check(cx: Cx?)
		if not cx or not cx.session:pane(pane) then retrying = false; return end
		if listed(cx, pane) then
			retrying = false
			M.refresh(cx)
		elseif tern.now() < deadline then
			tern.timer(120, check)
		else
			retrying = false
		end
	end
	tern.timer(120, check)
end

function M.paint(cx: Cx, pane: number, mode: string, body: Node)
	key_body(body)
	-- Scratch and Todo already compare their inputs before building nodes.
	local digest = if mode == "scratch" or mode == "todo" then nil else tern.sha256(tern.json.encode(body))
	local last = painted
	local same = last and last.pane == pane and last.revision == M.revision and last.mode == mode
	if same and digest and last and last.digest == digest then return end
	if not M.owns_canvas(cx, pane) then
		if not listed(cx, pane) then retry_paint(pane) end
		return
	end
	if same then
		local nodes: { [string]: Node | false } = { body = body }
		cx.canvas:set(pane, { set = nodes })
	else
		cx.canvas:set(pane, { view = M.view(mode, body) })
	end
	painted = { pane = pane, revision = M.revision, mode = mode, digest = digest }
end

function M.no_session(): Node
	return ui.node("empty", { icon = "app-omp", title = "No OMP session in this tab", text = "Run omp here to follow it." })
end

function M.local_helper(argv: { string }, stdin: string, done: (cx: Cx, value: any) -> (), timeout: number?): boolean
	return pcall(function()
		tern.process.run(argv, { stdin = stdin, timeout_ms = timeout or 5000 }, function(result: ProcessResult, current: Cx?)
			if not current then return end
			if result.status ~= 0 then done(current, nil); return end
			local decoded, value = pcall(tern.json.decode, result.stdout)
			done(current, if decoded and type(value) == "table" then value else nil)
		end)
	end)
end

function M.clear_project()
	if M.project and M.project.timer then M.project.timer:cancel() end
	M.project = nil
end

function M.update_totals(cx: Cx, p: Project, status: GitStatus?)
	local added, removed
	if status then added, removed = M.line_totals(status) end
	if p.added == added and p.removed == removed then return end
	p.added, p.removed = added, removed
	M.paint_project(cx, p)
end

function M.apply_repo(cx: Cx, active: Project, repo: GitRepo?, mode: string)
	local root = if repo then repo.root else active.cwd
	local previous = active.repo
	local changed = root ~= active.root or not M.collapsed and ((repo == nil) ~= (previous == nil)
		or (repo and previous and (repo.branch ~= previous.branch or repo.ahead ~= previous.ahead
			or repo.behind ~= previous.behind or repo.head ~= previous.head)))
	if root ~= active.root then
		active.servers, active.added, active.removed = nil, nil, nil
		active.servers_due = 0
	end
	active.root, active.repo = root, repo
	local now = tern.now()
	if repo then
		M.cache_root(active.cwd, root, now, true)
	else
		M.roots[active.cwd] = nil
		active.added, active.removed = nil, nil
	end
	if changed then M.paint_project(cx, active) end
	if M.collapsed then return end
	if repo and mode ~= "changes" then
		cx.git:status(repo):next(function(status, _, latest)
			if latest and M.project == active and active.repo == repo then M.update_totals(latest, active, status) end
		end)
	end
	if mode ~= "servers" and now >= active.servers_due then
		active.servers_due = now + 30000
		M.local_helper({ "/usr/bin/python3", "servers.py", "--count", root }, "", function(latest, result)
			if M.project ~= active or active.root ~= root then return end
			local count = if result then result.count else nil
			if active.servers == count then return end
			active.servers = count
			M.paint_project(latest, active)
		end)
	end
end

function M.refresh_project(cx: Cx, sidebar: number, target: number?, mode: string)
	local info = if target then cx.session:pane(target) else nil
	local cwd = if info then info.cwd else nil
	if not target or not cwd or cwd == "" then
		if M.project then
			M.clear_project()
			cx.canvas:set(sidebar, header_patch(nil))
		end
		return
	end
	local p = M.project
	if not p or p.sidebar ~= sidebar or p.target ~= target or p.cwd ~= cwd then
		M.clear_project()
		local host = pane_host(cx, target)
		local on_device = M.local_host(host)
		local name = if on_device then "Local" elseif host then host.name else "Unknown host"
		local fresh: Project = { sidebar = sidebar, target = target, cwd = cwd, root = cwd, host = name, is_local = on_device,
			git_due = 0, servers_due = 0 }
		M.project = fresh
		M.paint_project(cx, fresh)
	end
	local active = assert(M.project)
	if not active.is_local then return end
	-- Changes supplies its own fresh descriptor and status on every scan.
	if mode == "changes" then active.git_due = 0; return end
	local now = tern.now()
	if not M.collapsed and not active.timer then
		active.timer = tern.timer(15000, function(current: Cx?)
			active.timer = nil
			if not current or M.project ~= active or not M.shown or M.shown.pane ~= sidebar then return end
			M.refresh_project(current, sidebar, target, M.selected[M.shown.tab] or "history")
		end)
	end
	if now < active.git_due or (M.collapsed and active.git_due ~= 0) then return end
	local due = now + 15000
	active.git_due = due
	cx.git:repo(target):next(function(repo, _, current)
		if not current or M.project ~= active or active.git_due ~= due or not current.session:pane(sidebar) then return end
		M.apply_repo(current, active, repo, mode)
	end)
end

-- Never interpret a remote cwd as a local path. A failed Git lookup isn't necessarily a non-repo.

function M.project_root(cx: Cx, pane: number, done: (Cx, string?, string?) -> ())
	local cwd = M.local_cwd(cx, pane)
	if not cwd then
		done(cx, nil, "Focus a local terminal in a project.")
		return
	end
	local known = M.roots[cwd]
	if known then
		if known.expires > tern.now() then done(cx, known.path); return end
		M.roots[cwd] = nil
	end
	local function resolved(current: Cx, root: string?, err: string?, git: boolean?)
		if M.local_cwd(current, pane) ~= cwd then
			done(current, nil, "The project changed. Try again.")
			return
		end
		if root then M.cache_root(cwd, root, tern.now(), git == true) end
		done(current, root, err)
	end
	cx.git:repo(pane):next(function(repo, err, current)
		if not current then return end
		if repo then resolved(current, repo.root, nil, true); return end
		if M.local_cwd(current, pane) ~= cwd then resolved(current, nil, err); return end
		if not M.local_helper({ "/usr/bin/python3", "servers.py", cwd, "root" }, "", function(latest, result)
			resolved(latest, result and result.root, (result and result.error) or err)
		end) then resolved(current, nil, err) end
	end)
end

function M.workspace_pane(cx: Cx, tab: number, focused: number?, agent: AgentBlock?): number?
	local pane = if focused then cx.session:pane(focused) else nil
	if pane and (pane.kind == "terminal" or pane.kind == "agent") and pane.cwd ~= "" then return focused end
	local last = M.work[tab]
	if last and cx.session:tab_of(last) == tab then return last end
	if agent then return agent.pane end
	for _, other in cx.session:panes() do
		if other.tab == tab and (other.kind == "terminal" or other.kind == "agent") and other.cwd ~= "" then
			return other.pane
		end
	end
	return nil
end

function M.schedule()
	if queued then return end
	queued = true
	tern.timer(120, function(cx: Cx?)
		queued = false
		if cx then M.refresh(cx) end
	end)
end

function M.refocus(cx: Cx, tab: number)
	local pane = M.work[tab]
	if pane and cx.session:tab_of(pane) == tab then cx.layout:focus(pane) end
end

return M
