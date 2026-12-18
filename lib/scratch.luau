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

type Scratch = {
	root: string, sidebar: number, target: number, text: string?, rendered: number?, editor: number?,
	reading: boolean?, importing: boolean?, saving: boolean?, save_error: boolean?, read_error: boolean?,
	additions: number?, tasks: { [string]: number }?, toggling: boolean?,
	query: string?, reviewing: { task: string, pane: number, token: string, page: number }?,
}
M.by_tab = {} :: { [number]: Scratch }
local repaint: (Cx, Scratch) -> ()

-- Only manage the float we created, not a note the user opened or docked elsewhere.
function M.editor(cx: Cx, tab: number): number?
	local state = M.by_tab[tab]
	local id = state and state.editor
	if not state or not id then return nil end
	local info = cx.session:pane(id)
	if info and info.floating and info.path == M.path(state.root) and cx.session:tab_of(id) == tab then return id end
	state.editor = nil
	return nil
end

-- Saves first so the last keystrokes never wait on auto-save; a failed save keeps the editor open.
local closing_scratch: { [number]: { tab: number, path: string, saving: boolean } } = {}

function M.pane_closed(pane: number)
	closing_scratch[pane] = nil
end

function M.close(cx: Cx, pane: number)
	local info = cx.session:pane(pane)
	local path = if info then info.path else nil
	local tab = cx.session:tab_of(pane)
	local previous = closing_scratch[pane]
	if not path or not tab or (previous and previous.saving) then return end
	local request = { tab = tab, path = path, saving = true }
	closing_scratch[pane] = request
	cx.docs:save(path):next(function(saved, err, current)
		if closing_scratch[pane] ~= request then return end
		closing_scratch[pane] = nil
		if not current or current.session:tab_of(pane) ~= tab then return end
		local editor = current.session:pane(pane)
		local same = editor and editor.kind == "file" and editor.path == path and editor.floating
		local file = if saved and same then current.session:read(pane, { lines = 1 }) else nil
		local clean = type(file) == "table" and file.kind == "file" and not file.dirty
		local state = M.by_tab[tab]
		if state and state.editor == pane and same then state.save_error = not saved end
		if clean then
			current.layout:close(pane)
			return
		end
		-- Keep ownership until Edit reclaims this float or the pane closes.
		if same then
			request.saving = false
			closing_scratch[pane] = request
		end
		if state and state.editor == pane and same then repaint(current, state) end
		if not saved then
			current:toast("error", "Could not save the scratch pad", err)
		elseif same then
			current:toast("info", "Scratch changed while saving. The editor is still open.")
		end
	end)
end

function M.leave(cx: Cx, tab: number)
	local id = M.editor(cx, tab)
	if id then M.close(cx, id) end
	M.by_tab[tab] = nil
end

type FilesPin = { editor: number, root: string }
local pins: { [number]: FilesPin } = {}

local function files_status(cx: Cx, pane: number, done: (Cx, any) -> ())
	if not Sidebar.local_helper({ "/usr/bin/python3", "scratch_files.py", tostring(pane) }, "", done) then
		done(cx, nil)
	end
end

function M.restore_files(cx: Cx, tab: number)
	local pin = pins[tab]
	if not pin then return end
	local pane = cx.session:focused()
	if not pane or pane == pin.editor or cx.session:tab_of(pane) ~= tab or not Sidebar.is_local(cx, pane) then return end
	files_status(cx, pane, function(current, files)
		if pins[tab] ~= pin or current.session:focused() ~= pane or current.session:tab_of(pane) ~= tab then return end
		if not files or files.pane ~= pane then return end
		pins[tab] = nil
		-- A folder chosen manually during editing belongs to the user.
		if files.pinned and files.root == pin.root then
			current:action("files_pin")
			if not files.shown then current:action("files") end
		end
	end)
end

local function edit(cx: Cx, state: Scratch, tab: number, files: any)
	local path = M.path(state.root)
	local existing = file_pane(cx, path)
	local pin = files and files.shown and files.pinned == false and files.pane == state.target
		and files.root == Sidebar.local_cwd(cx, state.target)
		and (not existing or cx.session:tab_of(existing.pane) == tab)
	if pin then cx:action("files_pin") end
	if existing then
		local request = closing_scratch[existing.pane]
		if request and request.tab == tab and request.path == path and existing.floating
			and cx.session:tab_of(existing.pane) == tab then
			closing_scratch[existing.pane] = nil
			state.editor = existing.pane
		end
		if pin then pins[tab] = { editor = existing.pane, root = files.root } end
		cx.layout:focus(existing.pane)
		return
	end
	local id = cx.docs:open(path, { how = "beside" })
	if pin then pins[tab] = { editor = id, root = files.root } end
	local ok, err = cx.layout:float(id, state.target, "tr", { size = { 72, 24 } })
	if ok then
		state.editor = id
		-- A newly floated file can land in glance mode even with focus = true.
		cx.layout:focus(id)
	else
		cx:toast("error", "Scratch opened in a pane instead of a float", err)
	end
end

local function active(cx: Cx, tab: number, state: Scratch): boolean
	return M.by_tab[tab] == state and Sidebar.selected[tab] == "scratch" and cx.session:tab_of(state.sidebar) == tab
end

-- Share Markdown task recognition with Run next. Positions are bytes in the original note.
local function scan_tasks(text: string, visit: ((number, number, number, string) -> ())?): string?
	local fence, indent = "", 0
	for offset, raw in text:gmatch("()([^\n]+)") do
		local line = raw :: string
		local candidate = line
		if fence ~= "" and indent > 0 then
			local first = line:find("%S")
			if not first then continue end
			if first <= indent then fence = "" else candidate = line:sub(indent + 1) end
		end
		if fence == "" then
			local prefix = line:match("^ ? ? ?[-+*][ \t]+") or line:match("^ ? ? ?%d+[.)][ \t]+")
			indent = if prefix then #prefix else 0
			if prefix then candidate = line:sub(indent + 1) end
		end
		local ticks, rest = candidate:match("^ ? ? ?(```+)(.*)$")
		if not ticks then ticks, rest = candidate:match("^ ? ? ?(~~~+)(.*)$") end
		if fence ~= "" then
			if ticks and rest and #ticks >= #fence and ticks:sub(1, 1) == fence:sub(1, 1) and rest:match("^%s*$") then
				fence = ""
			end
		elseif ticks and rest and (ticks:sub(1, 1) == "~" or not rest:find("`", 1, true)) then
			fence = ticks
		else
			local pos, mark, label = line:match("^ ? ? ?[-+*][ \t]+%[()([ xX])%][ \t]+(.-)\r?$")
			if pos and label and label:find("%S") then
				if visit then
					local start = tonumber(offset) :: number
					visit(start, start + #line, start + (tonumber(pos) :: number) - 1, label)
				elseif mark == " " then return label end
			end
		end
	end
	return nil
end

local function preview_nodes(state: Scratch, text: string, rows: { Node }): { Node }
	local nodes: { Node } = {}
	local opts = { cwd = state.root, run = false }
	local cursor = if #text > 24000 then utf8.offset(text, 0, #text - 23999) or 1 else 1
	local function markdown(last: number)
		if cursor > last then return end
		local part = text:sub(cursor, last)
		if part:find("%S") then table.insert(nodes, ui.md(part, opts)) end
	end
	local tasks: { [string]: number } = {}
	state.tasks = tasks
	local version: string? = nil
	local count, total, complete = 0, 0, 0
	scan_tasks(text, function(start, last, pos, label)
		total += 1
		local checked = text:sub(pos, pos) ~= " "
		if checked then complete += 1 end
		if start < cursor then return end
		count += 1
		if count > 160 then return end
		version = version or tern.sha256(state.root .. "\0" .. tern.sha256(text))
		markdown(start - 1)
		local action = `scratch-check-{version}-{pos}`
		tasks[action] = pos
		table.insert(nodes, ui.node("row", { align = "start", gap = "xs" }, {
			Sidebar.button("", action, {
				icon = if checked then "check" else "square", on = checked,
				aria = (if checked then "Uncheck" else "Check") .. ` task {count}: ` .. Sidebar.clip(label, 64),
			}),
			ui.node("col", { grow = 1, basis = 0, role = if checked then "omp-task-done" else nil }, { ui.md(label, opts) }),
		}))
		cursor = last + 1
	end)
	if total > 0 then
		table.insert(rows, ui.progress(complete / total, `{complete} of {total} complete`))
		if complete < total then
			table.insert(rows, Sidebar.button("Run next task with OMP…", "scratch-run", { icon = "play", title = "Review the first unchecked task before sending" }))
		end
	end
	if count > 160 then table.insert(nodes, ui.text("Open Edit to change the remaining tasks.")) end
	markdown(#text)
	return nodes
end

local function search_rows(text: string, query: string, rows: { Node })
	local results: { Node } = {}
	local count, line, needle = 0, 0, query:lower()
	for raw in text:gmatch("([^\n]*)\n?") do
		line += 1
		local pos = raw:lower():find(needle, 1, true)
		if not pos then continue end
		count += 1
		if count <= Sidebar.offset or count > Sidebar.offset + Sidebar.PAGE then continue end
		local start = utf8.offset(raw, 0, math.max(1, pos - 80)) or 1
		local snippet = Sidebar.clip(raw:sub(start, start + 364), 360)
		table.insert(results, ui.text(`{line} · {if start > 1 then "…" else ""}{snippet}`))
	end
	table.insert(rows, ui.text(`{count} matching lines · {Sidebar.clip(query, 64)}`))
	Sidebar.pagination(rows, count)
	table.insert(rows, ui.node("scroll", { key = `matches-{Sidebar.offset}`, grow = 1, basis = 0 }, results))
end

local function view(state: Scratch): Node
	local text, review = state.text, state.reviewing
	state.tasks = nil
	if review then
		local first = utf8.offset(review.task, 0, review.page * 24000 + 1) or 1
		local last = utf8.offset(review.task, 0, math.min(#review.task, (review.page + 1) * 24000) + 1) or #review.task + 1
		local actions = { Sidebar.button("Cancel", "scratch-cancel") }
		if review.page > 0 then table.insert(actions, Sidebar.button("Previous", "scratch-prev")) end
		if last <= #review.task then table.insert(actions, Sidebar.button("Next", "scratch-next"))
		else table.insert(actions, Sidebar.button("Send to OMP", "scratch-send=" .. review.token, { variant = "primary" })) end
		return ui.node("col", { grow = 1, basis = 0, gap = "sm" }, {
			ui.text(`Next task · OMP pane {review.pane}`),
			ui.node("scroll", { grow = 1, basis = 0, key = `task-{review.page}` }, { ui.text(review.task:sub(first, last - 1)) }),
			ui.node("row", { wrap = true, gap = "xs" }, actions),
		})
	end
	local status = if state.read_error then "Read failed" elseif not text then "Reading…"
		elseif state.saving or state.toggling or state.importing or (state.editor and closing_scratch[state.editor] and closing_scratch[state.editor].saving) then "Saving…"
		elseif state.save_error then "Save failed" else "Saved"
	local controls = {
		if state.editor then Sidebar.button("Done", `scratch-done={state.editor}`, { title = "Save and close the Scratch editor" })
			else Sidebar.button("Edit", "scratch-edit", { title = "Edit the full note in a floating window" }),
		Sidebar.button("Search", "scratch-search", { icon = "search", title = "Search the full note" }),
		Sidebar.button("Boards", "scratch-boards", { title = "Open a project board" }),
	}
	if state.query then table.insert(controls, Sidebar.button("Clear", "scratch-clear")) end
	if tern.fs.exists(M.path(state.root, true)) or (text == "" and tern.fs.exists(state.root .. "/scratch.md")) then
		table.insert(controls, Sidebar.button("More", "scratch-more", { title = "Archive and import options" }))
	end
	local rows = {
		ui.node("row", { wrap = true, justify = "between" }, { ui.text("Scratch"), ui.text("Private · " .. status) }),
		ui.node("row", { wrap = true, gap = "xs" }, {
			Sidebar.button("Add note", "scratch-add", { icon = "plus", variant = "primary", title = "Add a note (⌃⌘A)" }),
			Sidebar.button("Add task", "scratch-task", { icon = "square" }),
		}),
		ui.node("row", { wrap = true, gap = "xs" }, controls),
	}
	if not text then
		table.insert(rows, ui.text(if state.read_error then "Could not read Scratch." else "Reading Scratch…"))
	elseif state.query then
		search_rows(text, state.query, rows)
	elseif text == "" then
		table.insert(rows, ui.text("Add a note or task, or open Edit to write Markdown."))
	else
		if #text > 24000 then
			table.insert(rows, ui.text("Showing the end of Scratch. Edit opens the full note."))
		end
		table.insert(rows, ui.node("scroll", {
			key = `notes-{state.additions or 0}`, stick = "end", grow = 1, basis = 0,
		}, preview_nodes(state, text, rows)))
	end
	return ui.node("col", { grow = 1, basis = 0, gap = "sm" }, rows)
end

repaint = function(cx: Cx, state: Scratch)
	local tab = cx.session:tab_of(state.sidebar)
	if tab and active(cx, tab, state) then Sidebar.paint(cx, state.sidebar, "scratch", view(state)) end
end

local function save_scratch(cx: Cx, state: Scratch)
	if state.saving then return end
	state.saving = true
	repaint(cx, state)
	cx.docs:save(M.path(state.root)):next(function(saved, err, current)
		state.saving = nil
		if not saved and not state.save_error and current then
			current:toast("error", "Could not save the scratch pad", err)
		end
		state.save_error = not saved
		if current then repaint(current, state) end
	end)
end

local function read(cx: Cx, tab: number, state: Scratch)
	if state.reading or state.importing then return end
	state.reading = true
	local revision, additions = Sidebar.revision, state.additions
	cx.docs:read(M.path(state.root)):next(function(text, _, current)
		if additions ~= state.additions then return end
		state.reading = nil
		if not current or revision ~= Sidebar.revision or not active(current, tab, state) or state.importing then return end
		if text == state.text and state.read_error == (text == nil) then return end
		state.reviewing = nil
		if state.query then Sidebar.offset = 0 end
		state.text, state.read_error = text, text == nil
		Sidebar.paint(current, state.sidebar, "scratch", view(state))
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
			-- A single newline continues the previous Markdown paragraph or list item.
			local prefix = if live == "" or live:sub(-2) == "\n\n" then "" elseif live:sub(-1) == "\n" then "\n" else "\n\n"
			ready.docs:append(path, prefix .. content .. "\n"):next(function(result, failure, updated)
				if not updated then return end
				if not result then updated:toast("error", "Could not add note", failure); return end
				updated.docs:save(path):next(function(saved, problem, final)
					if not final then return end
					if not saved then
						for tab, state in M.by_tab do
							if state.root == root and active(final, tab, state) then
								state.save_error = true
								repaint(final, state)
							end
						end
						final:toast("error", "Could not save Scratch", problem)
						return
					end
					for tab, state in M.by_tab do
						if state.root == root and active(final, tab, state) then
							state.additions = (state.additions or 0) + 1
							state.query, state.reviewing, state.save_error = nil, nil, nil
							state.reading = nil
							read(final, tab, state)
						end
					end
					final:toast("success", "Saved note to Scratch", root)
				end)
			end)
		end)
	end
	if canonical and tern.fs.exists(path) then append(cx) else prepare_scratch(cx, root, append) end
end

function M.prompt_note(cx: Cx, root: string, task: boolean?)
	local folder = root:match("[^/]+$") or root
	local title = if task then "Scratch task · " else "Scratch note · "
	cx:prompt({ placeholder = title .. Sidebar.clip(folder, 60), icon = "plus", action = "add" }):next(function(text, _, current)
		local note = if text then text:match("^%s*(.-)%s*$") else nil
		if current and note and note ~= "" then
			M.append(current, root, if task then "- [ ] " .. note:gsub("[\r\n]+", " ") else note)
		end
	end)
end

function M.run_next(cx: Cx, tab: number, state: Scratch)
	local snapshot = state.text
	local task = if snapshot then scan_tasks(snapshot, nil) else nil
	if not task then cx:toast("info", "No open checkbox in this private note."); return end
	if task:match("^%s*/") then cx:toast("error", "A task starting with / could run an OMP command."); return end
	local agent = Agents.source(cx, tab, nil)
	if not agent or Agents.preferred[tab] ~= agent.pane then cx:toast("error", "Choose an OMP session first."); return end
	state.reviewing = { task = task:gsub("%c", " "), pane = agent.pane, page = 0,
		token = tern.sha256(`{state.root}\0{agent.pane}\0{snapshot}`) }
	repaint(cx, state)
end

local function send_task(cx: Cx, tab: number, state: Scratch, token: string?)
	local review, snapshot = state.reviewing, state.text
	if not review or review.token ~= token or (review.page + 1) * 24000 < #review.task then return end
	local agent = Agents.source(cx, tab, nil)
	if not agent or agent.pane ~= review.pane or Agents.preferred[tab] ~= review.pane then
		cx:toast("error", "OMP session changed. Review the task again.")
		return
	end
	local revision = Sidebar.revision
	local function unchanged(current: Cx): boolean
		return active(current, tab, state) and Sidebar.revision == revision and state.text == snapshot
			and state.reviewing == review and Agents.preferred[tab] == agent.pane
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
			if target and target.pane == agent.pane and Agents.paste_prompts(latest, target, { review.task }) then
				state.reviewing = nil
				repaint(latest, state)
			end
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
		M.leave(cx, tab)
		update(cx, ui.text("Focus a local terminal in a project."))
		return
	end
	Sidebar.project_root(cx, target, function(current, root, err)
		if request ~= Sidebar.revision or Sidebar.selected[tab] ~= "scratch" or current.session:tab_of(sidebar) ~= tab then return end
		if not root then
			M.leave(current, tab)
			update(current, ui.text(err or "Could not resolve project."))
			return
		end
		local state = M.by_tab[tab]
		if not state or state.root ~= root or state.sidebar ~= sidebar then
			M.leave(current, tab)
			if not canonical or not tern.fs.exists(M.path(root)) then
				update(current, ui.text("Opening scratch pad…"))
				if not preparing[root] then prepare_scratch(current, root, Sidebar.refresh) end
				return
			end
			local fresh: Scratch = { root = root, sidebar = sidebar, target = target }
			M.by_tab[tab] = fresh
			state = fresh
		end
		state.target = target
		local previous = state.editor
		local pane = M.editor(current, tab)
		if previous ~= pane then state.rendered = nil end
		if state.rendered ~= Sidebar.revision then
			update(current, view(state))
			state.rendered = Sidebar.revision
		end
		local file = if pane then current.session:read(pane, { lines = 1 }) else nil
		if type(file) == "table" and file.kind == "file" and file.dirty then save_scratch(current, state) end
		read(current, tab, state)
	end)
end

local function toggle_task(cx: Cx, tab: number, state: Scratch, action: string)
	local pos = state.tasks and state.tasks[action]
	local text = state.text
	if not pos or not text or state.toggling then return end
	local mark = if text:sub(pos, pos) == " " then "x" else " "
	-- Match the displayed snapshot, not the first occurrence of a possibly repeated label.
	state.toggling = true
	cx.docs:edit(M.path(state.root), {
		find = text, replace = text:sub(1, pos - 1) .. mark .. text:sub(pos + 1),
	}):next(function(result, err, current)
		state.toggling = nil
		if not current then return end
		if result then save_scratch(current, state)
		else current:toast("error", "Could not update Scratch. Refresh and try again.", err) end
		if active(current, tab, state) then read(current, tab, state) end
	end)
end

function M.action(cx: Cx, tab: number, event: CanvasAction): boolean
	local state = M.by_tab[tab]
	if not state or state.sidebar ~= event.pane then return false end
	if event.act == "page-prev" or event.act == "page-next" then
		if state.query then repaint(cx, state) end
	elseif event.act == "scratch-done" then
		local pane = M.editor(cx, tab)
		if pane and tostring(pane) == event.value then
			M.close(cx, pane)
			repaint(cx, state)
		end
	elseif event.act == "scratch-cancel" then
		state.reviewing = nil
		repaint(cx, state)
	elseif event.act == "scratch-prev" or event.act == "scratch-next" then
		local review = state.reviewing
		if review then
			review.page = math.clamp(review.page + (if event.act == "scratch-next" then 1 else -1), 0, math.ceil(#review.task / 24000) - 1)
			repaint(cx, state)
		end
	elseif event.act == "scratch-search" then
		local revision = Sidebar.revision
		cx:prompt({ placeholder = "Search the full Scratch note", value = state.query, icon = "search", action = "search" }):next(function(input, _, current)
			if not current or not input or revision ~= Sidebar.revision or not active(current, tab, state) then return end
			state.query, Sidebar.offset = input:match("^%s*(.-%S)%s*$"), 0
			repaint(current, state)
		end)
	elseif event.act == "scratch-clear" then
		state.query, Sidebar.offset = nil, 0
		repaint(cx, state)
	elseif event.act == "scratch-more" then
		local items: { PickItem } = {}
		if tern.fs.exists(M.path(state.root, true)) then table.insert(items, { label = "Archived", archive = true }) end
		if state.text == "" and tern.fs.exists(state.root .. "/scratch.md") then table.insert(items, { label = "Import scratch.md", import = true }) end
		if #items == 0 then return true end
		local revision = Sidebar.revision
		cx:pick({ placeholder = "Scratch actions", items = items }):next(function(choice, _, current)
			if not choice or not current or revision ~= Sidebar.revision or not active(current, tab, state) then return end
			if choice.archive then current.docs:open(M.path(state.root, true), { how = "tab" })
			elseif choice.import then import_note(current, tab, state) end
		end)
	elseif event.act == "scratch-edit" or event.act == "scratch-add" or event.act == "scratch-task"
		or event.act == "scratch-run" or event.act == "scratch-send" or (state.tasks and state.tasks[event.act]) then
		local revision, target = Sidebar.revision, state.target
		local editing = event.act == "scratch-edit"
		if editing and cx.session:focused() == event.pane then
			if cx.session:tab_of(target) ~= tab or not Sidebar.local_cwd(cx, target) then return true end
			cx.layout:focus(target)
		end
		local function selected(current: Cx): boolean
			local focused = current.session:focused()
			return focused ~= nil and current.session:tab_of(focused) == tab and revision == Sidebar.revision
				and active(current, tab, state) and current.session:tab_of(target) == tab
				and (not editing or focused == target) and Sidebar.workspace_pane(current, tab, focused, nil) == target
		end
		Sidebar.project_root(cx, target, function(current, root)
			if root ~= state.root or not selected(current) then return end
			if editing then
				local cwd = Sidebar.local_cwd(current, target)
				if not cwd then return end
				files_status(current, target, function(latest, files)
					if selected(latest) and Sidebar.local_cwd(latest, target) == cwd then
						edit(latest, state, tab, files)
						repaint(latest, state)
					end
				end)
			elseif event.act == "scratch-run" then M.run_next(current, tab, state)
			elseif event.act == "scratch-send" then send_task(current, tab, state, event.value)
			elseif event.act == "scratch-add" or event.act == "scratch-task" then M.prompt_note(current, state.root, event.act == "scratch-task")
			else toggle_task(current, tab, state, event.act) end
		end)
	elseif event.act == "scratch-boards" then
		project_boards(cx, tab, state)
	else
		return false
	end
	return true
end

return M
