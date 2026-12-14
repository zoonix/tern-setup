--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")

type Cx = WindowCx
local ui = tern.ui
local M = {}

local scratch_dir = tern.plugin.data .. "/scratch/"
local preparing: { [string]: boolean } = {}
local canonical = false

function M.path(root: string, archive: boolean?): string
	return scratch_dir .. tern.sha256(root) .. (if archive then "/archive.md" else "/scratch.md")
end

-- Match Tern's canonical editor paths even when the data folder is reached through a symlink.

local function prepare_scratch(cx: Cx, root: string, done: (Cx) -> ())
	if preparing[root] then cx:toast("info", "Scratch is opening. Try again."); return end
	preparing[root] = true
	local ok = pcall(function()
		tern.process.run({ "/bin/sh", "-c", [[
umask 077
cd "$TERN_PLUGIN_DATA" && mkdir -p "scratch/$1" && cd scratch &&
    : >> "$1/scratch.md" && pwd -P
]], "sh", tern.sha256(root) }, { timeout_ms = 5000 }, function(result: ProcessResult, current: Cx?)
			preparing[root] = nil
			if not current then return end
			if result.status ~= 0 then
				current:toast("error", "Could not prepare Scratch", result.stderr)
				return
			end
			scratch_dir = result.stdout:gsub("\n$", "") .. "/"
			canonical = true
			done(current)
		end)
	end)
	if not ok then
		preparing[root] = nil
		cx:toast("error", "Could not prepare Scratch storage.")
	end
end

local function file_pane(cx: Cx, path: string): PaneInfo?
	for _, pane in cx.session:panes() do
		if pane.kind == "file" and pane.path == path then return pane end
	end
	return nil
end

local function under_sidebar(cx: Cx, tab: number, sidebar: number): (TabTree?, number?)
	local layout = cx.session:layout(tab)
	if not layout then return nil, nil end
	local function find(tree: TabTree): TabTree?
		if tree.pane then return nil end
		if tree.split == "down" and tree[1].pane == sidebar and tree[2].pane then return tree end
		return find(tree[1]) or find(tree[2])
	end
	local split = find(layout.root)
	return split, if split then split[2].pane else nil
end

-- Only manage our own editor, never a project's existing scratch.md.

function M.docked(cx: Cx, tab: number, sidebar: number): number?
	local _, id = under_sidebar(cx, tab, sidebar)
	local info = if id then cx.session:pane(id) else nil
	local path = if info and info.kind == "file" then info.path else nil
	return if path and path:sub(1, #scratch_dir) == scratch_dir and path:sub(-11) == "/scratch.md" then id else nil
end

-- Saves first so the last keystrokes never wait on auto-save; a failed save keeps the editor open.
local closing_scratch: { [number]: boolean } = {}

function M.close(cx: Cx, pane: number)
	local info = cx.session:pane(pane)
	local path = if info then info.path else nil
	if not path or closing_scratch[pane] then return end
	closing_scratch[pane] = true
	cx.docs:save(path):next(function(saved, err, current)
		closing_scratch[pane] = nil
		if not current then return end
		local editor = current.session:pane(pane)
		local same = editor and editor.kind == "file" and editor.path == path
		local file = if saved and same then current.session:read(pane, { lines = 1 }) else nil
		local clean = type(file) == "table" and file.kind == "file" and not file.dirty
		if clean then
			current.layout:close(pane)
		elseif not saved then
			current:toast("error", "Could not save the scratch pad", err)
		elseif same then
			current:toast("info", "Scratch changed while saving. The editor is still open.")
		end
	end)
end

-- The scratch pad is Tern's own file editor (auto-save, undo, paste) docked under the tab strip.

local function dock_scratch(cx: Cx, sidebar: number, tab: number, root: string): number?
	local path = M.path(root)
	local docked = M.docked(cx, tab, sidebar)
	local info = if docked then cx.session:pane(docked) else nil
	if not info or info.path ~= path then
		-- Wait for a confirmed save before replacing the editor.
		if docked then M.close(cx, docked); return nil end
		local pane = file_pane(cx, path)
		local id
		if pane then
			id = pane.pane
		else
			id = cx.docs:open(path, { how = "below" })
		end
		if not cx.layout:move(id, sidebar, "down", { focus = true }) then
			cx:toast("error", "Could not open the scratch pad in the sidebar")
			return nil
		end
		-- The split's cell size is available after its first layout.
		tern.timer(150, function(current: Cx?)
			if not current or M.docked(current, tab, sidebar) ~= id then return end
			current.layout:resize(id, "up", 200)
			-- Leave room for the project header, Scratch toolbar and session dock.
			current.layout:resize(id, "up", if Sidebar.collapsed then -7 else -9)
		end)
		return id
	end
	return docked
end

type Scratch = {
	root: string, sidebar: number, text: string?, rendered: number?,
	reading: boolean?, importing: boolean?, saving: boolean?, save_error: boolean?,
}
M.by_tab = {} :: { [number]: Scratch }

local function active(cx: Cx, tab: number, state: Scratch): boolean
	return M.by_tab[tab] == state and Sidebar.selected[tab] == "scratch" and cx.session:tab_of(state.sidebar) == tab
end

local function view(state: Scratch): Node
	local controls = { Sidebar.button("Boards", "scratch-boards", { title = "Open a project board" }) }
	if tern.fs.exists(M.path(state.root, true)) then
		table.insert(controls, Sidebar.button("Archived", "scratch-show-archive", { title = "Open the existing Scratch archive" }))
	end
	if state.text == "" and tern.fs.exists(state.root .. "/scratch.md") then
		table.insert(controls, Sidebar.button("Import scratch.md", "scratch-import", { title = "Copy this project's scratch.md into the empty pad" }))
	end
	return ui.row(controls)
end

local function save_scratch(cx: Cx, state: Scratch)
	if state.saving then return end
	state.saving = true
	cx.docs:save(M.path(state.root)):next(function(saved, err, current)
		state.saving = nil
		if not saved and not state.save_error and current then
			current:toast("error", "Could not save the scratch pad", err)
		end
		state.save_error = not saved
	end)
end

local function read(cx: Cx, tab: number, state: Scratch)
	if state.reading or state.importing then return end
	state.reading = true
	cx.docs:read(M.path(state.root)):next(function(text, _, current)
		state.reading = nil
		if not current or not active(current, tab, state) or state.importing or text == state.text then return end
		local was_empty = state.text == ""
		state.text = text
		if was_empty ~= (text == "") then
			state.rendered = Sidebar.revision
			current.canvas:set(state.sidebar, { view = Sidebar.view("scratch", view(state)) })
		end
	end)
end

local function import_note(cx: Cx, tab: number, state: Scratch)
	if state.importing or state.text ~= "" then return end
	state.importing = true
	local path = M.path(state.root)
	cx.docs:read(state.root .. "/scratch.md"):next(function(note, err, current)
		if not current or not active(current, tab, state) or not note then
			state.importing = nil
			if current and active(current, tab, state) then current:toast("error", "Could not import scratch.md", err) end
			return
		end
		current.docs:read(path):next(function(live, failure, latest)
			if not latest or not active(latest, tab, state) or live ~= "" then
				state.importing = nil
				if latest and active(latest, tab, state) then
					latest:toast("info", "Scratch is no longer empty or could not be read.", failure)
				end
				return
			end
			latest.docs:append(path, note):next(function(result, problem, final)
				state.importing = nil
				if not final then return end
				if not result then final:toast("error", "Could not import scratch.md", problem); return end
				save_scratch(final, state)
				read(final, tab, state)
			end)
		end)
	end)
end

function M.append(cx: Cx, root: string, content: string)
	local path = M.path(root)
	local function append(after: Cx)
		after.docs:read(path):next(function(live, err, ready)
			if not ready then return end
			if not live then ready:toast("error", "Could not read Scratch", err); return end
			local prefix = if live == "" or live:sub(-1) == "\n" then "" else "\n"
			ready.docs:append(path, prefix .. content .. "\n"):next(function(result, failure, updated)
				if not updated then return end
				if not result then updated:toast("error", "Could not add note", failure); return end
				updated.docs:save(path):next(function(saved, problem, final)
					if not final then return end
					if saved then final:toast("success", "Saved note to Scratch", root)
					else final:toast("error", "Could not save Scratch", problem) end
				end)
			end)
		end)
	end
	if canonical and tern.fs.exists(path) then append(cx) else prepare_scratch(cx, root, append) end
end

function M.prompt_note(cx: Cx, root: string)
	local folder = root:match("[^/]+$") or root
	cx:prompt({ placeholder = "Scratch note · " .. Sidebar.clip(folder, 60), icon = "plus", action = "add" }):next(function(text, _, current)
		local note = if text then text:match("^%s*(.-)%s*$") else nil
		if current and note and note ~= "" then M.append(current, root, note) end
	end)
end

local function first_task(text: string): string?
	local fence = ""
	for line in text:gmatch("[^\n]+") do
		line = line:gsub("\r$", "")
		local ticks, rest = line:match("^ ? ? ?(```+)(.*)$")
		if not ticks then ticks, rest = line:match("^ ? ? ?(~~~+)(.*)$") end
		if fence ~= "" then
			if ticks and rest and #ticks >= #fence and ticks:sub(1, 1) == fence:sub(1, 1) and rest:match("^%s*$") then
				fence = ""
			end
		elseif ticks and rest and (ticks:sub(1, 1) == "~" or not rest:find("`", 1, true)) then
			fence = ticks
		else
			local label = line:match("^ ? ? ?[-+*][ \t]+%[ %][ \t]+(.*)$")
			if label and label:find("%S") then return label end
		end
	end
	return nil
end

function M.run_next(cx: Cx, tab: number, state: Scratch)
	local snapshot = state.text
	local task = if snapshot then first_task(snapshot) else nil
	if not task then cx:toast("info", "No open checkbox in this private note."); return end
	if task:match("^%s*/") then cx:toast("error", "A task starting with / could run an OMP command."); return end
	local agent = Agents.source(cx, tab, nil)
	if not agent or Agents.preferred[tab] ~= agent.pane then cx:toast("error", "Choose an OMP session first."); return end
	local revision = Sidebar.revision
	local function unchanged(current: Cx): boolean
		return active(current, tab, state) and Sidebar.revision == revision and state.text == snapshot
			and Agents.preferred[tab] == agent.pane
	end
	Sidebar.project_root(cx, agent.pane, function(current, root, err)
		if not unchanged(current) then return end
		if root ~= state.root then
			current:toast("error", "Scratch and OMP projects differ", err or "Choose an OMP session in " .. state.root)
			return
		end
		current.docs:read(M.path(state.root)):next(function(live, failure, latest)
			if not latest or not unchanged(latest) then return end
			if live ~= snapshot then latest:toast("info", "The scratch pad changed or could not be read. Try again.", failure); return end
			local target = Agents.source(latest, tab, nil)
			if target and target.pane == agent.pane then Agents.paste_prompts(latest, target, { task }) end
		end)
	end)
end

local function project_boards(cx: Cx, tab: number, state: Scratch)
	local revision = Sidebar.revision
	cx.board:boards():next(function(boards, err, current)
		if not current or revision ~= Sidebar.revision or not active(current, tab, state) then return end
		if not boards then current:toast("error", "Could not list boards", err); return end
		local items: { PickItem } = {}
		local prefix = state.root .. "/"
		for _, board in boards do
			if board.path:sub(1, #prefix) == prefix then
				table.insert(items, { label = board.path:sub(#prefix + 1), path = board.path })
			end
		end
		if #items == 0 then
			current:toast("info", "No project boards found", "Focus the project terminal and run New board block (⌥⌘K).")
			return
		end
		current:pick({ placeholder = "Open project board", items = items }):next(function(choice, _, latest)
			if latest and choice and revision == Sidebar.revision and active(latest, tab, state) then
				latest.board:open(choice.path, { how = "tab" })
			end
		end)
	end)
end

function M.show(cx: Cx, sidebar: number, tab: number, target: number?, update: Sidebar.Update)
	local request = Sidebar.revision
	if not target then
		M.by_tab[tab] = nil
		local old = M.docked(cx, tab, sidebar)
		if old then M.close(cx, old) end
		update(cx, ui.text("Focus a local terminal in a project."))
		return
	end
	Sidebar.project_root(cx, target, function(current, root, err)
		if request ~= Sidebar.revision or Sidebar.selected[tab] ~= "scratch" or current.session:tab_of(sidebar) ~= tab then return end
		if not root then
			M.by_tab[tab] = nil
			local old = M.docked(current, tab, sidebar)
			if old then M.close(current, old) end
			update(current, ui.text(err or "Could not resolve project."))
			return
		end
		local state = M.by_tab[tab]
		local previous = M.docked(current, tab, sidebar)
		local editor = if previous then current.session:pane(previous) else nil
		if previous and editor and editor.path ~= M.path(root) then
			M.by_tab[tab] = nil
			update(current, ui.text("Waiting for the previous scratch pad to save…"))
			if not closing_scratch[previous] then M.close(current, previous) end
			return
		end
		if not state or state.root ~= root or state.sidebar ~= sidebar then
			if not canonical or not tern.fs.exists(M.path(root)) then
				M.by_tab[tab] = nil
				update(current, ui.text("Opening scratch pad…"))
				if not preparing[root] then prepare_scratch(current, root, Sidebar.refresh) end
				return
			end
			local fresh: Scratch = { root = root, sidebar = sidebar }
			M.by_tab[tab] = fresh
			state = fresh
		end
		if state.rendered ~= Sidebar.revision then
			update(current, view(state))
			state.rendered = Sidebar.revision
		end
		local pane = dock_scratch(current, sidebar, tab, root)
		local file = if pane then current.session:read(pane, { lines = 1 }) else nil
		if type(file) == "table" and file.kind == "file" and file.dirty then save_scratch(current, state) end
		read(current, tab, state)
	end)
end

function M.action(cx: Cx, tab: number, event: CanvasAction): boolean
	local state = M.by_tab[tab]
	if not state or state.sidebar ~= event.pane then return false end
	if event.act == "scratch-show-archive" then
		cx.docs:open(M.path(state.root, true), { how = "tab" })
	elseif event.act == "scratch-boards" then
		project_boards(cx, tab, state)
	elseif event.act == "scratch-import" then
		import_note(cx, tab, state)
	else
		return false
	end
	return true
end

return M
