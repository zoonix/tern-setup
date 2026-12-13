--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")
local Todo = require("./todo")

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
    : >> "$1/scratch.md" && : >> "$1/archive.md" && pwd -P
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

function M.close(cx: Cx, pane: number, done: ((Cx, boolean) -> ())?)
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
		if done then done(current, clean) end
	end)
end

-- The scratch pad is Tern's own file editor (auto-save, undo, paste) docked under the tab strip.

local function dock_scratch(cx: Cx, sidebar: number, tab: number, root: string, line: number?): number?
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
			id = cx.docs:open(path, { how = "below", line = line })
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

type ScratchTask = { line: number, status: number, label: string, in_omp: boolean? }
type ScratchScan = { lines: { string }, open: { ScratchTask }, done: { [number]: boolean }, count: number, fenced: { [number]: boolean } }
type Scratch = {
	root: string, sidebar: number, text: string?, scan: ScratchScan?, tasks: boolean, rendered: number?,
	version: number, busy: boolean?, reading: boolean?, saving: boolean?, save_error: boolean?,
	undo: { before: string, after: string }?,
	picks: { [number]: boolean }?,
	pick_revision: number?,
}
M.by_tab = {} :: { [number]: Scratch }
local scratch_version = 0

function M.scan(text: string): ScratchScan
	local scan: ScratchScan = { lines = text:split("\n"), open = {}, done = {}, count = 0, fenced = {} }
	local fence = ""
	for i, raw in scan.lines do
		local line = raw:gsub("\r$", "")
		local ticks, rest = line:match("^ ? ? ?(```+)(.*)$")
		if not ticks then ticks, rest = line:match("^ ? ? ?(~~~+)(.*)$") end
		if fence ~= "" then
			scan.fenced[i] = true
			if ticks and rest and #ticks >= #fence and ticks:sub(1, 1) == fence:sub(1, 1) and rest:match("^%s*$") then
				fence = ""
			end
		elseif ticks and rest and (ticks:sub(1, 1) == "~" or not rest:find("`", 1, true)) then
			fence = ticks
			scan.fenced[i] = true
		else
			local status, mark, label = line:match("^ ? ? ?[-+*][ \t]+%[()([ xX])%][ \t]+(.*)$")
			if status and mark == " " and label and label:find("%S") then
				table.insert(scan.open, { line = i, status = status, label = label })
			elseif mark and mark ~= " " then
				scan.done[i] = true
				scan.count += 1
			elseif line:match("^ ? ? ?[-+*][ \t]+%[[xX]%]$") then
				scan.done[i] = true
				scan.count += 1
			end
		end
	end
	return scan
end

function M.set_text(state: Scratch, text: string)
	if state.text == text then return end
	state.text = text
	state.scan = M.scan(text)
	-- Never apply line-number selections to a different document revision.
	if state.picks then state.picks = {} end
	if state.undo and state.undo.after ~= text then state.undo = nil end
	scratch_version += 1
	state.version = scratch_version
end

function M.mark_matches(state: Scratch, phases: { any }?)
	local scan = state.scan
	if not scan then return end
	local have = Todo.omp_tasks(phases)
	for _, task in scan.open do
		local present = have[Todo.task_key(task.label)]
		if task.in_omp ~= present then
			task.in_omp = present
			state.rendered = nil
		end
	end
end

function M.view(state: Scratch): Node
	local scan = state.scan
	local controls = {}
	local add = Sidebar.button("Add", "scratch-add", { icon = "plus", title = "Add a task" })
	-- The pad outlives a session and OMP's todo list doesn't, so tasks move between them.
	local bridge = {
		Sidebar.button("To OMP", `scratch-push-{state.version}`, { icon = "arrow-right", title = "Add the open tasks to OMP's todo list" }),
		Sidebar.button("From OMP", `scratch-pull-{state.version}`, { icon = "arrow-left", title = "Save OMP's unfinished todos here" }),
	}
	local picks = state.picks
	local undo = if state.undo then Sidebar.button("Undo", `scratch-undo-{state.version}`) else nil
	if state.tasks then
		table.insert(controls, Sidebar.button("Back to pad", "scratch-back"))
		if scan then
			table.insert(controls, add)
			table.insert(controls, Sidebar.button("Run next", `scratch-next-{state.version}`, {
				disabled = #scan.open == 0, title = "Send the first open task as a prompt without checking it off",
			}))
		end
	elseif scan then
		table.insert(controls, Sidebar.button(`Open tasks ({#scan.open})`, "scratch-open"))
		table.insert(controls, add)
		if state.text == "" and tern.fs.exists(state.root .. "/scratch.md") then
			table.insert(controls, Sidebar.button("Import scratch.md", "scratch-import", { title = "Copy this project's scratch.md into the empty pad" }))
		end
	end
	if undo then table.insert(controls, undo) end
	local children = { ui.row(controls) }
	if not scan then
		table.insert(children, ui.text("Could not read the scratch pad."))
	elseif state.tasks then
		if picks then
			local count = 0
			for _ in picks do count += 1 end
			table.insert(children, ui.row({
				Sidebar.button("Cancel", "scratch-select"),
				Sidebar.button(`To OMP ({count})`, `scratch-selected-{state.version}`, { disabled = count == 0 }),
			}))
		else
			table.insert(children, ui.row({ Sidebar.button("Select", "scratch-select", { disabled = #scan.open == 0 }), bridge[1], bridge[2] }))
		end
		if #scan.open == 0 then table.insert(children, ui.text("No open tasks")) end
		Sidebar.clamp_page(#scan.open)
		for i = Sidebar.offset + 1, math.min(#scan.open, Sidebar.offset + Sidebar.PAGE) do
			local task = scan.open[i]
			local address = `{state.version}-{task.line}`
			local label = Sidebar.clip(task.label, 160)
			local picked = picks and picks[task.line] == true
			local toggle = if picks then "scratch-pick-" else "scratch-check-"
			local row = { Sidebar.button("", toggle .. address, {
				icon = if picked then "check" else "square", on = picked == true,
				aria = (if picks then "Select: " else "Complete: ") .. label,
				title = if picks then "Select task" else "Complete task",
			}) }
			if task.in_omp then table.insert(row, ui.badge("OMP", "info")) end
			if not picks then
				table.insert(row, Sidebar.button("", "scratch-send-" .. address, { icon = "send", title = "Send to OMP", aria = "Send to OMP: " .. label }))
			end
			table.insert(row, Sidebar.button(label, (if picks then toggle else "scratch-jump-") .. address, { variant = "quiet", title = label }))
			table.insert(children, ui.row(row))
		end
		Sidebar.pagination(children, #scan.open)
	else
		local actions = { Sidebar.button("Turn into task", "scratch-convert") }
		table.move(bridge, 1, #bridge, #actions + 1, actions)
		table.insert(children, ui.row(actions))
		local tools = {}
		if scan.count > 0 then
			table.insert(tools, Sidebar.button(`Archive ({scan.count})`, `scratch-archive-{state.version}`, { title = "Move checked lines to the archive" }))
			table.insert(tools, Sidebar.button("Clear", `scratch-clear-{state.version}`, { title = "Remove completed tasks without archiving" }))
		end
		table.insert(tools, Sidebar.button("Archived", "scratch-show-archive", { title = "Open archived tasks" }))
		table.insert(tools, Sidebar.button("Boards", "scratch-boards", { title = "Open a project board" }))
		table.insert(children, ui.row(tools))
	end
	return ui.col(children)
end

-- Keep receipts across retries, even when another tab opens the same pad.
local copied: { [string]: { [number]: string } } = {}
local archiving: { [string]: boolean } = {}

local function save_scratch(cx: Cx, state: Scratch, path: string, removed: boolean?)
	if state.saving then return end
	state.saving = true
	local receipts = if removed then copied[state.root] else nil
	cx.docs:save(path):next(function(saved, err, current)
		state.saving = nil
		if saved and receipts and copied[state.root] == receipts then copied[state.root] = nil end
		if not saved and not state.save_error and current then
			current:toast("error", "Could not save the scratch pad", err)
		end
		state.save_error = not saved
	end)
end

function M.read(cx: Cx, tab: number, state: Scratch)
	if state.reading or state.busy then return end
	state.reading = true
	local version = state.version
	local path = M.path(state.root)
	cx.docs:read(path):next(function(text, _err, current)
		state.reading = nil
		if not current or M.by_tab[tab] ~= state or state.busy or state.version ~= version or Sidebar.selected[tab] ~= "scratch"
			or current.session:tab_of(state.sidebar) ~= tab then return end
		if text and text == state.text then return end
		state.rendered = Sidebar.revision
		if text then
			M.set_text(state, text)
		else
			state.text, state.scan = nil, nil
		end
		current.canvas:set(state.sidebar, { view = Sidebar.view("scratch", M.view(state)) })
	end)
end

local function archive_tasks(cx: Cx, root: string, lines: { string }, done: (boolean?, string?, Cx?) -> ())
	local destination = M.path(root, true)
	cx.docs:read(destination):next(function(text, err, current)
		if not text or not current then done(nil, err, current); return end
		local function save(latest: Cx)
			latest.docs:save(destination):next(done)
		end
		local receipts = copied[root]
		local batch = lines
		if receipts then
			local counts: { [string]: number } = {}
			for offset, line in receipts do
				if text:sub(offset, offset + #line - 1) == line then
					counts[line] = (counts[line] or 0) + 1
				else
					receipts[offset] = nil
				end
			end
			batch = {}
			for _, line in lines do
				if (counts[line] or 0) > 0 then counts[line] -= 1
				else table.insert(batch, line) end
			end
			if #batch == 0 then save(current); return end
		end
		local prefix = if text == "" or text:sub(-1) == "\n" then "" else "\n"
		current.docs:append(destination, prefix .. table.concat(batch)):next(function(result, failure, latest)
			if result then
				local offsets: { [number]: string } = receipts or {}
				local offset = #text + #prefix + 1
				for _, line in batch do
					offsets[offset] = line
					offset += #line
				end
				copied[root] = offsets
			end
			if not result or not latest then done(nil, failure, latest); return end
			save(latest)
		end)
	end)
end

-- `text` is the lines `scratch-append` adds at the end of the pad.

function M.edit(cx: Cx, tab: number, state: Scratch, act: string, text: string?): boolean
	if not act:match("^scratch%-") then return false end
	local scan, before = state.scan, state.text
	if not scan or before == nil or state.busy then return true end
	if state.saving and (act == "scratch-archive" or act == "scratch-clear") then
		cx:toast("info", "Scratch is saving. Try again.")
		return true
	end
	local path = M.path(state.root)
	local side = state.sidebar
	local docked = M.docked(cx, tab, side)
	if docked then
		local editor = cx.session:pane(docked)
		if not editor or editor.path ~= path or closing_scratch[docked] then
			cx:toast("info", "Wait for the current project's scratch pad to open.")
			return true
		end
	end
	local function show(current: Cx)
		if M.by_tab[tab] == state and Sidebar.selected[tab] == "scratch" and current.session:tab_of(side) == tab then
			current.canvas:set(side, { view = Sidebar.view("scratch", M.view(state)) })
		end
	end
	local function back(current: Cx, line: number?)
		state.tasks = false
		state.picks = nil
		Sidebar.listing[tab] = nil
		Sidebar.save_view(tab)
		show(current)
		local pane = dock_scratch(current, side, tab, state.root, line)
		if pane then current.layout:focus(pane) end
	end
	if act == "scratch-open" and not state.tasks then
		if not docked then return true end
		state.busy = true
		M.close(cx, docked, function(current, saved)
			state.busy = nil
			if not saved or M.by_tab[tab] ~= state or Sidebar.selected[tab] ~= "scratch"
				or current.session:tab_of(side) ~= tab then return end
			state.tasks = true
			Sidebar.listing[tab] = true
			Sidebar.save_view(tab)
			show(current)
			M.read(current, tab, state)
		end)
		return true
	elseif act == "scratch-back" and state.tasks then
		back(cx)
		return true
	end

	local version, row = act:match("^scratch%-%a+%-(%d+)%-(%d+)$")
	local task: ScratchTask? = nil
	if state.tasks and tonumber(version) == state.version then
		for _, entry in scan.open do
			if entry.line == tonumber(row) then task = entry; break end
		end
	end
	if act == "scratch-select" and state.tasks then
		if state.picks then state.picks = nil else state.picks = {} end
		show(cx)
		return true
	elseif task and state.picks and act:match("^scratch%-pick%-") then
		local picks = state.picks
		if picks[task.line] then picks[task.line] = nil else picks[task.line] = true end
		state.pick_revision = (state.pick_revision or 0) + 1
		show(cx)
		return true
	end
	local after: string?
	local cursor: number?
	local append: string?
	local archive: { string }?
	if act == "scratch-import" and before == "" and not state.tasks then
		state.busy = true
		cx.docs:read(state.root .. "/scratch.md"):next(function(note, err, current)
			state.busy = nil
			if not current or M.by_tab[tab] ~= state or Sidebar.selected[tab] ~= "scratch" then return end
			if not note then current:toast("error", "Could not import scratch.md", err); return end
			M.edit(current, tab, state, "scratch-copy", note)
		end)
		return true
	end
	if (act == "scratch-append" or act == "scratch-pull") and text then
		append = text
	elseif act == "scratch-copy" and before == "" then
		after = text
	elseif (act == "scratch-clear" or act == "scratch-archive") and not state.tasks and scan.count > 0 then
		local kept, completed = {}, {}
		for i, line in scan.lines do
			if not scan.done[i] then table.insert(kept, line .. (if i < #scan.lines then "\n" else ""))
			elseif act == "scratch-archive" then table.insert(completed, line .. "\n") end
		end
		after = table.concat(kept)
		if #completed > 0 then archive = completed end
	elseif act == "scratch-undo" and state.undo and state.undo.after == before then
		after = state.undo.before
	elseif act == "scratch-convert" and not state.tasks and docked then
		local file = cx.session:read(docked, { lines = 1 })
		local line = if type(file) == "table" and file.kind == "file" and file.caret then file.caret.line else nil
		if not line then return true end
		-- The toolbar snapshot may predate typing; conversion uses the live caret and text.
		cursor = line
	elseif task and act:match("^scratch%-check%-") then
		local lines = table.clone(scan.lines)
		local line = lines[task.line]
		lines[task.line] = line:sub(1, task.status - 1) .. "x" .. line:sub(task.status + 1)
		after = table.concat(lines, "\n")
	elseif not task or not act:match("^scratch%-jump%-") then
		return true
	end

	local function active(current: Cx): boolean
		return M.by_tab[tab] == state and Sidebar.selected[tab] == "scratch" and current.session:tab_of(side) == tab
			and (not docked or (not closing_scratch[docked] and M.docked(current, tab, side) == docked))
	end
	state.busy = true
	local function apply(live: string?, err: string?, current: Cx?)
		if not current or not active(current) then state.busy = nil; return end
		if not live then
			state.busy = nil
			current:toast("error", "Could not read the scratch pad", err)
			return
		end
		if cursor then
			local file = if docked then current.session:read(docked, { lines = 1 }) else nil
			if type(file) ~= "table" or file.kind ~= "file" or not file.caret or file.caret.line ~= cursor then
				state.busy = nil
				return
			end
			M.set_text(state, live)
			local latest = state.scan :: ScratchScan
			local line = latest.lines[cursor]
			if line and line:find("%S") and not latest.fenced[cursor]
				and not line:match("^%s*[-+*][ \t]+%[[ xX]%]") then
				local lines = table.clone(latest.lines)
				lines[cursor] = "- [ ] " .. (line:gsub("^ ? ? ?[-+*][ \t]+", "", 1))
				after = table.concat(lines, "\n")
			end
		elseif append and (act == "scratch-append" or live == before) then
			M.set_text(state, live)
			after = live .. (if live == "" or live:sub(-1) == "\n" then "" else "\n") .. append .. "\n"
		elseif live ~= before then
			M.set_text(state, live)
			state.busy = nil
			show(current)
			current:toast("info", "The scratch pad changed. Try again.")
			return
		elseif task and after == nil then
			state.busy = nil
			if Sidebar.selected[tab] == "scratch" and M.by_tab[tab] == state and current.session:tab_of(side) == tab then
				back(current, task.line)
			end
			return
		end
		local replacement = after
		if replacement == nil or replacement == live then
			state.busy = nil
			if docked then current.layout:focus(docked) end
			return
		end
		local function changed(result: DocRange?, write_err: string?, latest: Cx?)
			state.busy = nil
			if archive then archiving[state.root] = nil end
			if not latest then return end
			if not result then
				latest:toast("error", "Could not update the scratch pad", write_err)
				M.read(latest, tab, state)
				return
			end
			M.set_text(state, replacement)
			if act == "scratch-clear" or task then state.undo = { before = live, after = replacement }
			elseif act == "scratch-undo" then state.undo = nil end
			save_scratch(latest, state, path, archive ~= nil or act == "scratch-clear")
			show(latest)
			if cursor and docked and Sidebar.selected[tab] == "scratch" and M.by_tab[tab] == state then
				latest.layout:focus(docked)
			end
		end
		-- A literal replacement fails rather than dropping new edits inside the snapshot.
		if archive then
			if archiving[state.root] then state.busy = nil; return end
			archiving[state.root] = true
			archive_tasks(current, state.root, archive, function(saved, save_err, final)
				if not saved or not final then changed(nil, save_err, final); return end
				-- The old snapshot can still match a substring after typing at either end.
				final.docs:read(path):next(function(note, read_err, ready)
					if not ready or not note then changed(nil, read_err, ready); return end
					if not active(ready) or note ~= live then
						archiving[state.root], state.busy = nil, nil
						M.set_text(state, note)
						show(ready)
						ready:toast("info", "The scratch pad changed. Try again.")
						return
					end
					ready.docs:edit(path, { find = live, replace = replacement }):next(changed)
				end)
			end)
		elseif append or live == "" then
			current.docs:append(path, replacement:sub(#live + 1)):next(changed)
		else
			current.docs:edit(path, { find = live, replace = replacement }):next(changed)
		end
	end
	-- Let Tern detect disk conflicts before copying checked lines or removing text.
	if docked and (archive or act == "scratch-clear" or act == "scratch-undo") then
		cx.docs:save(path):next(function(saved, err, current)
			if not current or not active(current) then state.busy = nil; return end
			if not saved then
				state.busy = nil
				current:toast("error", "Save Scratch before changing completed tasks", err)
				return
			end
			current.docs:read(path):next(apply)
		end)
	else
		cx.docs:read(path):next(apply)
	end
	return true
end

function M.append(cx: Cx, root: string, content: string, kind: string)
	local path = M.path(root)
	local function append(after: Cx)
		after.docs:read(path):next(function(live, err, ready)
			if not ready then return end
			if not live then ready:toast("error", "Could not read Scratch", err); return end
			local prefix = if live == "" or live:sub(-1) == "\n" then "" else "\n"
			ready.docs:append(path, prefix .. content .. "\n"):next(function(result, failure, updated)
				if not updated then return end
				if not result then updated:toast("error", "Could not add " .. kind, failure); return end
				updated.docs:save(path):next(function(saved, problem, final)
					if not final then return end
					if saved then final:toast("success", "Saved " .. kind .. " to Scratch", root)
					else final:toast("error", "Could not save Scratch", problem) end
				end)
			end)
		end)
	end
	if canonical and tern.fs.exists(path) then append(cx) else prepare_scratch(cx, root, append) end
end

function M.prompt_task(cx: Cx, root: string, value: string?)
	local folder = root:match("[^/]+$") or root
	cx:prompt({ placeholder = "Scratch task · " .. Sidebar.clip(folder, 60), value = value, icon = "plus", action = "add" }):next(function(text, _, current)
		local label = if text then text:gsub("%c", " "):match("^%s*(.-)%s*$") else nil
		if current and label and label ~= "" then M.append(current, root, "- [ ] " .. label, "task") end
	end)
end

local function send_task(cx: Cx, agent: AgentBlock, state: Scratch, version: number?, line: number?)
	local scan = state.scan
	if not scan or version ~= state.version then return end
	for _, task in scan.open do
		if task.line == line then
			if task.label:match("^%s*/") then
				cx:toast("error", "A task starting with / could run an OMP command.")
				return
			end
			Agents.paste_prompts(cx, agent, { task.label })
			return
		end
	end
end

-- Adds the pad's open tasks that OMP's todo list lacks, under a Scratch phase.

local function push_tasks(cx: Cx, agent: AgentBlock, state: Scratch, phases: { any }?)
	local scan, picks = state.scan, state.picks
	if not scan or (picks and not next(picks)) then return end
	local have = Todo.omp_tasks(phases)
	local expected: { [string]: boolean } = {}
	local commands = {}
	for _, task in scan.open do
		if picks and not picks[task.line] then continue end
		local key = Todo.task_key(task.label)
		if not have[key] then
			have[key] = true
			expected[key] = false
			table.insert(commands, "/todo append Scratch " .. Todo.quoted(task.label))
		end
	end
	if #commands == 0 then
		cx:toast("info", "Nothing to add", "These tasks are already in OMP.")
	elseif Agents.paste_prompts(cx, agent, commands) then
		state.picks = nil
		state.rendered = nil
		Todo.confirm_tasks(cx, agent, expected)
	end
end

-- Appends OMP's unfinished todos that the pad lacks as open tasks.

local function pull_tasks(cx: Cx, tab: number, agent: AgentBlock, state: Scratch)
	local scan = state.scan
	if not scan then return end
	local phases = Agents.omp_phases(cx, agent.pane)
	if not phases then cx:toast("info", "No visible OMP checklist", "Show the plan in OMP and try again."); return end
	local have: { [string]: boolean } = {}
	for _, task in scan.open do have[Todo.task_key(task.label)] = true end
	local lines = {}
	for _, phase in phases do
		for _, item in phase.items or {} do
			local text = if type(item.text) == "string" then item.text:gsub("%c", " ") else ""
			local key = Todo.task_key(text)
			if key ~= "" and item.status ~= "done" and item.status ~= "dropped" and not have[key] then
				have[key] = true
				table.insert(lines, "- [ ] " .. text)
			end
		end
	end
	if #lines == 0 then
		cx:toast("info", "Nothing to save", "OMP has no unfinished todos the pad lacks.")
	else
		M.edit(cx, tab, state, "scratch-pull", table.concat(lines, "\n"))
	end
end

function M.project_boards(cx: Cx, root: string)
	cx.board:boards():next(function(boards, err, current)
		if not current then return end
		if not boards then current:toast("error", "Could not list boards", err); return end
		local items: { PickItem } = {}
		local prefix = root .. "/"
		for _, board in boards do
			if board.path:sub(1, #prefix) == prefix then
				table.insert(items, { label = board.path:sub(#prefix + 1), path = board.path })
			end
		end
		if #items == 0 then
			current:toast("info", "No project boards found", "Tern looks for files such as TODO.md.")
			return
		end
		current:pick({ placeholder = "Open project board", items = items }):next(function(choice, _, latest)
			if latest and choice then latest.board:open(choice.path, { how = "tab" }) end
		end)
	end)
end

function M.show(cx: Cx, sidebar: number, tab: number, agent: AgentBlock?, target: number?, update: Sidebar.Update)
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
			if not canonical or not tern.fs.exists(M.path(root)) or not tern.fs.exists(M.path(root, true)) then
				M.by_tab[tab] = nil
				update(current, ui.text("Opening scratch pad…"))
				if not preparing[root] then prepare_scratch(current, root, Sidebar.refresh) end
				return
			end
			local fresh: Scratch = { root = root, sidebar = sidebar, tasks = Sidebar.listing[tab] == true, version = 0 }
			M.by_tab[tab] = fresh
			state = fresh
			update(current, ui.text("Opening scratch pad…"))
		end
		if state.tasks and agent and state.scan then
			local active = state
			Sidebar.project_root(current, agent.pane, function(latest, agent_root)
				if request ~= Sidebar.revision or M.by_tab[tab] ~= active or not active.tasks then return end
				M.mark_matches(active, if agent_root == root then Agents.omp_phases(latest, agent.pane) else nil)
				if active.rendered ~= Sidebar.revision then
					update(latest, M.view(active))
					active.rendered = Sidebar.revision
				end
			end)
		elseif state.tasks then
			M.mark_matches(state, nil)
		end
		if state.text and state.rendered ~= Sidebar.revision then
			update(current, M.view(state))
			state.rendered = Sidebar.revision
		end
		if not state.tasks and not state.busy then
			local pane = dock_scratch(current, sidebar, tab, root)
			local file = if pane then current.session:read(pane, { lines = 1 }) else nil
			if type(file) == "table" and file.kind == "file" and file.dirty then
				save_scratch(current, state, M.path(root))
			end
		end
		M.read(current, tab, state)
	end)
end

function M.action(cx: Cx, tab: number, event: CanvasAction): boolean
	local state = M.by_tab[tab]
	if not state or state.sidebar ~= event.pane then return false end
	local button, stamp = event.act:match("^(scratch%-%a+)%-(%d+)$")
	if stamp and tonumber(stamp) ~= state.version then
		cx:toast("info", "The scratch pad changed. Try again.")
		return true
	end
	local act = button or event.act
	local version, line = act:match("^scratch%-send%-(%d+)%-(%d+)$")
	if event.act == "scratch-show-archive" then
		cx.docs:open(M.path(state.root, true), { how = "tab" })
		return true
	elseif event.act == "scratch-boards" then
		M.project_boards(cx, state.root)
		return true
	elseif version or act == "scratch-next" or act == "scratch-selected"
		or act == "scratch-push" or act == "scratch-pull" then
		local picks, selection = state.picks, state.pick_revision
		if state.busy or (act == "scratch-selected" and not picks) then return true end
		local task_version = state.version
		local agent = Agents.source(cx, tab, nil)
		if not agent or Agents.preferred[tab] ~= agent.pane then cx:toast("error", "Choose an OMP session first."); return true end
		local request = Sidebar.revision
		local function active(current: Cx): boolean
			return Sidebar.revision == request and M.by_tab[tab] == state and Sidebar.selected[tab] == "scratch"
				and current.session:tab_of(state.sidebar) == tab and Agents.preferred[tab] == agent.pane
				and task_version == state.version and picks == state.picks and selection == state.pick_revision and not state.busy
		end
		local function run(current: Cx, confirmed: boolean)
			current.docs:read(M.path(state.root)):next(function(live, err, latest)
				if not latest or not active(latest) then return end
				if not live then latest:toast("error", "Could not read Scratch", err); return end
				if live ~= state.text then
					M.set_text(state, live)
					latest.canvas:set(state.sidebar, { view = Sidebar.view("scratch", M.view(state)) })
					latest:toast("info", "The scratch pad changed. Try again.")
					return
				end
				local target = Agents.source(latest, tab, nil)
				if not target or target.pane ~= agent.pane then return end
				if version then send_task(latest, target, state, tonumber(version), tonumber(line))
				elseif act == "scratch-next" then
					local first = state.scan and state.scan.open[1]
					if first then send_task(latest, target, state, task_version, first.line) end
				else
					local phases = Agents.omp_phases(latest, agent.pane)
					if phases or confirmed then push_tasks(latest, target, state, phases); return end
					latest:pick({ placeholder = "No visible checklist. Cannot check for duplicates.", items = {
						{ label = "Cancel" }, { label = "Send anyway", send = true },
					} }):next(function(choice, _, after)
						if after and choice and choice.send and active(after) then run(after, true) end
					end)
				end
			end)
		end
		Sidebar.project_root(cx, agent.pane, function(current, root, err)
			if not active(current) then return end
			if root ~= state.root then
				current:toast("error", "Scratch and OMP projects differ", err or "Choose an OMP session in " .. state.root)
				return
			end
			if act == "scratch-pull" then pull_tasks(current, tab, agent, state) else run(current, false) end
		end)
		return true
	elseif event.act == "scratch-add" then
		cx:prompt({ placeholder = "New task", icon = "plus", action = "add" }):next(function(text, _err, current)
			local task = if text then text:gsub("%c", " "):match("^%s*(.-)%s*$") else nil
			if not current or not task or task == "" or M.by_tab[tab] ~= state then return end
			M.edit(current, tab, state, "scratch-append", "- [ ] " .. task)
			-- In the pad the caret stays in the editor.
			if state.tasks then Sidebar.refocus(current, tab) end
		end)
		return true
	end
	return M.edit(cx, tab, state, act)
end

return M
