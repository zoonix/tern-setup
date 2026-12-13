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
    sha256 = function(s)
        local hash = 0
        for i = 1, #s do hash = (hash * 31 + s:byte(i)) % 4294967296 end
        return string.format('%x', hash)
    end,
    kv = { get = function(k) return store[k] end, set = function(k,v) store[k] = v end } }

-- Standalone Luau modules cannot see the local Tern fixture. Give each its own
-- scope and share its return value just as Tern's per-window require does.
local modules = {}

local function require(path) return assert(modules[path], path) end
LUA
for name in sidebar agents todo scratch history changes servers; do
    printf 'modules["./%s"] = (function()\n' "$name" >> "$file"
    cat "lib/$name.luau" >> "$file"
    printf 'end)()\nmodules["./lib/%s"] = modules["./%s"]\n' "$name" "$name" >> "$file"
done
cat window.luau >> "$file"
printf '\n' >> "$file"
cat >> "$file" <<'LUA'
local pad = Scratch.scan('```md\n- [ ] example\n- [x] example\n```\n- [ ] real\r\n- [X] finished')
assert(#pad.open == 1 and pad.open[1].label == 'real' and pad.count == 1 and pad.done[6])
assert(Todo.quoted('say "hello" \\ path') == '"say \\"hello\\" \\\\ path"')
assert(Scratch.path('/repo') ~= '/repo/scratch.md')
Sidebar.selected[1] = 'todo'; Sidebar.save_view(1)
Sidebar.selected[2] = 'servers'; Sidebar.save_view(2)
Sidebar.selected = {}; Sidebar.load_view(1); Sidebar.load_view(2)
assert(Sidebar.selected[1] == 'todo' and Sidebar.selected[2] == 'servers')
local files = {}
for i = 1, 1000 do files[i] = {path = 'file' .. i, unstaged = 'modified'} end
local status = { conflicts = {}, staged = {{path = 'index'}}, unstaged = files }
local _, changes = Changes.view(status)
assert(#changes == Sidebar.PAGE and changes[1].path == 'index' and changes[1].staged)
Sidebar.offset = Sidebar.PAGE
_, changes = Changes.view(status)
assert(changes[1].path == 'file' .. Sidebar.PAGE and #changes == Sidebar.PAGE)
local shrunk = {conflicts={},staged={},unstaged={table.unpack(files,1,Sidebar.PAGE)}}
_, changes = Changes.view(shrunk)
assert(Sidebar.offset == 0 and #changes == Sidebar.PAGE and changes[1].path == 'file1')
Sidebar.offset = Sidebar.PAGE
local todoRows = Todo.view({pane=1}, {{items={{text='Last remaining task',status='active'}}}}).c
assert(Sidebar.offset == 0 and #todoRows == 3)
local a, b = { pane = 1, command = 'omp', cwd = '/one' }, { pane = 2, command = 'omp', cwd = '/two' }
local sent, errorText, surface, saved, read, appended, toast
local windowKey = ''
local cx
cx = {
    window_key = function() return windowKey end,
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
Agents.preferred[1] = 2
assert(Agents.source(cx, 1, nil) == b and Agents.source(cx, 1, 1) == a)
assert(not Agents.paste_prompts(cx, a, {'wrong destination'}) and not sent)
assert(Agents.omp_phases(cx, 1) == nil)
surface = {main = {k='editor', p={sendable=true, text='draft'}}}
assert(not Agents.paste_prompts(cx, b, {'do not overwrite'}) and not sent)
surface.main.p.text = ''
assert(Agents.paste_prompts(cx, b, {'hello'}) and sent[1] == 2)
sent = nil
Servers.run_when_ready(cx, 1, {command='npm run dev'}, true)
assert(not sent and errorText == 'Server terminal is busy')
assert(Sidebar.local_cwd(cx, 1) == '/one' and not Sidebar.local_cwd(cx, 2) and not Sidebar.local_cwd(cx, 99))
assert(not Sidebar.local_host({kind='local', identity={hops={{method='local'}, {method='ssh'}}}}))
Sidebar.project_root(cx, 2, function(_, root, err) errorText = err; assert(not root) end)
assert(errorText == 'Focus a local terminal in a project.')
Scratch.close(cx, 9)
saved(false, 'disk full', cx)
assert(errorText == 'Could not save the scratch pad')
local state = {root='/one', sidebar=9, tasks=true, version=0}
Scratch.by_tab[1] = state; Sidebar.selected[1] = 'scratch'
Scratch.set_text(state, '- [ ] first')
Scratch.edit(cx, 1, state, 'scratch-check-' .. state.version .. '-1')
read('external change', nil, cx)
assert(state.text == 'external change' and not appended)
Scratch.edit(cx, 1, state, 'scratch-append', '- [ ] second')
read('new typing', nil, cx)
assert(appended[1] == Scratch.path('/one') and appended[2] == '\n- [ ] second\n')
Scratch.read(cx, 1, state); Scratch.by_tab[1] = nil
read('stale', nil, cx); assert(state.text == 'new typing' .. appended[2])
Todo.confirm_tasks(cx, a, {hello=false}); assert(toast == 'info')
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
local ordered = Agents.live(cx)
assert(#ordered == 4 and ordered[1].pane == 6 and ordered[2].pane == 14)
assert(ordered[3].state == 'working' and ordered[4].state == 'idle')
cx.session.sessions = function() return {{name='Default', tabs={1}}} end
for _, agent in roster do agent.cwd = '/work/project' end
surface.main.p.phases[1].items = {{text='Finished',status='done'}, {text='Current task',status='active'}}
Sidebar.offset = Sidebar.PAGE
local rows = Agents.view(cx).c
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
Agents.next_waiting(cx); assert(focused == 6)
Agents.next_waiting(cx); assert(focused == 14)
Agents.next_waiting(cx); assert(focused == 6)
roster[1].state = 'idle'; roster[4].state = 'exited'
events.agent_finished({pane=6}, cx)
assert(widgets.agents.render().command == 'plugin.omp-sidebar.agents')
Agents.next_waiting(cx); assert(focused == 6 and errorText == 'No agents need input.')
local both = {path='same.lua', staged='modified', unstaged='modified'}
local mixed = {conflicts={}, staged={both}, unstaged={both}}
local _, entries = Changes.view(mixed)
local requests, copied = {}, nil
ui.diff = function(text, path) return node('diff', {text=text, path=path}) end
cx.git = {diff=function(_, root, opts)
    return {next=function(_, callback) table.insert(requests, {opts=opts, callback=callback}) end}
end}
cx.copy = function(_, text) copied = text end
Sidebar.selected[1] = 'changes'
Changes.state = {pane=9, root='/one', status=mixed, rows=entries}

local function click(act) events.canvas_action({owner=OWNER,pane=9,act=act}, cx) end
do
    local interrupted
    cx.agents.interrupt = function(_, id) interrupted = id end
    roster[1].state = 'working'
    local stop = Agents.status_bar(roster[2]).c[2].c[1].p.actions.click
    Agents.preferred[1] = roster[1].pane
    click(stop)
    assert(not interrupted)
    Agents.preferred[1] = roster[2].pane
    click(stop)
    assert(interrupted == roster[2].pane)
end
click('diff-change-1')
click('diff-change-2')
assert(requests[1].opts.staged and not requests[2].opts.staged and requests[2].opts.path == 'same.lua')
local patch = '@@ -1 +1 @@\n-old\n+' .. string.rep('new', 10000)
requests[2].callback(patch, nil, cx)
requests[1].callback('stale', nil, cx)
click('copy-patch')
assert(copied == patch)
local displayed = Changes.patch_view(Changes.state.preview).c
assert(displayed[#displayed].k == 'diff' and #displayed[#displayed].p.text < #patch)
Agents.preferred[1] = 1
a.state = 'idle'
cx.agents.list = function() return {a} end
tern.json = {encode=function(s) return string.format('%q',s) end}
local resolve
cx.git.repo = function() return {next=function(_, callback) resolve=callback end} end
sent = nil
click('review-patch')
click('diff-change-2')
assert(Changes.state.preview == nil)
resolve({root='/one'},nil,cx)
assert(not sent)
click('diff-change-2')
requests[3].callback(patch,nil,cx)
Sidebar.roots['/one'] = {path='/other', expires=100}
click('review-patch')
assert(not sent and errorText == 'Changes and OMP projects differ')
Sidebar.roots['/one'] = {path='/one', expires=100}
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
Sidebar.selected[1], Scratch.by_tab[1] = 'scratch', state
local phases = {{items={{text='Existing', status='active'}}}}
surface.main = {k='row', c={{k='editor',p={text='',sendable=true}}, {k='checklist',p={phases=phases}}}}
do
    local original = phases[1].items
    local function complete(label, other)
        phases[1].items = {{text=label,status='active'}, other}
        sent = nil
        events.canvas_action({owner=OWNER,pane=9,act='todo-done',value=tern.sha256(label)}, cx)
    end
    for _, label in {'', ' ', '\t', '\u{a0}', '\u{2007}\u{3000}', '\u{feff}', ' padded ', 'a\nb'} do
        complete(label)
        assert(not sent)
    end
    complete('Check api', {text='Check API',status='done'})
    assert(not sent)
    complete('Repeat', {text='Repeat',status='active'})
    assert(not sent)
    complete('Check API')
    assert(sent and sent[2]:find('/todo done Check API',1,true))
    phases[1].items = {{text='Check api',status='done'}}
    table.remove(timers)(cx)
    assert(toast == 'info')
    phases[1].items = {{text='Check API',status='done'}}
    table.remove(timers)(cx)
    assert(toast == 'success')
    phases[1].items = original
end
Scratch.set_text(state, '- [x] done\n- [ ] first\n- [ ] existing\n- [ ] last')
Scratch.mark_matches(state, phases)
assert(not state.scan.open[1].in_omp and state.scan.open[2].in_omp)
Sidebar.offset = Sidebar.PAGE
local taskRows = Scratch.view(state).c
assert(Sidebar.offset == 0 and taskRows[3].c[1].p.actions.click == 'scratch-check-' .. state.version .. '-2')
click('scratch-next')
assert(sent[2]:find('first',1,true) and #state.scan.open == 3)
click('scratch-select')
click('scratch-pick-' .. state.version .. '-3')
click('scratch-pick-' .. state.version .. '-4')
do
    sent, Sidebar.roots['/one'] = nil, nil
    click('scratch-selected')
    click('scratch-pick-' .. state.version .. '-2')
    resolve({root='/one'}, nil, cx)
    assert(not sent)
    local checklist, pick, confirm = surface.main.c[2], cx.pick, nil
    surface.main.c[2] = nil
    cx.pick = function() return {next=function(_, callback) confirm=callback end} end
    click('scratch-selected')
    click('scratch-pick-' .. state.version .. '-2')
    confirm({send=true}, nil, cx)
    assert(not sent)
    surface.main.c[2], cx.pick = checklist, pick
end
click('scratch-selected')
assert(sent[2]:find('/todo append Scratch \"last\"',1,true) and not sent[2]:find('first') and not sent[2]:find('existing'))
click('scratch-select')
click('scratch-pick-' .. state.version .. '-2')
Scratch.set_text(state, '- [ ] replacement')
sent = nil
click('scratch-selected')
assert(not sent)
state.tasks, state.picks = false, nil
local note = 'notes\n- [x] finished\n```\n- [x] example\n```\n- [ ] first'
Scratch.set_text(state, note)
local edit, edited
cx.docs.edit = function(_, path, spec)
    assert(path == Scratch.path('/one'))
    edit = spec
    return {next=function(_, callback) edited=callback end}
end
do
    local layout, pane, inspect = cx.session.layout, cx.session.pane, cx.session.read
    local editor = {kind='file',path=Scratch.path('/other')}
    cx.session.layout = function() return {root={split='down',{pane=9},{pane=7}}} end
    cx.session.pane = function(_, id) if id == 7 then return editor end; return pane(cx,id) end
    cx.session.read = function() return {kind='file',caret={line=1}} end
    read = nil
    click('scratch-convert')
    assert(not read and not edit)
    editor.path = Scratch.path('/one')
    click('scratch-convert')
    Scratch.by_tab[1] = nil
    read(note,nil,cx)
    assert(not edit and not state.busy)
    Scratch.by_tab[1] = state
    cx.session.layout, cx.session.pane, cx.session.read = layout, pane, inspect
end
do
    local archive = 'previous'
    local function archiveNote()
        appended, saved, edit = nil, nil, nil
        click('scratch-archive')
        read(note, nil, cx)
        read(archive, nil, cx)
        if appended then
            assert(appended[1] == Scratch.path('/one', true))
            archive ..= appended[2]
        end
    end
    archiveNote()
    assert(archive == 'previous\n- [x] finished\n')
    saved(false, 'full', cx)
    assert(not edit and state.text == note)
    read(note, nil, cx)
    archiveNote()
    assert(not appended)
    saved(true, nil, cx)
    read(note, nil, cx)
    assert(edit.find == note and edit.replace == 'notes\n```\n- [x] example\n```\n- [ ] first')
    edited(nil, 'source changed', cx)
    note = 'new notes\n' .. note
    read(note, nil, cx)
    archiveNote()
    assert(not appended)
    saved(true, nil, cx)
    note ..= '\n- [x] finished'
    read(note, nil, cx)
    assert(not edit and state.text == note)
    archiveNote()
    assert(archive == 'previous\n- [x] finished\n- [x] finished\n')
    saved(true, nil, cx)
    read(note, nil, cx)
    assert(edit.find == note and edit.replace == 'new notes\nnotes\n```\n- [x] example\n```\n- [ ] first\n')
    edited({}, nil, cx)
end
Sidebar.selected[1] = 'history'
ui.md = ui.text
tern.process = {run=function(_, _, callback)
    callback({status=0,stdout='/plugin-data/scratch\n'},cx)
end}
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
local prompt = History.view(History.read(cx, a)).c[2]
click(action(prompt, 'task'))
read('notes', nil, cx)
assert(appended[1] == Scratch.path('/one') and appended[2] == '\n- [ ] edited task\n')
saved(true,nil,cx)
assert(toast == 'success')
sent = nil
surface.main.c[1].p.text = 'existing draft'
click(action(prompt, 'reuse'))
assert(not sent and errorText == "OMP's prompt has a draft")
surface.main.c[1].p.text = ''
click(action(prompt, 'reuse'))
assert(sent[1] == 1 and sent[2] == '\27[200~plan\nthis\27[201~' and focused == 1)
local long = string.rep('a', History.READER_BYTES - 1) .. '界\n- [ ] Find.Me'
local messages = {{role='user',text='find.me'}, {role='assistant',text='findXme'}, {role='assistant',text=long}}
cx.agents.transcript = function(_, pane, opts)
    assert(pane == 1 and opts.last <= 1000)
    return messages
end
local old_refresh = Sidebar.refresh
local rendered
Sidebar.refresh = function(current) rendered = History.view(History.read(current,a)).c end
Sidebar.refresh(cx)
cx.prompt = function() return {next=function(_, cb) cb(' FIND.me ', nil, cx) end} end
click('history-search')
assert(#History.state.results == 2 and rendered[3].c[1]:find('Find.Me',1,true) and rendered[4].c[1] == 'find.me')
click(action(rendered[3], 'copy'))
assert(copied == long)
click(action(rendered[3], 'note'))
read('notes\n',nil,cx)
assert(appended[2]:find('> - [ ] Find.Me', 1, true) and #Scratch.scan(appended[2]).open == 0)
saved(true,nil,cx)
click(action(rendered[3], 'expand'))
local tail = rendered[2].c[1]
assert(tail == '界\n- [ ] Find.Me')
click('history-prev')
assert(rendered[2].c[1] .. tail == long)
click('history-back')
assert(rendered[4].c[1] == 'find.me')
click('history-clear')
assert(not History.state.results and not History.state.query)
local many = {}
for i = 1, 45 do many[i] = {role='user', text='query ' .. i} end
History.state.results = History.search(many, 'query')
click('page-next')
assert(rendered[4].c[1] == 'query 5' and rendered[#rendered].c[1] == 'query 1')
click('page-next')
assert(rendered[4].c[1] == 'query 5' and rendered[#rendered].c[1] == 'query 1')
click('history-clear')
assert(#History.search(many, 'not present') == 0)
History.state = History.new(0)
cx.agents.transcript = function() return {} end
History.view(History.read(cx, a))
local resumed = string.rep('hello ', 200)
timers[#timers](cx)
assert(rendered[2].k == 'empty')
cx.agents.transcript = function() return {{role='user',text=resumed}} end
timers[#timers](cx)
assert(#rendered[2].c[1] < #resumed)
click(action(rendered[2], 'expand'))
assert(rendered[2].c[1] == resumed)
local reuse = action(rendered[2], 'reuse')
sent = nil
Agents.preferred[1] = 2
click(reuse)
assert(not sent)
Agents.preferred[1] = 1
-- /new while expanded: a click can arrive before the next refresh.
cx.agents.transcript = function() return {} end
click(reuse)
assert(not sent and not History.state.expanded and rendered[2].k == 'empty')
-- /resume can reuse the same prompt in the same pane, with a different reply.
messages = {{role='user',text=resumed}, {role='assistant',text='old reply'}}
cx.agents.transcript = function() return messages end
Sidebar.refresh(cx)
cx.prompt = function() return {next=function(_, cb) cb('old reply', nil, cx) end} end
click('history-search')
assert(rendered[3].c[1] == 'old reply')
messages[2] = {role='assistant',text='new reply'}
timers[#timers](cx)
assert(not History.state.query and not History.state.results and rendered[3].c[1] == 'new reply')
click(reuse)
assert(not sent)
do
    local answer
    cx.prompt = function() return {next=function(_, cb) answer = cb end} end
    click('history-search')
    messages = {{role='user',text='another session'}}
    answer('another', nil, cx)
    assert(not History.state.results and rendered[2].c[1] == 'another session')
end
Sidebar.refresh = old_refresh
local opened
cx.board = {boards=function() return {next=function(_, callback)
    callback({{path='/one/TODO.md'}, {path='/one-other/TODO.md'}},nil,cx)
end} end, open=function(_, path) opened=path end}
cx.pick = function(_, opts)
    assert(#opts.items == 1)
    return {next=function(_, callback) callback(opts.items[1],nil,cx) end}
end
Scratch.project_boards(cx, '/one')
assert(opened == '/one/TODO.md')
local adds, dels = Sidebar.line_totals({staged={{staged_stat={3,1}}}, unstaged={{unstaged_stat={2,4}}, {}}})
assert(adds == 5 and dels == 5)
local pending
cx.git.repo = function(_, pane)
    assert(pane == 1)
    return {next=function(_, callback) pending=callback end}
end
cx.hosts.list = function() return {{kind='local',panes={1}}, {kind='remote',name='Build',panes={2}}} end
Sidebar.refresh_project(cx,9,1,'history')
Sidebar.project.repo = {branch='main',ahead=2,behind=1}
assert(Sidebar.project_header(Sidebar.project).c[2].c[1].p.text == 'main ↑2 ↓1')
Sidebar.collapsed = true
assert(#Sidebar.project_header(Sidebar.project).c == 1)
Sidebar.collapsed = false
Sidebar.refresh_project(cx,9,2,'history')
pending({root='/stale'},nil,cx)
assert(Sidebar.project.host == 'Build' and Sidebar.project.root ~= '/stale' and #Sidebar.project_header(Sidebar.project).c == 1)
do
    local originalRoots = Sidebar.roots
    Sidebar.roots = {['/one']={path='/parent', expires=100}}
    local descriptor = {root='/one', branch='nested',ahead=0,behind=0}
    Sidebar.collapsed = true
    Sidebar.refresh_project(cx,9,1,'changes')
    local statusReply
    cx.git.status = function(_, repo)
        assert(repo == descriptor)
        return {next=function(_,callback) statusReply=callback end}
    end
    local function refresh()
        Changes.scan(cx,9,1,ignore)
        pending(descriptor,nil,cx)
        statusReply({staged={{path='nested',staged='added',staged_stat={9,2}}},unstaged={},conflicts={}},nil,cx)
    end
    refresh()
    assert(Changes.state.root == '/one' and Sidebar.project.root == '/one' and Sidebar.roots['/one'].path == '/one')
    assert(Sidebar.project.added == 9 and Sidebar.project.removed == 2)
    Changes.action(cx,1,{pane=9,act='diff-change-1'})
    local loading = #requests
    refresh()
    refresh()
    assert(#requests == loading)
    requests[loading].callback('nested patch',nil,cx)
    Changes.action(cx,1,{pane=9,act='copy-patch'})
    assert(copied == 'nested patch')
    refresh()
    assert(#requests == loading + 1)
    descriptor = {root='/parent',branch='outer',ahead=0,behind=0}
    refresh()
    requests[loading + 1].callback('stale patch',nil,cx)
    assert(Changes.state.root == '/parent' and not Changes.state.preview and Sidebar.project.root == '/parent')
    Sidebar.clear_project()
    Sidebar.roots, Sidebar.collapsed = originalRoots, false
end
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
assert(not read and not store['enabled:'])
commands['quick-add'](cx)
answer('  ',nil,cx)
assert(not read)
commands['quick-add'](cx)
answer('  check keyboard shortcuts  ',nil,cx)
read('existing note',nil,cx)
assert(appended[1] == Scratch.path('/one') and appended[2] == '\n- [ ] check keyboard shortcuts\n')
saved(true,nil,cx)
assert(not store['enabled:'])
focused, answer = 2, nil
commands['quick-add'](cx)
assert(not answer and errorText == 'Focus a local terminal in a project.')
focused = 1
local openedMode
Sidebar.refresh = function() openedMode = Sidebar.selected[1] end
for _, mode in {'history','todo','changes','servers','scratch','agents'} do
    commands[mode](cx)
    assert(store['enabled:'] and openedMode == mode and store['view:1'].mode == mode and Sidebar.selected[2] == 'servers')
end
do
    windowKey = '2'
    commands.servers(cx)
    assert(store['enabled:2'] and store['enabled:'])
    local closed = {}
    cx.canvas.list = function() return {
        {owner=OWNER,pane=41,about='OMP Sidebar for window 1'},
        {owner=OWNER,pane=42,about='OMP Sidebar for window 2'},
    } end
    cx.layout.close = function(_, id) closed[id]=true end
    commands.toggle(cx)
    assert(closed[42] and not closed[41] and not store['enabled:2'] and store['enabled:'])
    assert(widgets.toggle.render().title == 'Show OMP sidebar')
    windowKey = ''
    commands.history(cx)
    assert(widgets.toggle.render().title == 'Hide OMP sidebar' and not store['enabled:2'])
end
Sidebar.shown, Sidebar.work[1], focused = {tab=1,pane=9}, 1, 9
commands.history(cx)
assert(focused == 1)
local scripts = {{id='a',name='web',command='npm run web'}, {id='b',name='api',command='npm run api'}}
local data = {root='/repo',scripts=scripts,managed={},listeners={}}
Servers.state = {pane=9,target=1,data=data}
local runs, panes = {}, {}
cx.layout.new_tab = function()
    local id = 50 + #runs
    panes[id] = {at_prompt=true}
    return id
end
cx.session.pane = function(_, id) return panes[id] end
cx.run = function(_, id, text)
    table.insert(runs, text)
    panes[id] = {at_prompt=false, running={line=text:sub(1,-2)}}
end
local function serverAction(act) assert(Servers.action(cx,{pane=9,act=act})) end
do
    local one = {pid=123,port=3000,birth='start1',command='web'}
    local two = {pid=124,port=4000,birth='start2',command='api'}
    data.listeners = {one,two}
    local buttons = Servers.view(data).c[3].c[2].c
    local open, stop = buttons[1].p.actions.click, buttons[2].p.actions.click
    local url, stopped
    cx.open = function(_, value) url=value end
    local helper, encode = Sidebar.local_helper, tern.json.encode
    panes[1] = {cwd='/repo'}
    tern.json.encode = function(value) return value end
    Sidebar.local_helper = function(_, input) stopped=input; return true end
    data.listeners = {two,one}
    serverAction(open)
    serverAction(stop)
    assert(url == 'http://localhost:3000' and stopped.pid == 123 and stopped.birth == 'start1')
    url, stopped = nil, nil
    one.birth = 'start3'
    serverAction(open)
    serverAction(stop)
    assert(not url and not stopped)
    one.birth, data.root = 'start1','/other'
    serverAction(stop)
    assert(not stopped)
    data.root, data.listeners = '/repo', {}
    local now, clock, pendingScripts, view = tern.now, 0
    tern.now = function() return clock end
    local listeners = {one, two}
    Sidebar.local_helper = function(argv, _, done)
        if argv[4] == 'scripts' then
            assert(not pendingScripts)
            pendingScripts = done
        else
            done(cx, {root='/repo', listeners=listeners})
        end
        return true
    end
    local function poll()
        Servers.scan(cx, 9, 1, function(_, body) view = body end)
    end
    Sidebar.offset = Sidebar.PAGE
    poll()
    assert(Sidebar.offset == 0 and view.c[3].c[2].c[1].p.actions.click == open)
    pendingScripts(cx, {scripts=scripts, warning='Could not read: apps/broken/package.json'})
    pendingScripts = nil
    assert(table.find(view.c, 'web') and table.find(view.c, 'Could not read: apps/broken/package.json'))
    listeners = {two}
    poll()
    assert(not pendingScripts and table.find(view.c, 'api') and Servers.state.data.listeners[1] == two)
    clock = 31000
    poll()
    local stale = assert(pendingScripts)
    pendingScripts = nil
    Servers.invalidate_scripts()
    poll()
    pendingScripts(cx, {scripts={scripts[2]}})
    stale(cx, {scripts=scripts})
    assert(table.find(view.c, 'api') and not table.find(view.c, 'web'))
    Servers.state = {pane=9,target=1,data=data}
    Sidebar.local_helper, tern.json.encode, tern.now = helper, encode, now
end
serverAction('pin-b')
serverAction('include-a')
assert(#runs == 0 and Servers.view(data).c[6] == 'api')
data.root = '/another'
serverAction('start-workspace')
assert(#runs == 0)
data.root = '/repo'
serverAction('start-workspace')
serverAction('start-workspace')
assert(#runs == 1 and runs[1] == "cd '/repo' && npm run web\r")
serverAction('include-b')
serverAction('start-workspace')
assert(#runs == 2 and runs[2] == "cd '/repo' && npm run api\r")
data.scripts = {scripts[2]}
panes[50] = {at_prompt=true}
serverAction('start-workspace')
assert(#runs == 2)
panes[51] = {kind='terminal',at_prompt=true,draft='echo sensitive'}
events.focus({pane=51,tab=2}, cx)
serverAction('start-workspace')
assert(#runs == 3 and panes[51].draft == 'echo sensitive' and panes[52].running)
panes[52] = {kind='terminal',at_prompt=true,draft='echo sensitive'}
events.focus({pane=52,tab=2}, cx)
serverAction('restart-script-52')
assert(#runs == 4 and panes[52].draft == 'echo sensitive' and panes[53].running)
print('Window regression checks passed')
LUA
luau "$file"
