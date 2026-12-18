--!strict
local M = {}

-- OMP keeps the last tool's label after completion. Only the compaction
-- variant adds a progress bar to the working row; the background HUD can be empty.
local function compacting(node: TspNode?): boolean
	if not node or not node.c then return false end
	local props = node.p
	if props and (props.hidden or props.quiet) then return false end
	local role = props and props.role
	for _, child in node.c do
		local p = child.p
		if p and (p.hidden or p.quiet) then continue end
		if role == "omp.working" and child.k == "progress" then return true end
		if role == "omp.hud.compaction" and p and p.role == "omp.hud.progress" then return true end
		if compacting(child) then return true end
	end
	return false
end

local tools: { [string]: string } = {
	read = "reading", grep = "reading", ast_grep = "reading", glob = "reading", find = "reading", web_search = "reading",
	write = "writing", edit = "writing", ast_edit = "writing", apply_patch = "writing",
	think = "thinking",
}

local verbs: { [string]: string } = {
	read = "reading", reading = "reading", inspect = "reading", inspecting = "reading",
	write = "writing", writing = "writing", edit = "writing", editing = "writing",
	test = "testing", testing = "testing", pytest = "testing", jest = "testing", vitest = "testing",
	think = "thinking", thinking = "thinking",
}

local function intent(label: string): string?
	local text = label:sub(1, 120):lower()
	local verb = text:match("^%s*(%a+)")
	if not verb then return nil end
	if verb == "run" or verb == "running" or verb == "npm" or verb == "pnpm" or verb == "bun"
		or verb == "yarn" or verb == "cargo" or verb == "go" or verb == "make" then
		if text:find("%f[%a]tests?%f[%A]") then return "testing" end
	end
	return verbs[verb]
end

function M.activity(cx: WindowCx, pane: number, dock: TspNode?, task: string?): string?
	if compacting(dock) then return "compacting" end
	local message = cx.agents:transcript(pane, { last = 1 })[1]
	if message and message.role == "assistant" and message.tools then
		for i = #message.tools, 1, -1 do
			local tool = message.tools[i]
			if tool.status ~= "running" then continue end
			local pose: string? = tools[tool.name]
			-- The bash card's target is its public intent, not the command body or output.
			if tool.name == "bash" and type(tool.target) == "string" then pose = intent(tool.target) end
			if pose then return pose end
		end
	end
	return if task then intent(task) else nil
end

return M
