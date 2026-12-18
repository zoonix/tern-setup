--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")
local History = require("./history")
local review_selection = require("./review_selection")
local Handoff = require("./handoff")
local Scratch = require("./scratch")
local Changes = require("./changes")
local Servers = require("./servers")

type Cx = WindowCx

local function project_action(cx: Cx, tab: number, focused: number, mode: string)
	local shown = Sidebar.shown
	if not shown or shown.tab ~= tab or Sidebar.selected[tab] ~= mode or cx.session:tab_of(shown.pane) ~= tab then
		cx:toast("info", `Open OMP {mode} in this tab first.`)
		return
	end
	local pane = shown.pane
	local target = Sidebar.workspace_pane(cx, tab, focused, Agents.source(cx, tab, nil))
	if not target then cx:toast("error", "Focus a local terminal in a project."); return end
	local revision, agent = Sidebar.revision, Agents.preferred[tab]
	local function checked(root: string, run: (Cx) -> ())
		Sidebar.project_root(cx, target, function(current, actual, err)
			if actual ~= root or revision ~= Sidebar.revision or Sidebar.shown ~= shown or Sidebar.selected[tab] ~= mode
				or current.session:focused() ~= focused or current.session:tab_of(focused) ~= tab
				or current.session:tab_of(pane) ~= tab or current.session:tab_of(target) ~= tab or Agents.preferred[tab] ~= agent then
				current:toast("info", "Project or session changed. Try again.", err)
				return
			end
			run(current)
		end)
	end
	if mode == "scratch" then
		local state = Scratch.by_tab[tab]
		if not state or state.sidebar ~= pane then cx:toast("info", "Wait for Scratch to open."); return end
		local text = state.text
		checked(state.root, function(current)
			if Scratch.by_tab[tab] ~= state or state.text ~= text then current:toast("info", "Scratch changed. Try again."); return end
			Scratch.run_next(current, tab, state)
		end)
	elseif mode == "changes" then
		local state = Changes.state
		local preview = state and state.preview
		if not state or state.pane ~= pane or not preview or preview.loading or preview.error or not preview.patch or preview.patch == "" then
			cx:toast("info", "Open a text diff in Changes first.")
			return
		end
		local id = preview.id
		checked(state.root, function(current)
			if Changes.state ~= state or state.preview ~= preview or preview.id ~= id or preview.loading or preview.error then
				current:toast("info", "Diff changed. Try again.")
				return
			end
			Changes.action(current, tab, { pane = pane, owner = "omp-sidebar", node = "", act = `review-patch-{id}` })
		end)
	else
		local state = Servers.state
		if not state or state.pane ~= pane or state.target ~= target or not state.data.root then
			cx:toast("info", "Wait for Servers to load this project.")
			return
		end
		local selection = state.data.selection
		checked(state.data.root, function(current)
			if Servers.state ~= state or state.data.selection ~= selection then current:toast("info", "Servers changed. Try again."); return end
			Servers.start_workspace(current, pane)
		end)
	end
end

return function(show_view: (Cx, string) -> ())
	local function register(id: string, title: string, icon: string, mode: string?)
		tern.command({ id = id, title = title, icon = icon, run = function(cx: Cx)
			local focused = cx.session:focused()
			local tab = if focused then cx.session:tab_of(focused) else nil
			if not focused or not tab then cx:toast("info", "Focus a tab first."); return end
			if mode then project_action(cx, tab, focused, mode); return end
			if id == "review-selection" then
				review_selection(cx, focused, function(current, text) Handoff.choose(current, text, nil) end)
				return
			end
			local preferred = Agents.preferred[tab]
			local agent = Agents.source(cx, tab, if preferred then nil else focused)
			if not agent or (preferred and preferred ~= agent.pane) then cx:toast("info", "Choose an OMP session in this tab first."); return end
			Agents.preferred[tab] = agent.pane
			if id == "handoff" then
				Handoff.start(cx, agent)
			elseif id == "search-history" then
				show_view(cx, "history")
				History.read(cx, agent)
				History.action(cx, tab, "history-search")
			else
				History.latest(cx, agent, id == "reuse-last-prompt")
			end
		end })
	end
	register("review-selection", "Review selection with OMP", "search")
	register("handoff", "Hand off OMP context", "app-omp")
	register("search-history", "Search OMP history", "search")
	register("copy-last-reply", "Copy last OMP reply", "copy")
	register("reuse-last-prompt", "Reuse last OMP prompt", "arrow-left")
	register("run-next", "Run next Scratch task", "play", "scratch")
	register("review-diff", "Review current diff with OMP", "diff", "changes")
	register("start-workspace", "Start workspace", "play", "servers")
end
