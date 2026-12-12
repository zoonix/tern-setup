#!/bin/sh
# Exercise the plugin's private functions in one Luau chunk without touching a live window.
set -eu
file=$(mktemp)
trap 'rm -f "$file"' EXIT
cat > "$file" <<'LUA'
local events, store, timers, widgets, commands = {}, {}, {}, {}, {}
local function ignore() end
local function node(k, p, c) return { k = k, p = p, c = c } end
local ui = { node = node, col = function(c) return node('col', nil, c) end,
    row = function(c) return node('row', nil, c) end, text = tostring, rule = tostring,
    button = function(label, p) return node('button', p) end, badge = tostring, span = tostring,
    progress = function(value, label) return node('progress', {value=value, label=label}) end }
local tern = { ui = ui, plugin = { data = '/plugin-data' },
    chrome = { widget = function(id, spec) widgets[id] = spec end, refresh = ignore },
    command = function(spec) commands[spec.id] = spec.run end, on = function(name, fn) events[name] = fn end,
    timer = function(_, fn) table.insert(timers, fn) end, now = function() return 0 end,
    sha256 = function(s) return tostring(#s) end,
    kv = { get = function(k) return store[k] end, set = function(k,v) store[k] = v end } }
LUA
cat window.luau >> "$file"
printf '\n' >> "$file"
cat >> "$file" <<'LUA'
local pad = scan_scratch('```md\n- [ ] example\n- [x] example\n```\n- [ ] real\r\n- [X] finished')
assert(#pad.open == 1 and pad.open[1].label == 'real' and pad.count == 1 and pad.done[6])
assert(quoted('say "hello" \\ path') == '"say \\"hello\\" \\\\ path"')
assert(scratch_path('/repo') ~= '/repo/scratch.md')
selected[1] = 'todo'; save_view(1)
selected[2] = 'servers'; save_view(2)
selected = {}; load_view(1); load_view(2)
assert(selected[1] == 'todo' and selected[2] == 'servers')
local files = {}
for i = 1, 1000 do files[i] = {path = 'file' .. i, unstaged = 'modified'} end
local status = { conflicts = {}, staged = {{path = 'index'}}, unstaged = files }
local _, changes = changes_view(status)
assert(#changes == PAGE and changes[1].path == 'index' and changes[1].staged)
offset = PAGE
_, changes = changes_view(status)
assert(changes[1].path == 'file' .. PAGE and #changes == PAGE)
offset = 0
local a, b = { pane = 1, command = 'omp', cwd = '/one' }, { pane = 2, command = 'omp', cwd = '/two' }
local sent, errorText, surface, saved, read, appended, toast
local cx
cx = {
    agents = { list = function() return {a,b} end },
    hosts = { list = function() return {{kind='local',panes={1}}, {kind='remote',panes={2}}} end },
    session = { tab_of = function() return 1 end, layout = ignore,
        surface = function() return surface end,
        pane = function(_, id) return {cwd = '/one', path = '/note', at_prompt = false, running = {line='unrelated'}} end },
    run = function(_, pane, text) sent = {pane, text} end,
    toast = function(_, level, text) toast = level; errorText = text end,
    docs = { read = function() return {next = function(_, fn) read = fn end} end,
        save = function() return {next = function(_, fn) saved = fn end} end,
        append = function(_, path, text)
            appended = {path, text}
            return {next=function(_, fn) fn({}, nil, cx) end}
        end },
    canvas = {set = ignore}, layout = {close = function() error('closed after failed save') end},
}
preferred[1] = 2
assert(source(cx, 1, nil) == b and source(cx, 1, 1) == a)
assert(not paste_prompts(cx, a, {'wrong destination'}) and not sent)
assert(omp_phases(cx, 1) == nil)
surface = {main = {k='editor', p={sendable=true, text='draft'}}}
assert(not paste_prompts(cx, b, {'do not overwrite'}) and not sent)
surface.main.p.text = ''
assert(paste_prompts(cx, b, {'hello'}) and sent[1] == 2)
sent = nil
run_when_ready(cx, 1, 'npm run dev', true)
assert(not sent and errorText == 'Server terminal is busy')
assert(local_cwd(cx, 1) == '/one' and not local_cwd(cx, 2) and not local_cwd(cx, 99))
assert(not local_host({kind='local', identity={hops={{method='local'}, {method='ssh'}}}}))
project_root(cx, 2, function(_, root, err) errorText = err; assert(not root) end)
assert(errorText == 'Focus a local terminal in a project.')
close_scratch(cx, 9)
saved(false, 'disk full', cx)
assert(errorText == 'Could not save the scratch pad')
local state = {root='/one', sidebar=9, tasks=true, version=0}
scratches[1] = state; selected[1] = 'scratch'
set_scratch(state, '- [ ] first')
scratch_action(cx, 1, state, 'scratch-check-' .. state.version .. '-1')
read('external change', nil, cx)
assert(state.text == 'external change' and not appended)
scratch_action(cx, 1, state, 'scratch-append', '- [ ] second')
read('new typing', nil, cx)
assert(appended[1] == scratch_path('/one') and appended[2] == '\n- [ ] second\n')
read_scratch(cx, 1, state); scratches[1] = nil
read('stale', nil, cx); assert(state.text == 'new typing' .. appended[2])
confirm_tasks(cx, a, {hello=false}); assert(toast == 'info')
table.remove(timers)(cx); assert(toast == 'info')
surface.main = {k='checklist',p={phases={{items={{text='Hello',status='pending'}}}}}}
table.remove(timers)(cx); assert(toast == 'success')
local focused = 12
cx.session.focused = function() return focused end
cx.layout.focus = function(_, pane) focused = pane end
local roster = {
    {pane=14, state='waiting_input'}, {pane=12, state='working'}, {pane=4, state='idle'},
    {pane=6, state='waiting_input'}, {pane=8, state='exited'},
}
cx.agents.list = function() return roster end
local ordered = live_agents(cx)
assert(#ordered == 4 and ordered[1].pane == 6 and ordered[2].pane == 14)
assert(ordered[3].state == 'working' and ordered[4].state == 'idle')
cx.session.sessions = function() return {{name='Default', tabs={1}}} end
for _, agent in roster do agent.cwd = '/work/project' end
surface.main.p.phases[1].items = {{text='Finished',status='done'}, {text='Current task',status='active'}}
local rows = agent_rows(cx).c
local found = false
for _, row in rows do
    if row == 'Current task' then found = true end
    if type(row) == 'table' and row.k == 'progress' then
        assert(row.p.value == 0.5 and row.p.label == '1/2')
    end
end
assert(found)
events.agent_state({pane=6}, cx)
assert(widgets.agents.render().text == '2 waiting')
next_waiting(cx); assert(focused == 6)
next_waiting(cx); assert(focused == 14)
next_waiting(cx); assert(focused == 6)
roster[1].state = 'idle'; roster[4].state = 'exited'
events.agent_finished({pane=6}, cx)
assert(widgets.agents.render().command == 'plugin.omp-sidebar.agents')
next_waiting(cx); assert(focused == 6 and errorText == 'No agents need input.')
local both = {path='same.lua', staged='modified', unstaged='modified'}
local mixed = {conflicts={}, staged={both}, unstaged={both}}
local _, entries = changes_view(mixed)
local requests, copied = {}, nil
ui.diff = function(text, path) return node('diff', {text=text, path=path}) end
cx.git = {diff=function(_, root, opts)
    return {next=function(_, callback) table.insert(requests, {opts=opts, callback=callback}) end}
end}
cx.copy = function(_, text) copied = text end
selected[1] = 'changes'
change_state = {pane=9, root='/one', status=mixed, rows=entries}
local function click(act) events.canvas_action({owner=OWNER,pane=9,act=act}, cx) end
click('diff-change-1')
click('diff-change-2')
assert(requests[1].opts.staged and not requests[2].opts.staged and requests[2].opts.path == 'same.lua')
local patch = '@@ -1 +1 @@\n-old\n+' .. string.rep('new', 10000)
requests[2].callback(patch, nil, cx)
requests[1].callback('stale', nil, cx)
click('copy-patch')
assert(copied == patch)
local displayed = patch_view(change_state.preview).c
assert(displayed[#displayed].k == 'diff' and #displayed[#displayed].p.text < #patch)
preferred[1] = 1
a.state = 'idle'
cx.agents.list = function() return {a} end
tern.json = {encode=function(s) return string.format('%q',s) end}
local resolve
cx.git.repo = function() return {next=function(_, callback) resolve=callback end} end
sent = nil
click('review-patch')
click('diff-change-2')
assert(change_state.preview == nil)
resolve({root='/one'},nil,cx)
assert(not sent)
click('diff-change-2')
requests[3].callback(patch,nil,cx)
roots['/one'] = {path='/other', expires=100}
click('review-patch')
assert(not sent and errorText == 'Changes and OMP projects differ')
roots['/one'] = {path='/one', expires=100}
a.state = 'working'
click('review-patch')
assert(not sent)
a.state = 'idle'
surface.main = {k='editor',p={text='draft',sendable=true}}
click('review-patch')
assert(not sent and errorText == "OMP's prompt has a draft")
surface.main.p.text = ''
click('review-patch')
assert(sent[1] == 1 and sent[2]:find('index to working tree',1,true) and sent[2]:find('"same.lua"',1,true))
assert(sent[2]:sub(-1) == '\r' and not sent[2]:find('newnew',1,true) and focused == 1)
sent = nil
click('diff-change-1')
click('review-patch')
assert(not sent)
requests[4].callback('staged patch',nil,cx)
click('review-patch')
assert(sent[2]:find('HEAD to index',1,true) and not sent[2]:find('working tree',1,true))
selected[1], scratches[1] = 'scratch', state
local phases = {{items={{text='Existing', status='active'}}}}
surface.main = {k='row', c={{k='editor',p={text='',sendable=true}}, {k='checklist',p={phases=phases}}}}
set_scratch(state, '- [x] done\n- [ ] first\n- [ ] existing\n- [ ] last')
mark_matches(state, phases)
assert(not state.scan.open[1].in_omp and state.scan.open[2].in_omp)
click('scratch-next')
assert(sent[2]:find('first',1,true) and #state.scan.open == 3)
click('scratch-select')
click('scratch-pick-' .. state.version .. '-3')
click('scratch-pick-' .. state.version .. '-4')
click('scratch-selected')
assert(sent[2]:find('/todo append Scratch \"last\"',1,true) and not sent[2]:find('first') and not sent[2]:find('existing'))
click('scratch-select')
click('scratch-pick-' .. state.version .. '-2')
set_scratch(state, '- [ ] replacement')
sent = nil
click('scratch-selected')
assert(not sent)
state.tasks, state.picks = false, nil
local note = 'notes\n- [x] finished\n```\n- [x] example\n```\n- [ ] first'
set_scratch(state, note)
local edit
cx.docs.edit = function(_, path, spec) edit = spec; return {next=ignore} end
click('scratch-archive')
read(note, nil, cx)
assert(appended[1] == scratch_path('/one', true) and appended[2] == '- [x] finished\n')
saved(false, 'full', cx)
assert(not edit and state.text == note)
click('scratch-archive')
read(note, nil, cx)
saved(true, nil, cx)
assert(edit.replace == 'notes\n```\n- [x] example\n```\n- [ ] first')
selected[1] = 'history'
canonical = true
tern.fs = {exists=function() return true end}
cx.agents.transcript = function() return {{role='user',text='plan\nthis'}} end
cx.prompt = function(_, opts)
    assert(opts.value == 'plan this')
    return {next=function(_, callback) callback('edited task',nil,cx) end}
end
local function action(message, name)
    for _, item in message.p.actions do
        if item.act:find('history-' .. name .. '-', 1, true) == 1 then return item.act end
    end
    error('Missing action: ' .. name)
end
local prompt = history_view(read_history(cx, a)).c[2]
click(action(prompt, 'task'))
read('notes', nil, cx)
assert(appended[1] == scratch_path('/one') and appended[2] == '\n- [ ] edited task\n')
saved(true,nil,cx)
assert(toast == 'success')
sent = nil
surface.main.c[1].p.text = 'existing draft'
click(action(prompt, 'reuse'))
assert(not sent and errorText == "OMP's prompt has a draft")
surface.main.c[1].p.text = ''
click(action(prompt, 'reuse'))
assert(sent[1] == 1 and sent[2] == '\27[200~plan\nthis\27[201~' and focused == 1)
local long = string.rep('a', READER_BYTES - 1) .. '界\n- [ ] Find.Me'
local messages = {{role='user',text='find.me'}, {role='assistant',text='findXme'}, {role='assistant',text=long}}
cx.agents.transcript = function(_, pane, opts)
    assert(pane == 1 and opts.last == 1000)
    return messages
end
local old_refresh = refresh
local rendered
refresh = function() rendered = history_view({}).c end
cx.prompt = function() return {next=function(_, cb) cb(' FIND.me ', nil, cx) end} end
click('history-search')
assert(#history.results == 2 and rendered[3].c[1]:find('Find.Me',1,true) and rendered[4].c[1] == 'find.me')
click(action(rendered[3], 'copy'))
assert(copied == long)
click(action(rendered[3], 'note'))
read('notes\n',nil,cx)
assert(appended[2]:find('> - [ ] Find.Me', 1, true) and #scan_scratch(appended[2]).open == 0)
saved(true,nil,cx)
click(action(rendered[3], 'expand'))
local tail = rendered[2].c[1]
assert(tail == '界\n- [ ] Find.Me')
click('history-prev')
assert(rendered[2].c[1] .. tail == long)
click('history-back')
assert(rendered[4].c[1] == 'find.me')
click('history-clear')
assert(not history.results and not history.query)
local many = {}
for i = 1, 45 do many[i] = {role='user', text='query ' .. i} end
history.results = search_history(many, 'query')
click('page-next')
assert(rendered[4].c[1] == 'query 5' and rendered[#rendered].c[1] == 'query 1')
click('history-clear')
assert(#search_history(many, 'not present') == 0)
history = new_history(0)
cx.agents.transcript = function() return {} end
history_view(read_history(cx, a))
local resumed = string.rep('hello ', 200)
refresh = function(current) rendered = history_view(read_history(current,a)).c end
timers[#timers](cx)
assert(rendered[2].k == 'empty')
cx.agents.transcript = function() return {{role='user',text=resumed}} end
timers[#timers](cx)
assert(#rendered[2].c[1] < #resumed)
click(action(rendered[2], 'expand'))
assert(rendered[2].c[1] == resumed)
local reuse = action(rendered[2], 'reuse')
sent = nil
preferred[1] = 2
click(reuse)
assert(not sent)
preferred[1] = 1
refresh = old_refresh
local opened
cx.board = {boards=function() return {next=function(_, callback)
    callback({{path='/one/TODO.md'}, {path='/one-other/TODO.md'}},nil,cx)
end} end, open=function(_, path) opened=path end}
cx.pick = function(_, opts)
    assert(#opts.items == 1)
    return {next=function(_, callback) callback(opts.items[1],nil,cx) end}
end
project_boards(cx, '/one')
assert(opened == '/one/TODO.md')
local adds, dels = line_totals({staged={{staged_stat={3,1}}}, unstaged={{unstaged_stat={2,4}}, {}}})
assert(adds == 5 and dels == 5)
local pending
cx.git.repo = function(_, pane)
    assert(pane == 1)
    return {next=function(_, callback) pending=callback end}
end
cx.hosts.list = function() return {{kind='local',panes={1}}, {kind='remote',name='Build',panes={2}}} end
refresh_project(cx,9,1,'history')
project.repo = {branch='main',ahead=2,behind=1}
assert(project_header(project).c[2].c[1].p.text == 'main ↑2 ↓1')
collapsed = true
assert(#project_header(project).c == 1)
collapsed = false
refresh_project(cx,9,2,'history')
pending({root='/stale'},nil,cx)
assert(project.host == 'Build' and project.root ~= '/stale' and #project_header(project).c == 1)
focused = 1
cx.session.pane = function(_, id) return {kind='terminal', cwd=if id == 1 then '/one' else '/two'} end
cx.agents.list = function() return {} end
local answer
cx.prompt = function(_, opts)
    assert(opts.placeholder:find('one', 1, true))
    return {next=function(_, callback) answer=callback end}
end
read = nil
commands['quick-add'](cx)
answer(nil,nil,cx)
assert(not read and not store.enabled)
commands['quick-add'](cx)
answer('  ',nil,cx)
assert(not read)
commands['quick-add'](cx)
answer('  check keyboard shortcuts  ',nil,cx)
read('existing note',nil,cx)
assert(appended[1] == scratch_path('/one') and appended[2] == '\n- [ ] check keyboard shortcuts\n')
saved(true,nil,cx)
assert(not store.enabled)
focused, answer = 2, nil
commands['quick-add'](cx)
assert(not answer and errorText == 'Focus a local terminal in a project.')
focused = 1
local openedMode
refresh = function() openedMode = selected[1] end
for _, mode in {'history','todo','changes','servers','scratch','agents'} do
    commands[mode](cx)
    assert(store.enabled and openedMode == mode and store['view:1'].mode == mode and selected[2] == 'servers')
end
shown, work[1], focused = {tab=1,pane=9}, 1, 9
commands.history(cx)
assert(focused == 1)
print('Window regression checks passed')
LUA
luau "$file"
