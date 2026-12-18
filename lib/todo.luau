--!strict
local Sidebar = require("./sidebar")
local Agents = require("./agents")

type Cx = WindowCx
local ui = tern.ui
local M = {}

-- One argument of an omp slash command, which reads `\` and `"` as escapes.

function M.quoted(text: string): string
	return '"' .. text:gsub('[\\"]', "\\%0") .. '"'
end

-- OMP trims ECMAScript whitespace. A bare /todo done completes the entire list.
local function whitespace(c: number): boolean
	return c <= 0x20 or c == 0xA0 or c == 0x1680 or (c >= 0x2000 and c <= 0x200A)
		or c == 0x2028 or c == 0x2029 or c == 0x202F or c == 0x205F or c == 0x3000 or c == 0xFEFF
end

local function safe_label(text: string): boolean
	if text == "" or text:find("%c") then return false end
	local last = utf8.offset(text, -1) :: number
	return not whitespace(utf8.codepoint(text)) and not whitespace(utf8.codepoint(text, last))
end

type Phases = { any }
local pending: { [number]: boolean } = {}
local notice: { [number]: { message: string, untilTime: number } } = {}
local revision, selected, rendered = -1, -1, ""
local filter, query, expanded, page = "all", "", "", 1
local folded: { [string]: boolean } = {}
local states = { working = "Working", waiting_input = "Needs input", idle = "Idle" }
local markers = { done = "x", active = "/", dropped = "-" }
local PAGE_BYTES = 12000

local function task_key(text: string): string
	return (text:gsub("%c", " "):match("^%s*(.-)%s*$") or ""):lower()
end

local function count_matches(phases: Phases, text: string): number
	local count, key = 0, task_key(text)
	for _, phase in phases do
		for _, item in phase.items or {} do
			if type(item.text) == "string" and task_key(item.text) == key then count += 1 end
		end
	end
	return count
end

local function markdown(phases: Phases): string
	local lines = {}
	for _, phase in phases do
		if #lines > 0 then table.insert(lines, "") end
		table.insert(lines, "# " .. (if type(phase.title) == "string" and phase.title ~= "" then phase.title else "Todos"))
		for _, item in phase.items or {} do
			local text = if type(item.text) == "string" then item.text else ""
			table.insert(lines, `- [{markers[item.status] or " "}] ` .. text:gsub("\n", "\n  "))
		end
	end
	return table.concat(lines, "\n") .. "\n"
end

local function closed(item: any): boolean
	return item.status == "done" or item.status == "dropped"
end

local function phase_id(phase: any, index: number): string
	return `{index}:{tern.sha256(if type(phase.title) == "string" then phase.title else "")}`
end

local function task_id(i: number, j: number, item: any): string
	return `{i}:{j}:{tern.sha256((item.status or "") .. "\0" .. item.text)}`
end

local function task_at(phases: Phases, value: string): any
	local i, j = value:match("^(%d+):(%d+):")
	if not i or not j then return nil end
	local phase = phases[tonumber(i) :: number]
	local item = phase and phase.items and phase.items[tonumber(j) :: number]
	if item and type(item.text) == "string" and task_id(tonumber(i) :: number, tonumber(j) :: number, item) == value then return item end
	return nil
end

local function row(items: { Node }): Node
	return ui.node("row", { wrap = true, gap = "xs", align = "center" }, items)
end

local function show_task(children: { Node }, pane: number, item: any, id: string)
	local text = item.text
	local label = Sidebar.clip(text, 160)
	local settled = closed(item)
	local disabled = pending[pane] ~= nil or not safe_label(text)
	local icon = if item.status == "done" then "check" elseif item.status == "dropped" then "minus" else "square"
	local action = `todo-done-{pane}={id}`
	local description = if item.status == "done" then "Done" elseif settled then "Dropped" else "Mark done"
	local details = if expanded == id then "Hide task" else "Show task"
	table.insert(children, ui.node("row", { gap = "xs", align = "start" }, {
		Sidebar.button("", action, { icon = icon, disabled = settled or disabled, aria = description .. ": " .. label,
			title = description .. ": " .. label }),
		ui.node("text", { text = label, grow = 1, basis = 0, tone = if settled then "muted" elseif item.status == "active" then "accent" else nil }),
		Sidebar.button("…", `todo-detail-{pane}={id}`, { variant = "quiet", on = expanded == id,
			title = details .. " and actions", aria = details .. ": " .. label }),
	}))
	if expanded ~= id then return end
	local actions = { Sidebar.button("Copy task", `todo-copy-{pane}={id}`, { aria = "Copy task: " .. label }) }
	if not settled then
		if item.status ~= "active" then
			table.insert(actions, Sidebar.button("Start", `todo-start-{pane}={id}`, { disabled = disabled, aria = "Start: " .. label }))
		end
		table.insert(actions, Sidebar.button("Drop…", `todo-drop-{pane}={id}`, { disabled = disabled, variant = "danger", aria = "Drop: " .. label }))
	end
	table.insert(children, row(actions))
	if #text > 160 then
		local first = utf8.offset(text, 0, (page - 1) * PAGE_BYTES + 1) or 1
		local last = utf8.offset(text, 0, math.min(#text, page * PAGE_BYTES) + 1) or #text + 1
		if #text > PAGE_BYTES then
			table.insert(children, row({
				Sidebar.button("Previous", `todo-prev-{pane}={id}`, { disabled = page == 1 }),
				ui.text(`{page}/{math.ceil(#text / PAGE_BYTES)}`),
				Sidebar.button("Next", `todo-next-{pane}={id}`, { disabled = last > #text }),
			}))
		end
		table.insert(children, ui.text(text:sub(first, last - 1)))
	end
end

local function reset()
	filter, query, expanded, page = "all", "", "", 1
	table.clear(folded)
end

function M.view(agent: AgentBlock?, phases: Phases?, name: string?): Node
	if not agent then return Sidebar.no_session() end
	local pane = agent.pane
	if revision ~= Sidebar.revision or selected ~= pane then
		revision, selected = Sidebar.revision, pane
		reset()
	end
	local add = Sidebar.button("Add task", `todo-add-{pane}`, { icon = "plus", variant = "primary", disabled = pending[pane] ~= nil })
	local children = {
		ui.node("row", { justify = "between", align = "center", wrap = true }, { ui.text("Todo"), add }),
		row({ Sidebar.button(`{name or "OMP"} · #{pane}`, "choose-omp", { variant = "quiet", title = "Choose OMP session" }),
			ui.badge(states[agent.state] or "OMP", if agent.state == "working" then "pending" else "muted") }),
	}
	local message = notice[pane]
	if pending[pane] then table.insert(children, ui.text("Updating OMP…"))
	elseif message and message.untilTime > tern.now() then table.insert(children, ui.text(message.message)) end
	if not phases or #phases == 0 then
		if not phases then
			table.insert(children, Sidebar.button("Show plan", `todo-show-{pane}`, { title = "Expand the checklist in OMP" }))
		end
		table.insert(children, ui.node("empty", { icon = "list-checks", title = if phases then "No OMP todos yet" else "No visible OMP checklist",
			text = if phases then "Add a task to get started." else "Show the plan if it’s hidden, or add a task." }))
		return ui.col(children)
	end
	local done, dropped, open, visible = 0, 0, 0, 0
	local active: any = nil
	local groups = {}
	local needle = query:lower()
	local all_folded = true
	for i, phase in phases do
		local title = if type(phase.title) == "string" and phase.title ~= "" then phase.title else `Phase {i}`
		local match = needle == "" or title:lower():find(needle, 1, true) ~= nil
		local complete, skipped, count, matches = 0, 0, 0, 0
		local items = phase.items or {}
		local function included(item: any): boolean
			return type(item.text) == "string" and (filter == "all" or (filter == "open" and not closed(item)) or (filter == "done" and item.status == "done"))
				and (match or item.text:lower():find(needle, 1, true) ~= nil)
		end
		for j, item in items do
			count += 1
			if item.status == "done" then complete += 1
			elseif item.status == "dropped" then skipped += 1
			elseif item.status == "active" and type(item.text) == "string" then active = { id = task_id(i, j, item), text = item.text } end
			if included(item) then matches += 1 end
		end
		done += complete
		dropped += skipped
		open += count - complete - skipped
		if matches == 0 then continue end
		local id = phase_id(phase, i)
		local collapse = folded[id]
		if collapse == nil then collapse = filter == "all" and query == "" and complete + skipped == count end
		if not collapse then all_folded = false end
		local summary = if count == skipped then `{skipped} dropped` else `{complete}/{count - skipped}`
		table.insert(groups, { id = id, title = title, summary = summary, index = i, items = items, included = included,
			folded = collapse, start = visible, size = if collapse then 1 else matches })
		visible += if collapse then 1 else matches
	end
	-- Jump may start a page at the active task rather than a multiple of PAGE.
	if Sidebar.offset >= visible then Sidebar.clamp_page(visible) end
	local ratio = if done + open > 0 then done / (done + open) else 0
	table.insert(children, ui.progress(ratio, `{math.floor(ratio * 100 + 0.5)}%`))
	table.insert(children, ui.text(`{done} done · {open} open` .. (if dropped > 0 then ` · {dropped} dropped` else "")))
	if active then
		table.insert(children, ui.card("Current task", {
			ui.text(Sidebar.clip(active.text, 160)),
			Sidebar.button("Jump to task", `todo-jump-{pane}={active.id}`, { variant = "quiet" }),
		}, { tone = "accent" }))
	end
	table.insert(children, row({
		Sidebar.button("All", `todo-all-{pane}`, { on = filter == "all" }),
		Sidebar.button("Open", `todo-open-{pane}`, { on = filter == "open" }),
		Sidebar.button("Done", `todo-finished-{pane}`, { on = filter == "done" }),
		Sidebar.button("Search", `todo-search-{pane}`, { icon = "search" }),
	}))
	if query ~= "" then table.insert(children, row({ ui.text(Sidebar.clip(query, 60)), Sidebar.button("Clear", `todo-clear-{pane}`) })) end
	table.insert(children, row({
		Sidebar.button(if all_folded then "Expand all" else "Collapse all", `todo-{if all_folded then "expand" else "collapse"}-{pane}`,
			{ variant = "quiet", disabled = visible == 0 }),
		Sidebar.button("Copy plan", `todo-plan-{pane}`, { variant = "quiet" }),
	}))
	if visible == 0 then table.insert(children, ui.text("No matching tasks.")) end
	for _, group in groups do
		if group.start + group.size <= Sidebar.offset or group.start >= Sidebar.offset + Sidebar.PAGE then continue end
		local label = Sidebar.clip(group.title, 100)
		table.insert(children, row({
			Sidebar.button(if group.folded then "▸" else "▾", `todo-phase-{pane}={group.id}:{if group.folded then "open" else "close"}`, { variant = "quiet",
				aria = (if group.folded then "Expand " else "Collapse ") .. label, title = label }),
			ui.node("text", { text = label, grow = 1, basis = 0, truncate = "middle", title = label }),
			ui.text(group.summary),
		}))
		if group.folded then continue end
		local index = group.start
		for j, item in group.items do
			if not group.included(item) then continue end
			index += 1
			if index > Sidebar.offset + Sidebar.PAGE then break end
			if index > Sidebar.offset then show_task(children, pane, item, task_id(group.index, j, item)) end
		end
	end
	Sidebar.pagination(children, visible)
	return ui.col(children)
end

function M.update(cx: Cx, agent: AgentBlock?, update: Sidebar.Update)
	local phases = if agent then Agents.omp_phases(cx, agent.pane) else nil
	local name = if agent then Agents.selected_name(cx, agent) else ""
	local message = agent and notice[agent.pane]
	if agent and message and message.untilTime <= tern.now() then notice[agent.pane], message = nil, nil end
	local key = `{Sidebar.revision}:{Sidebar.offset}:{name}:{if agent then agent.state else ""}:{if message then message.message else ""}:`
		.. (if phases then tern.json.encode(phases) else "missing")
	if rendered == key then return end
	rendered = key
	update(cx, M.view(agent, phases, name))
end

local function refresh()
	rendered = ""
	Sidebar.schedule()
end

local function confirm(agent: AgentBlock, text: string, status: string, before: number?)
	local pane = agent.pane
	local deadline = tern.now() + 4000
	pending[pane], notice[pane] = true, nil
	refresh()
	local function check(current: Cx?)
		if not current or not current.session:pane(pane) then pending[pane] = nil; return end
		local phases = Agents.omp_phases(current, pane)
		local confirmed = false
		if phases and before ~= nil then
			confirmed = count_matches(phases, text) > before
		elseif phases then
			for _, phase in phases do
				for _, item in phase.items or {} do
					if item.text == text and item.status == status then confirmed = true end
				end
			end
		end
		if not confirmed and tern.now() < deadline then tern.timer(400, check); return end
		pending[pane] = nil
		local message = if confirmed then "OMP task update confirmed" else "Not confirmed. Check OMP before retrying."
		notice[pane] = { message = message, untilTime = tern.now() + 4000 }
		current:toast(if confirmed then "success" else "info", message)
		refresh()
	end
	tern.timer(250, check)
end

function M.action(cx: Cx, tab: number, event: CanvasAction): boolean
	local action, id = event.act:match("^todo%-(%a+)%-(%d+)$")
	local agent = Agents.source(cx, tab, nil)
	if not agent or agent.pane ~= tonumber(id) or Agents.preferred[tab] ~= agent.pane then return true end
	local pane, scope = agent.pane, Sidebar.revision
	local function live(current: Cx): AgentBlock?
		if scope ~= Sidebar.revision or Sidebar.selected[tab] ~= "todo" or current.session:tab_of(event.pane) ~= tab
			or not Sidebar.owns_canvas(current, event.pane) or Agents.preferred[tab] ~= pane then return nil end
		local focused = current.session:focused()
		if not focused or current.session:tab_of(focused) ~= tab then return nil end
		local target = Agents.source(current, tab, nil)
		return if target and target.pane == pane then target else nil
	end
	local function repaint(current: Cx, target: AgentBlock)
		rendered = ""
		M.update(current, target, function(after, body) Sidebar.paint(after, event.pane, "todo", body) end)
	end
	if action == "show" then
		if not pending[pane] and Agents.paste_prompts(cx, agent, { "/todo expand" }) then
			Sidebar.refocus(cx, tab)
			refresh()
		end
		return true
	elseif action == "add" then
		if pending[pane] then return true end
		cx:prompt({ placeholder = "New OMP task", icon = "plus", action = "add" }):next(function(text, _, current)
			local task = if text then text:match("^%s*(.-)%s*$") else nil
			if not current or not task or task == "" or pending[pane] then return end
			local target = live(current)
			if not target then return end
			if not safe_label(task) then current:toast("info", "Enter a single task without surrounding whitespace."); return end
			local phases = Agents.omp_phases(current, pane)
			local before = if phases then count_matches(phases, task) else nil
			if Agents.paste_prompts(current, target, { "/todo append " .. M.quoted(task) }) then
				if before then
					confirm(target, task, "append", before)
				else
					-- A hidden plan may already contain this task.
					local message = "Task sent to OMP. Check the plan before adding it again."
					notice[pane] = { message = message, untilTime = tern.now() + 4000 }
					current:toast("info", message)
					refresh()
				end
			end
			Sidebar.refocus(current, tab)
		end)
		return true
	end
	local phases = Agents.omp_phases(cx, pane)
	if not phases then cx:toast("info", "No visible OMP checklist"); return true end
	local value = event.value or ""
	if action == "plan" then
		cx:copy(markdown(phases))
		cx:toast("success", "Plan copied as Markdown")
		return true
	elseif action == "search" then
		cx:prompt({ placeholder = "Search phases and tasks", value = query, icon = "search", action = "search" }):next(function(input, _, current)
			if not current or not input then return end
			local target = live(current)
			if not target then return end
			query, Sidebar.offset = input:match("^%s*(.-)%s*$") or "", 0
			table.clear(folded)
			repaint(current, target)
		end)
		return true
	elseif action == "all" or action == "open" or action == "finished" or action == "clear" then
		if action == "clear" then query = "" else filter = if action == "finished" then "done" else action end
		Sidebar.offset = 0
		table.clear(folded)
	elseif action == "collapse" or action == "expand" then
		for i, phase in phases do folded[phase_id(phase, i)] = action == "collapse" end
		Sidebar.offset = 0
	elseif action == "phase" then
		local key, intent = value:match("^(%d+:%x+):(%a+)$")
		if not key then return true end
		local index = tonumber(key:match("^%d+"))
		local phase = index and phases[index]
		if not index or not phase or phase_id(phase, index) ~= key then return true end
		folded[key] = intent == "close"
	else
		local item = task_at(phases, value)
		if not item then cx:toast("info", "Task changed or unavailable. Check OMP."); return true end
		local text = item.text :: string
		if action == "copy" then
			cx:copy(text)
			cx:toast("success", "Task copied")
			return true
		elseif action == "jump" and item.status == "active" then
			reset()
			local index = 0
			for i, phase in phases do
				folded[phase_id(phase, i)] = false
				for _, task in phase.items or {} do
					if task == item then Sidebar.offset = index; break end
					index += 1
				end
			end
			expanded = value
		elseif action == "detail" then
			expanded, page = if expanded == value then "" else value, 1
		elseif (action == "prev" or action == "next") and expanded == value then
			page = math.clamp(page + (if action == "next" then 1 else -1), 1, math.max(1, math.ceil(#text / PAGE_BYTES)))
		elseif action == "start" or action == "drop" or action == "done" then
			if closed(item) or pending[pane] or not safe_label(text) or (action == "start" and item.status == "active") then return true end
			local function send(current: Cx, target: AgentBlock, plan: Phases)
				if pending[pane] or not task_at(plan, value) then return end
				if count_matches(plan, text) ~= 1 then
					current:toast("info", "Multiple tasks match. Update this task in OMP.")
					return
				end
				if Agents.paste_prompts(current, target, { `/todo {action} {text}` }) then
					confirm(target, text, if action == "start" then "active" elseif action == "drop" then "dropped" else "done", nil)
					Sidebar.refocus(current, tab)
				end
			end
			if action == "drop" then
				cx:pick({ placeholder = "Drop task from the active plan?", items = {
					{ label = "Cancel" }, { label = "Drop task", detail = Sidebar.clip(text, 160), drop = true },
				} }):next(function(choice, _, current)
					if not choice or not choice.drop or not current then return end
					local target = live(current)
					local plan = target and Agents.omp_phases(current, pane)
					if target and plan then send(current, target, plan) end
				end)
			else send(cx, agent, phases) end
			return true
		end
	end
	repaint(cx, agent)
	return true
end

return M
