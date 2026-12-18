--!strict
local Sidebar = require("./sidebar")
local M = {}

-- Lookup by pane, not by path: two hosts can report the same absolute directory.
local pending: { [string]: boolean } = {}
local misses: { [string]: number } = {}
local active = 0

function M.local_roots(cx: WindowCx, agents: { AgentBlock }, labels: { [number]: string }?): { [number]: string }
	local hosts: { [number]: ManagedHost } = {}
	for _, host in cx.hosts:list() do
		for _, pane in host.panes do hosts[pane] = host end
	end
	local roots: { [number]: string } = {}
	local now = tern.now()
	for path, expiry in misses do
		if expiry <= now then misses[path] = nil end
	end
	for _, agent in agents do
		local pane = agent.pane
		local host = hosts[pane]
		if not host or not Sidebar.local_host(host) then
			if labels then
				local machine = if host then `{host.name} #{host.id}` else `Pane #{pane}`
				labels[pane] = `{machine} · {agent.cwd}`
			end
			continue
		end
		local info = cx.session:pane(pane)
		local cwd = if info then info.cwd else nil
		if labels then labels[pane] = if agent.cwd ~= "" then agent.cwd else `Pane #{pane}` end
		if not cwd or cwd:sub(1, 1) ~= "/" then continue end
		local known = Sidebar.roots[cwd]
		if known and known.git and known.expires > now then
			roots[pane] = known.path
			if labels then labels[pane] = known.path end
		elseif not pending[cwd] and not misses[cwd] and active < 4 then
			active += 1
			pending[cwd] = true
			cx.git:repo(pane):next(function(repo, _, current)
				pending[cwd] = nil
				active -= 1
				if not current or Sidebar.local_cwd(current, pane) ~= cwd then return end
				if repo then Sidebar.cache_root(cwd, repo.root, tern.now(), true)
				else misses[cwd] = tern.now() + 30000 end
				Sidebar.schedule()
			end)
		end
	end
	return roots
end

return M
