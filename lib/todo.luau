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

-- Rows rather than the native checklist, whose items take no clicks.

function M.view(agent: AgentBlock?, phases: { any }?): Node
	if not agent then return Sidebar.no_session() end
	local add = Sidebar.button("Add", "todo-add", { icon = "plus" })
	if not phases or #phases == 0 then
		return ui.node("empty", { icon = "list-checks", title = if phases then "No OMP todos yet" else "No visible OMP checklist",
			text = "Add a task or show the plan in OMP." }, { add })
	end
	local children: { Node } = {}
	if Sidebar.offset > 0 then
		local count = 0
		for _, phase in phases do count += #(phase.items or {}) end
		Sidebar.clamp_page(count)
	end
	local total, closed = 0, 0
	for _, phase in phases do
		local rows: { Node } = {}
		local finished = 0
		for _, item in phase.items or {} do
			local text = if type(item.text) == "string" then item.text else ""
			local settled = item.status == "done" or item.status == "dropped"
			if settled then finished += 1 end
			total += 1
			if total <= Sidebar.offset or total > Sidebar.offset + Sidebar.PAGE then continue end
			local label = Sidebar.clip(text, 160)
			table.insert(rows, ui.row({
				if settled then Sidebar.button("", "todo-noop", { icon = if item.status == "done" then "check" else "minus", disabled = true })
					else Sidebar.button("", "todo-done=" .. tern.sha256(text), {
						icon = "square", disabled = not safe_label(text), title = "Mark done", aria = "Mark done: " .. label,
					}),
				ui.text({ ui.span(label, if settled then "muted" elseif item.status == "active" then "strong" else nil) }),
			}))
		end
		closed += finished
		if #rows == 0 then continue end
		local title = if type(phase.title) == "string" then Sidebar.clip(phase.title, 100) .. " " else ""
		table.insert(children, ui.rule(`{title}{finished}/{#phase.items}`))
		table.move(rows, 1, #rows, #children + 1, children)
	end
	table.insert(children, 1, ui.node("row", { justify = "between", align = "center" }, { ui.text(`{closed}/{total} done`), add }))
	Sidebar.pagination(children, total)
	return ui.col(children)
end

function M.task_key(text: string): string
	return (text:gsub("%c", " "):match("^%s*(.-)%s*$") or ""):lower()
end

function M.omp_tasks(phases: { any }?): { [string]: boolean }
	local have: { [string]: boolean } = {}
	if phases then
		for _, phase in phases do
			for _, item in phase.items or {} do
				if type(item.text) == "string" then have[M.task_key(item.text)] = true end
			end
		end
	end
	return have
end

function M.confirm_tasks(cx: Cx, agent: AgentBlock, expected: { [string]: boolean })
	local pane = agent.pane
	local deadline = tern.now() + 4000
	cx:toast("info", "Sent to OMP", "Checking the task list…")
	local function check(current: Cx?)
		if not current or not current.session:pane(pane) then return end
		local phases = Agents.omp_phases(current, pane)
		if phases then
			for _, phase in phases do
				for _, item in phase.items or {} do
					if type(item.text) == "string" then
						local key = M.task_key(item.text)
						if expected[key] == false then expected[key] = nil end
						if expected[item.text] and item.status == "done" then expected[item.text] = nil end
					end
				end
			end
		end
		if not next(expected) then
			current:toast("success", "OMP task update confirmed")
			Sidebar.schedule()
		elseif tern.now() < deadline then
			tern.timer(400, check)
		else
			current:toast("info", "Could not confirm every task", "Check OMP before sending again.")
		end
	end
	tern.timer(250, check)
end

function M.action(cx: Cx, tab: number, event: CanvasAction): boolean
	if event.act == "todo-done" and event.value then
		local agent = Agents.source(cx, tab, nil)
		if not agent or Agents.preferred[tab] ~= agent.pane then return true end
		-- OMP fuzzy-matches the raw remainder for done; only append tokenizes quotes.
		local phases = Agents.omp_phases(cx, agent.pane)
		if not phases then cx:toast("info", "No visible OMP checklist"); return true end
		local selected: string? = nil
		local counts: { [string]: number } = {}
		for _, phase in phases do
			for _, item in phase.items or {} do
				local text = item.text
				if type(text) ~= "string" then continue end
				local key = M.task_key(text)
				counts[key] = (counts[key] or 0) + 1
				if item.status ~= "done" and item.status ~= "dropped" and tern.sha256(text) == event.value then
					selected = text
				end
			end
		end
		if not selected or not safe_label(selected) then
			cx:toast("info", "Task changed or unavailable. Check OMP.")
		elseif counts[M.task_key(selected)] ~= 1 then
			cx:toast("info", "Multiple tasks match. Complete this task in OMP.")
		elseif Agents.paste_prompts(cx, agent, { "/todo done " .. selected }) then
			M.confirm_tasks(cx, agent, { [selected] = true })
			Sidebar.refocus(cx, tab)
		end
	elseif event.act == "todo-add" then
		local agent = Agents.source(cx, tab, nil)
		if not agent then return true end
		cx:prompt({ placeholder = "New todo", icon = "plus", action = "add" }):next(function(text, _err, current)
			local task = if text then text:match("^%s*(.-)%s*$") else nil
			if not current or not task or task == "" or current.session:tab_of(agent.pane) ~= tab then return end
			if Agents.paste_prompts(current, agent, { "/todo append " .. M.quoted(task) }) then
				M.confirm_tasks(current, agent, { [M.task_key(task)] = false })
			end
			Sidebar.refocus(current, tab)
		end)
	end
	return true
end

return M
