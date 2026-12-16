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
for name in sidebar agents todo scratch history review changes servers commands; do
    printf 'modules["./%s"] = (function()\n' "$name" >> "$file"
    cat "lib/$name.luau" >> "$file"
    printf 'end)()\nmodules["./lib/%s"] = modules["./%s"]\n' "$name" "$name" >> "$file"
done
cat window.luau >> "$file"
printf '\n' >> "$file"
cat >> "$file" <<'LUA'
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
do
    local data = {root='/one', scripts={}, managed={{pane=8,name='web',command='dev',status='running'}},
        listeners={{pid=5,port=3000,birth='a',command='node',omp=true},
                   {pid=6,port=4000,birth='b',command='node',pane=8}}}
    Servers.state = {pane=9,target=1,data=data}
    local rows = Servers.view(data).c
    assert(rows[3].c[2].p.text == 'OMP · node' and rows[4].c[2].p.text == 'Workspace · web')
    local panes = {[1]={kind='terminal',cwd='/one'},[9]={kind='plugin'}}
    local tab, op, reply, resolve = 2
    local preview = {
        session = {focused=function() return 1 end, pane=function(_, id) return panes[id] end,
            tab_of=function(_, id) return panes[id] and (panes[id].tab or tab) end},
        browser = {call=function(_, request)
            op = request
            return {next=function(_, callback) reply=callback end}
        end},
    }
    local project_root = Sidebar.project_root
    Sidebar.project_root = function(_, _, callback) resolve=callback end
    local function click(row, defer)
        op = nil
        assert(Servers.action(preview,{pane=9,act=rows[row].c[5].p.actions.click}))
        if not defer then resolve(preview, '/one') end
    end
    local function opened(id)
        assert(op.op == 'open' and op.owner == 1 and op.how == 'beside')
        panes[id] = {kind='browser',url=op.url..'/',tab=tab}
        reply({ok={block=id}},nil,preview)
    end
    click(3)
    assert(op.url == 'http://localhost:3000')
    opened(10)
    click(4)
    assert(op.op == 'goto' and op.block == 10 and op.url == 'http://localhost:4000')
    panes[10].url = op.url..'/my-page'
    reply({ok={}},nil,preview)
    click(3)
    opened(11)
    panes[11].tab = 3
    click(3)
    opened(12)
    Servers.pane_closed(12)
    click(3)
    assert(op.op == 'open')
    local stale = reply
    click(4)
    opened(13)
    panes[14] = {kind='browser',url='http://localhost:3000'}
    stale({ok={block=14}},nil,preview)
    click(3)
    assert(op.op == 'goto' and op.block == 13)
    click(4)
    opened(15)
    Servers.pane_closed(15)
    click(3, true)
    resolve(preview, '/other')
    assert(not op)
    click(3, true)
    tab = 3
    resolve(preview, '/one')
    assert(not op)
    Sidebar.project_root, Servers.state = project_root, nil
end
Servers.run_when_ready(cx, 1, {command='npm run dev'}, true)
assert(not sent and errorText == 'Server terminal is busy')
assert(Sidebar.local_cwd(cx, 1) == '/one' and not Sidebar.local_cwd(cx, 2) and not Sidebar.local_cwd(cx, 99))
assert(not Sidebar.local_host({kind='local', identity={hops={{method='local'}, {method='ssh'}}}}))
Sidebar.project_root(cx, 2, function(_, root, err) errorText = err; assert(not root) end)
assert(errorText == 'Focus a local terminal in a project.')
Scratch.close(cx, 9)
saved(false, 'disk full', cx)
assert(errorText == 'Could not save the scratch pad')
do
    local pane, inspect, close = cx.session.pane, cx.session.read, cx.layout.close
    local editor, dirty, closed = {kind='file',path=Scratch.path('/one'),floating=true}, true, false
    cx.session.pane = function() return editor end
    cx.session.read = function() return {kind='file',dirty=dirty} end
    cx.layout.close = function() closed=true end
    Scratch.close(cx,7)
    saved(true,nil,cx)
    assert(not closed)
    dirty = false
    Scratch.close(cx,7)
    editor.path = Scratch.path('/other')
    saved(true,nil,cx)
    assert(not closed)
    Scratch.close(cx,7)
    saved(true,nil,cx)
    assert(closed)
    cx.session.pane, cx.session.read, cx.layout.close = pane, inspect, close
end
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
do
    local nav = Sidebar.view('agents', ui.col({})).c[2]
    local ids = {}
    for _, group in nav.c do
        for _, button in group.c do
            local id = button.p.actions.click:sub(8)
            assert(commands[id] and button.p.on == (id == 'agents'))
            table.insert(ids, id)
        end
    end
    assert(table.concat(ids, ',') == 'agents,history,todo,changes,servers,scratch')
    assert(table.find(rows, 'Needs attention') < table.find(rows, 'Working'))
    assert(table.find(rows, 'Working') < table.find(rows, 'Idle'))
end
local found = false
for _, row in rows do
    if row == 'Current task' then found = true end
    if type(row) == 'table' and row.k == 'progress' then
        assert(row.p.value == 0.5 and row.p.label == '1/2')
    end
end
assert(found)
do
    local original = cx.session.surface
    local function field(role, props, children, kind)
        props.role = 'omp.tray.' .. role
        return node(kind or 'text',props,children)
    end
    local worker = field('card',{item='agent',status='running',ref='worker'},{
        field('head',{},{
            field('name',{spans={{t='Scout'},' A'}}),
            field('time',{age=3200},nil,'elapsed'),
        },'row'),
        field('doing',{text='Reading files'}),
    },'col')
    local job = field('card',{item='job',status='queued',ref='build'},{
        field('stage',{text='Waiting for runner'}),
        field('out',{text='private output'}),
    },'col')
    local cards = {worker,job,field('card',{item='done',status='done'}),field('peek',{text='not a card'})}
    local tray = node('col',{role='omp.tray'},cards)
    local reads = 0
    cx.session.surface = function(_, pane, opts)
        if pane ~= 12 then return nil end
        reads += 1
        return {main=node('col',{}, {surface.main,tray})}
    end
    local function visible()
        local values = {}
        local function visit(n)
            if type(n)=='string' then values[n]=true; return end
            if n.p and n.p.text then values[n.p.text]=true end
            if n.k=='elapsed' then values.age=n.p.age end
            for _,child in n.c or {} do visit(child) end
        end
        visit(Agents.view(cx))
        return values
    end
    local live = visible()
    assert(reads==1 and live['Current task'] and live['Scout A'] and live.age==3200 and live['Reading files'])
    assert(live['Job · queued'] and live.build and live['Waiting for runner'] and not live['private output'])
    worker.p.status,job.p.status='done','running'
    assert(not visible()['Scout A'] and visible()['Job · running'])
    job.p.status='stopped'
    assert(not visible().build)
    job.p.status='failed'
    assert(not visible().build)
    job.p.status='running'
    tray.p.quiet=true
    assert(not visible().build)
    tray.p.quiet=false
    for i=1,4 do table.insert(cards,field('card',{item='agent',status='running',ref='agent'..i})) end
    local bounded=visible()
    assert(bounded.agent3 and not bounded.agent4 and bounded['More work in OMP · Focus to view'])
    cx.session.surface = original
end
events.agent_state({pane=6}, cx)
assert(widgets.agents.render().text == '2 waiting')
Agents.next_waiting(cx); assert(focused == 6)
Agents.next_waiting(cx); assert(focused == 14)
Agents.next_waiting(cx); assert(focused == 6)
roster[1].state = 'idle'; roster[4].state = 'exited'
events.agent_finished({pane=6,result='exited'}, cx)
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
do
    local Review = modules['./review']
    local review = Review.project('/one')
    local pick, prompt = cx.pick, cx.prompt
    local answer, choice
    cx.pick = function(_, opts)
        return {next=function(_, cb) cb(opts.items[choice],nil,cx) end}
    end
    cx.prompt = function() return {next=function(_, cb) answer=cb end} end
    local function add(i, text)
        choice = i
        click('comment-patch-' .. Changes.state.preview.id)
        answer(text,nil,cx)
    end
    local function expand(i, text)
        click('diff-change-' .. i)
        requests[#requests].callback(text,nil,cx)
    end
    local diff = '--- a/file\n+++ b/file\n@@ -5,2 +7,2 @@\n context\n-before\n+after\n\\ No newline at end of file\n@@ -30 +42 @@\n-last\n+next'
    sent = nil
    expand(2,diff)
    local working = Changes.state.preview.id
    click('mark-patch-' .. working)
    add(2,'Explain deletion')
    expand(1,diff)
    click('mark-patch-' .. working)
    assert(review.marks['wsame.lua'] and not review.marks['ssame.lua'])
    add(5,'Check replacement')
    assert(review.comments[1].line == 'old 6' and review.comments[2].line == 'new 42')
    local function batch(mode)
        local n = #requests
        click(mode .. '-feedback-' .. review.version)
        for i = #requests,n+1,-1 do requests[i].callback(diff,nil,cx) end
    end
    surface.main.p.text = 'private draft'
    batch('send')
    assert(not sent and #review.comments == 2)
    surface.main.p.text = ''
    batch('draft')
    assert(sent[2]:find('Working tree · old 6: Explain deletion',1,true))
    assert(sent[2]:find('Staged · new 42: Check replacement',1,true) and sent[2]:sub(-1) ~= '\r')
    sent = nil
    add(3,'Staged only')
    click('send-feedback-' .. review.version)
    Agents.preferred[1] = 2
    requests[#requests].callback(diff,nil,cx)
    assert(not sent and #review.comments == 1)
    Agents.preferred[1] = 1
    batch('send')
    assert(sent[2]:sub(-1) == '\r' and sent[2]:find('Staged only',1,true))
    sent = nil
    expand(2,diff)
    add(3,'Check me')
    click('send-feedback-' .. review.version)
    requests[#requests].callback(diff .. ' changed',nil,cx)
    assert(not sent and review.comments[1].stale and not review.marks['wsame.lua'])
    click('remove-note-' .. review.version .. '-1')
    choice = 1
    click('comment-patch-' .. Changes.state.preview.id)
    expand(1,diff)
    answer('stale',nil,cx)
    assert(#review.comments == 0)
    cx.pick, cx.prompt = pick, prompt
end
Sidebar.selected[1] = 'todo'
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
Sidebar.selected[1] = 'history'
ui.md = function(text, opts) return node('md', {text=text, cwd=opts.cwd, run=opts.run}) end
do
    local rows = {{prompt='Show the file', reply='[Open](src/main.luau)\n```sh\npwd\n```'}}
    for _, agent in {a, b, {pane=a.pane, cwd=''}} do
        local reply
        History.times(cx, agent, rows, function(_, view) reply = view.c[3].c[1] end, false)
        assert(reply.k == 'md' and reply.p.cwd == (if agent.cwd == '' then nil else agent.cwd) and reply.p.run == false)
    end
end
tern.process = {run=function(_, _, callback)
    callback({status=0,stdout='/plugin-data/scratch\n'},cx)
end}
tern.fs = {exists=function() return true end}
cx.agents.transcript = function() return {{role='user',text='plan\nthis'}} end
local function action(message, name)
    for _, item in message.p.actions do
        if item.act:find('history-' .. name .. '-', 1, true) == 1 then return item.act end
    end
    error('Missing action: ' .. name)
end
local prompt = History.view(History.read(cx, a), a.cwd).c[2]
click(action(prompt, 'note'))
read('notes', nil, cx)
assert(appended[1] == Scratch.path('/one') and appended[2] == '\n\n> **You**\n> plan\n> this\n')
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
Sidebar.refresh = function(current) rendered = History.view(History.read(current,a), a.cwd).c end
do
    local helper, shown, pick, launch = Sidebar.local_helper, Sidebar.shown, cx.pick, cx.layout.new_tab
    local list, work = cx.agents.list, Sidebar.work[1]
    local reply, choose, opened
    Sidebar.shown, Sidebar.work[1] = {tab=1,pane=9}, 1
    Sidebar.local_helper = function(argv, _, callback)
        assert(argv[4] == '/one')
        reply = callback
        return true
    end
    cx.pick = function(_, opts)
        return {next=function(_, cb) choose=function() cb(opts.items[1],nil,cx) end end}
    end
    cx.layout.new_tab = function(_, spec) opened=spec; return 17 end
    local function select_session()
        click('history-sessions')
        reply(cx,{root='/one',items={{label='Saved',key='identity'}}})
        choose()
    end
    local result = {cwd='/one',command='omp --resume /local/one.jsonl'}
    select_session()
    Sidebar.revision += 1
    reply(cx,result)
    assert(not opened)
    select_session()
    focused = 9
    reply(cx,{pane=1})
    assert(not opened and focused == 1)
    cx.agents.list = function() return {} end
    select_session()
    reply(cx,result)
    assert(opened.cwd == '/one' and opened.command == result.command)
    opened, reply, Sidebar.work[1], focused = nil,nil,2,2
    click('history-sessions')
    assert(not reply and not opened)
    Sidebar.local_helper, Sidebar.shown, cx.pick, cx.layout.new_tab = helper, shown, pick, launch
    cx.agents.list, Sidebar.work[1], focused = list, work, 1
end
Sidebar.refresh(cx)
cx.prompt = function() return {next=function(_, cb) cb(' FIND.me ', nil, cx) end} end
click('history-search')
assert(#History.state.results == 2 and rendered[3].c[1]:find('Find.Me',1,true) and rendered[4].c[1] == 'find.me')
click(action(rendered[3], 'copy'))
assert(copied == long)
click(action(rendered[3], 'note'))
read('notes\n',nil,cx)
assert(appended[2]:find('> - [ ] Find.Me', 1, true))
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
History.view(History.read(cx, a), a.cwd)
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
assert(not History.state.query and not History.state.results and rendered[3].c[1].p.text == 'new reply')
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
do
    local session, layout, canvas, open, root = cx.session, cx.layout, cx.canvas, cx.docs.open, Sidebar.project_root
    local pane, preview, pending, closed, editing, parts
    cx.session = {
        tab_of=function() return 1 end, focused=function() return 1 end,
        pane=function(_, id) return if id == 1 then {kind='terminal',cwd='/one'} else pane end,
        panes=function() return {pane} end, read=function() return {kind='file',dirty=false} end,
    }
    cx.canvas = {set=function(_, _, change)
        local rows = change.view.c[4].c
        parts = rows[#rows].c
        preview = parts[1]
    end}
    cx.docs.open = function(_, path)
        assert(not pane and path == Scratch.path('/one'))
        pane = {pane=7,kind='file',path=path}
        return 7
    end
    cx.layout = {
        focus=function(_, id) editing=id end,
        float=function(_, id, target)
            assert(id == 7 and target == 1)
            pane.floating=true
            return true
        end,
        close=function(_, id) closed=id end,
    }
    Sidebar.project_root = function(_, _, cb) pending=cb end
    Sidebar.selected[1] = 'scratch'
    Scratch.show(cx,9,1,1,ignore)
    pending(cx,'/one')
    read('# Notes',nil,cx)
    assert(not pane and preview.k == 'md' and preview.p.text == '# Notes' and preview.p.run == false)
    local original = '```md\r\n- [ ] example\r\n```\r\n- [ ] café\r\n- [ ] café\r\n'
    local checked = '```md\r\n- [ ] example\r\n```\r\n- [ ] café\r\n- [x] café\r\n'
    local function previewText(text)
        Scratch.show(cx,9,1,1,ignore)
        pending(cx,'/one')
        read(text,nil,cx)
    end
    previewText(original)
    assert(parts[1].k == 'md' and parts[1].p.text:find('example') and #parts == 3)
    local toggled, finish
    cx.docs.edit = function(_, path, change)
        assert(path == Scratch.path('/one'))
        toggled = change
        return {next=function(_, callback) finish=callback end}
    end
    local action = parts[3].c[1].p.actions.click
    click(action)
    pending(cx,'/other')
    assert(not toggled)
    click(action)
    pending(cx,'/one')
    assert(toggled.find == original and toggled.replace == checked)
    finish({},nil,cx)
    saved(true,nil,cx)
    read(checked,nil,cx)
    assert(not parts[2].c[1].p.on and parts[3].c[1].p.on)
    local undo = parts[3].c[1].p.actions.click
    click(undo)
    pending(cx,'/one')
    assert(toggled.find == checked and toggled.replace == original)
    finish({},nil,cx)
    saved(true,nil,cx)
    read(original,nil,cx)
    toggled = nil
    click(action)
    local late = pending
    previewText('changed')
    late(cx,'/one')
    assert(not toggled)
    cx.docs.edit = nil
    local helper, oldAction, status = Sidebar.local_helper, cx.action
    local pins = 0
    cx.action = function(_, name) assert(name == 'files_pin'); pins += 1 end
    Sidebar.local_helper = function(_, _, done) status=done; return true end
    local following = {shown=true,pinned=false,pane=1,root='/one'}
    click('scratch-edit')
    status(cx,following)
    pending(cx,'/other')
    assert(not pane and pins == 0)
    click('scratch-edit')
    status(cx,following)
    pending(cx,'/one')
    assert(pane.floating and editing == 7 and pins == 1)
    Scratch.restore_files(cx,1)
    status(cx,{shown=true,pinned=true,pane=1,root='/one'})
    assert(pins == 2)
    click('scratch-edit')
    status(cx,{shown=true,pinned=true,pane=1,root='/custom'})
    pending(cx,'/one')
    assert(pins == 2)
    click('scratch-edit')
    status(cx,following)
    pending(cx,'/one')
    Scratch.restore_files(cx,1)
    status(cx,{shown=true,pinned=true,pane=1,root='/custom'})
    assert(pins == 3)
    Sidebar.local_helper, cx.action = helper, oldAction
    Scratch.show(cx,9,1,1,ignore)
    pending(cx,'/one')
    local full = string.rep('€',9000) .. '\n- old item\n'
    local stale = read
    Scratch.append(cx, '/one', 'new note')
    read(full,nil,cx)
    assert(appended[2] == '\nnew note\n')
    saved(true,nil,cx)
    full ..= appended[2]
    read(full,nil,cx)
    stale('older text',nil,cx)
    assert(utf8.len(preview.p.text) and #preview.p.text < #full and Scratch.by_tab[1].text == full)
    assert(preview.p.text:find('old item\n\nnew note\n',1,true))
    Scratch.show(cx,9,1,1,ignore)
    pending(cx,'/one')
    Scratch.leave(cx,1)
    read('late edit',nil,cx)
    assert(not closed and preview.p.text ~= 'late edit')
    saved(true,nil,cx)
    assert(closed == 7)
    cx.session, cx.layout, cx.canvas, cx.docs.open, Sidebar.project_root = session, layout, canvas, open, root
end
do
    local board, pick, open = cx.board, cx.pick, cx.docs.open
    local state = {root='/one', sidebar=9, text=''}
    Sidebar.selected[1], Scratch.by_tab[1] = 'scratch', state
    local list, choose, opened
    cx.board = {
        boards=function() return {next=function(_, callback) list=callback end} end,
        open=function(_, path) opened=path end,
    }
    cx.pick = function(_, opts)
        assert(#opts.items == 1)
        return {next=function(_, callback) choose=function() callback(opts.items[1],nil,cx) end end}
    end
    local boards = {{path='/one/TODO.md'}, {path='/one-other/TODO.md'}}
    click('scratch-boards')
    list({boards[2]},nil,cx)
    assert(not choose and errorText == 'No project boards found')
    click('scratch-boards')
    list(boards,nil,cx)
    Scratch.by_tab[1] = {root='/other', sidebar=9}
    choose()
    assert(not opened)
    Scratch.by_tab[1] = state
    click('scratch-boards')
    list(boards,nil,cx)
    choose()
    assert(opened == '/one/TODO.md')

    cx.docs.open = function(_, path) opened=path end
    click('scratch-show-archive')
    assert(opened == Scratch.path('/one', true))
    appended = nil
    click('scratch-import')
    read('source note',nil,cx)
    read('new private typing',nil,cx)
    assert(not appended)
    click('scratch-import')
    read('source note',nil,cx)
    read('',nil,cx)
    assert(appended[1] == Scratch.path('/one') and appended[2] == 'source note')
    saved(true,nil,cx)
    cx.board, cx.pick, cx.docs.open = board, pick, open
    Sidebar.selected[1], Scratch.by_tab[1] = 'history', nil
end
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
    do
        local original, reply = Sidebar.local_helper
        Sidebar.local_helper = function(argv, _, done)
            assert(argv[2] == 'repo_context.py' and argv[3] == '/one')
            reply = done
            return true
        end
        local function toggle()
            assert(Changes.action(cx,1,{pane=9,act='repo-context'}))
        end
        local result = {pr='PR #17 · Open', total=1, trees={{current=true,name='nested',path='/one'}}}
        toggle()
        refresh()
        reply(cx,result)
        pending(descriptor,nil,cx)
        assert(Changes.state.context.panel.c[1] == result.pr)
        toggle()
        toggle()
        reply(cx,result)
        local late = pending
        descriptor = {root='/one',branch='other',ahead=0,behind=0}
        refresh()
        late({root='/one',branch='nested'},nil,cx)
        assert(not Changes.state.context)
        Sidebar.local_helper = original
    end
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
    local helper, redraw = Sidebar.local_helper, Sidebar.refresh
    local captures = {}
    Sidebar.local_helper = function(argv, _, done)
        table.insert(captures, done)
        return true
    end
    local function start(pane, old)
        events.agent_state({pane=pane,old=old or 'idle',new='working'},cx)
    end
    start(2)
    assert(#captures == 0) -- remote
    start(1)
    start(1,'waiting_input')
    assert(#captures == 1)
    start(1)
    captures[2](cx,{root='/one',files={both='old',existing='unchanged'}})
    captures[1](cx,{root='/one',files={}})
    refresh()
    assert(not Changes.state.baseline) -- different repository
    descriptor.root = '/one'
    local current = {staged={{path='both',staged='modified'}}, conflicts={}, unstaged={
        {path='existing',unstaged='modified'}, {path='both',unstaged='modified'}, {path='new',unstaged='untracked'}}}
    Sidebar.refresh = function()
        Changes.scan(cx,9,1,ignore,a)
        pending(descriptor,nil,cx)
        statusReply(current,nil,cx)
    end
    Sidebar.refresh()
    local function filter(id)
        assert(Changes.action(cx,1,{pane=9,act='baseline-' .. id}))
    end
    assert(#Changes.state.rows == 4)
    filter('before')
    assert(#Changes.state.rows == 3 and Changes.state.rows[2].path == 'existing')
    filter('since')
    captures[3](cx,{root='/one',files={both='edited',existing='unchanged',new='added'}})
    local visible = Changes.state.rows
    assert(#visible == 3 and visible[1].staged and visible[2].path == 'both' and visible[3].path == 'new')
    Sidebar.refresh()
    filter('all')
    captures[4](cx,{root='/one',files={}})
    assert(#Changes.state.rows == 4)
    filter('since')
    captures[5](cx,nil)
    assert(#Changes.state.rows == 4 and Changes.state.baseline.filter == 'all' and toast == 'error')
    start(1)
    captures[6](cx,{root='/one',files={}})
    Sidebar.refresh()
    filter('since')
    assert(#captures == 6 and #Changes.state.rows == 4)
    Changes.forget(1)
    Sidebar.refresh()
    assert(not Changes.state.baseline)
    Sidebar.local_helper, Sidebar.refresh = helper, redraw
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
assert(appended[1] == Scratch.path('/one') and appended[2] == '\n\ncheck keyboard shortcuts\n')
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
    local list = cx.agents.list
    local worker = {pane=2, state='idle', cwd='/work/app', last_message='first reply'}
    cx.agents.list = function() return {worker} end
    local function inbox_widget_click(row, act)
        assert(events.widget_action({widget='inbox', row=row, act=act}, cx))
    end
    commands.inbox(cx)
    assert(openedMode == 'agents' and Agents.inbox and Agents.unread == 0)
    events.agent_finished({pane=2,result='done'}, cx)
    local first = Agents.view(cx).c
    assert(table.find(first, 'first reply') and widgets.agents.render().text == '1 unread')
    local card = widgets.inbox.render().card
    local first_id = card[1].id
    assert(card[2].text == 'first reply')
    worker.last_message, worker.state = 'second reply', 'waiting_input'
    events.agent_finished({pane=2,result='failed'}, cx)
    assert(widgets.agents.render().command == 'plugin.omp-sidebar.next-waiting')
    local both = Agents.view(cx).c
    assert(table.find(both,'second reply') < table.find(both,'first reply'))
    assert(both[3].c[1] == 'New · Failed')
    local jump = both[5].c[1].p.actions.click
    local second_id = widgets.inbox.render().card[1].id
    inbox_widget_click(first_id, 'read')
    assert(widgets.inbox.render().text == '1 unread' and table.find(Agents.view(cx).c, 'first reply'))
    inbox_widget_click(first_id, 'dismiss')
    inbox_widget_click(first_id, 'dismiss')
    assert(not table.find(Agents.view(cx).c, 'first reply') and Agents.unread == 1)
    worker.state = 'exited'
    events.pane_closed({pane=2}, cx)
    assert(widgets.inbox.render().card[1].actions[1].id == 'read')
    inbox_widget_click(second_id, 'focus')
    assert(focused == 1 and widgets.agents.render().command == 'plugin.omp-sidebar.inbox')
    worker.state = 'idle'
    click(jump)
    assert(focused == 2 and Agents.unread == 0)
    events.agent_finished({pane=2,result='done'}, cx)
    assert(Agents.unread == 0)
    focused = 1
    local long_reply = string.rep('é', 120)
    for i=1,21 do
        worker.last_message = if i == 21 then long_reply else 'completion ' .. i
        events.agent_finished({pane=2,result='done'}, cx)
    end
    local recent = Agents.view(cx).c
    assert(Agents.unread == 20 and not table.find(recent,'completion 1') and table.find(recent,'completion 2'))
    card = widgets.inbox.render().card
    assert(#card == 7 and card[4].text == 'completion 20' and card[6].text == 'completion 19')
    assert(#card[2].text <= 200 and utf8.len(card[2].text))
    click('inbox-toggle')
    assert(not Agents.inbox)
    inbox_widget_click(card[7].id, 'open')
    assert(Agents.inbox and openedMode == 'agents')
    local oldPick, oldSettings = cx.pick, cx.settings
    local notice, options, choose
    local native, cleared = {}, 0
    cx.settings = {get=function(_, key) return native[key] end}
    cx.notify = function(_, opts)
        assert(not notice and opts.pane == 2 and opts.body == 'Pane 2')
        notice = opts
        return true
    end
    cx.remove_notification = function(_, id) assert(notice.id == id); notice = nil end
    cx.session.clear_alert = function(_, pane)
        assert(pane == 2 and focused == 1)
        cleared += 1
        return true
    end
    cx.pick = function(_, opts)
        options = opts.items
        return {next=function(_, fn) choose = fn end}
    end
    local function finish(result)
        events.agent_finished({pane=2,result=result}, cx)
        return widgets.inbox.render().card[1].id
    end
    local function state(new)
        local old = worker.state
        worker.state = new
        events.agent_state({pane=2,old=old,new=new}, cx)
    end
    local old = finish('done')
    assert(not notice)
    local failed = finish('failed')
    assert(notice.title == 'Agent failed')
    local stale = notice.id
    inbox_widget_click(old, 'dismiss')
    assert(cleared == 0 and notice.id == stale)
    click('inbox-read-' .. failed)
    assert(cleared == 1 and not notice)
    state('waiting_input')
    assert(notice.title == 'Agent needs input')
    state('idle')
    assert(not notice)
    native['agents.notify_needs_attention'] = true
    state('waiting_input')
    assert(not notice)
    state('idle')
    commands.notifications(cx)
    assert(options[1].current)
    choose(options[2], nil, cx)
    local done = finish('done')
    assert(notice.title == 'Agent finished')
    local beforeClick = Agents.unread
    events.notification_action({id=stale,pane=2}, cx)
    assert(notice and Agents.unread == beforeClick)
    events.notification_action({id=notice.id,pane=2}, cx)
    assert(not notice and Agents.unread == beforeClick - 1)
    done = finish('done')
    state('waiting_input')
    state('idle')
    inbox_widget_click(done, 'read')
    assert(not notice and cleared == 1)
    native['agents.notify_turn_finished'] = true
    inbox_widget_click(finish('failed'), 'dismiss')
    assert(not notice and cleared == 2)
    native['agents.notify_turn_finished'] = false
    finish('failed')
    commands.notifications(cx)
    choose(options[3], nil, cx)
    finish('failed')
    assert(not notice)
    cx.notify, cx.remove_notification, cx.session.clear_alert = nil, nil, nil
    cx.pick, cx.settings, cx.agents.list = oldPick, oldSettings, list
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
click('select-scratch')
assert(focused == 1)
do
    local pane = cx.session.pane
    Scratch.by_tab[1] = {sidebar=9,root='/one',editor=8}
    cx.session.pane = function(_, id)
        if id == 9 then return {kind='plugin',cwd='/old'} end
        if id == 8 then return {kind='file',floating=true,path=Scratch.path('/one')} end
        return pane(cx.session,id)
    end
    focused = 9
    events.focus({pane=9,tab=1}, cx)
    assert(focused == 1)
    focused = 8
    events.focus({pane=9,tab=1}, cx)
    assert(focused == 8)
    Scratch.by_tab[1].editor = nil -- Reload lost ownership of the still-open float.
    commands.scratch(cx)
    assert(focused == 1)
    cx.session.pane, Scratch.by_tab[1] = pane, nil
end
focused = 9
commands.history(cx)
assert(focused == 1)
do
    local list, transcript, prompt, tab_of = cx.agents.list, cx.agents.transcript, cx.prompt, cx.session.tab_of
    local roots, oldScratch = Sidebar.roots, Scratch.by_tab[1]
    Sidebar.roots = {['/one']={path='/one',expires=100}}
    Sidebar.selected[1], Agents.preferred[1] = 'todo', nil
    local turns = {{role='user',text='old'}, {role='assistant',text='finished'},
        {role='user',text='new\nprompt'}, {role='assistant',text='streaming'}}
    cx.agents.list = function() return {a} end
    cx.agents.transcript = function(_, pane) assert(pane == 1); return turns end
    a.state = 'working'
    commands['copy-last-reply'](cx)
    assert(copied == 'finished' and Sidebar.selected[1] == 'todo')
    local editor = surface.main.c[1].p
    a.state, sent, editor.text = 'idle', nil, 'existing'
    commands['reuse-last-prompt'](cx)
    assert(not sent and errorText == "OMP's prompt has a draft")
    editor.text = ''
    commands['reuse-last-prompt'](cx)
    assert(sent[1] == 1 and sent[2] == '\27[200~new\nprompt\27[201~')
    cx.prompt = function() return {next=function(_, cb) cb('finished', nil, cx) end} end
    commands['search-history'](cx)
    assert(openedMode == 'history' and History.state.results[1].text == 'finished')
    local scratch = {sidebar=9,root='/one',text='- [x] done\n```\n- [ ] example\n```\n- [ ] next task'}
    Scratch.by_tab[1] = scratch
    sent = nil
    commands['run-next'](cx)
    assert(not sent and toast == 'info')
    Sidebar.selected[1] = 'scratch'
    commands['run-next'](cx)
    read(scratch.text,nil,cx)
    assert(sent[1] == 1 and sent[2] == '\27[200~next task\27[201~\r')
    sent, Sidebar.selected[1] = nil, 'changes'
    local row = {path='test.lua',staged=false}
    Changes.state = {pane=9,root='/one',preview={row=row,patch='diff',version={row=row,digest=tern.sha256('diff')}}}
    commands['review-diff'](cx)
    assert(sent[1] == 1 and sent[2]:find('test.lua',1,true))
    sent, Changes.state.preview.loading = nil, true
    commands['review-diff'](cx)
    assert(not sent and toast == 'info')
    Sidebar.selected[1] = 'servers'
    Servers.state = {pane=9,target=1,data={root='/other',scripts={{id='a',name='web',command='web'}}}}
    errorText = nil
    commands['start-workspace'](cx)
    assert(errorText and not sent)
    Sidebar.selected[1], copied = 'scratch', nil
    Sidebar.roots['/one'], pending = nil, nil
    commands['run-next'](cx)
    scratch.text = '- [ ] changed during lookup'
    pending({root='/one'},nil,cx)
    assert(not sent and toast == 'info')
    focused = 2 -- Stay in the original tab when the agent moves.
    cx.session.tab_of = function(_, pane) return if pane == 1 then 2 else 1 end
    commands['copy-last-reply'](cx)
    commands['run-next'](cx)
    assert(not copied and not sent)
    focused = 1
    cx.agents.list, cx.agents.transcript, cx.prompt, cx.session.tab_of = list, transcript, prompt, tab_of
    Sidebar.roots, Scratch.by_tab[1], Sidebar.selected[1], Changes.state = roots, oldScratch, 'history', nil
end
local scripts = {{id='a',path='.',name='web',command='npm run web'}, {id='b',path='.',name='api',command='npm run api'}}
Sidebar.selected[1], Sidebar.roots['/repo'] = 'servers', {path='/repo',expires=100}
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
local function serverButton(view, act)
    for _, row in view.c do
        if type(row) ~= 'table' then continue end
        for _, item in row.c or {row} do
            if type(item) == 'table' and item.p and item.p.actions and item.p.actions.click == act then
                return item.p, row
            end
        end
    end
end
do
    local one = {pid=123,port=3000,birth='start1',command='web'}
    local two = {pid=124,port=4000,birth='start2',command='api'}
    data.listeners = {one,two}
    local buttons = Servers.view(data).c[3].c
    local open, stop = buttons[3].p.actions.click, buttons[4].p.actions.click
    assert(buttons[4].p.aria:find('3000') and buttons[4].p.title:find('web'))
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
    assert(Sidebar.offset == 0 and serverButton(view, open))
    pendingScripts(cx, {scripts=scripts, warning='Could not read: apps/broken/package.json'})
    pendingScripts = nil
    assert(serverButton(view, 'start-a') and table.find(view.c, 'Could not read: apps/broken/package.json'))
    listeners = {two}
    poll()
    assert(not pendingScripts and serverButton(view, 'start-b') and Servers.state.data.listeners[1] == two)
    clock = 31000
    poll()
    local stale = assert(pendingScripts)
    pendingScripts = nil
    Servers.invalidate_scripts()
    poll()
    pendingScripts(cx, {scripts={scripts[2]}})
    stale(cx, {scripts=scripts})
    assert(serverButton(view, 'start-b') and not serverButton(view, 'start-a'))
    Servers.state = {pane=9,target=1,data=data}
    Sidebar.local_helper, tern.json.encode, tern.now = helper, encode, now
end
do
    local children = {{id='c',path='apps/web',name='apps/web · test.*',command='cd ./apps/web && npm run test.*'},
        {id='d',path='apps/web',name='apps/web · testX',command='cd ./apps/web && npm run testX'}}
    data.scripts = {scripts[1], children[1], scripts[2], children[2]}
    local view = Servers.view(data)
    local start, row = serverButton(view, 'start-c')
    assert(start.aria:find('apps/web') and row.c[1].p.text == 'test.*' and row.c[1].p.title == children[1].command)
    assert(not serverButton(view, 'include-c') and serverButton(view, 'package-c'))
    serverAction('package-c')
    view = Servers.view(data)
    assert(not serverButton(view, 'start-c') and not serverButton(view, 'start-d') and serverButton(view, 'start-a'))
    local prompt
    cx.prompt = function() return {next=function(_, cb) prompt=cb end} end
    serverAction('servers-search')
    prompt(' TEST.* ', nil, cx)
    view = Servers.view(data)
    assert(serverButton(view, 'start-c') and not serverButton(view, 'start-d') and not serverButton(view, 'start-a'))
    serverAction('servers-search')
    prompt(nil, nil, cx)
    assert(not serverButton(Servers.view(data), 'start-a'))
    serverAction('servers-clear')
    serverAction('pin-b')
    view = Servers.view(data)
    local _, pinned = serverButton(view, 'start-b')
    assert(view.c[table.find(view.c, pinned)-1] == 'Favorites' and serverButton(view, 'start-d'))
    serverAction('servers-edit')
    serverAction('include-a')
    assert(serverButton(Servers.view(data), 'include-a').on and not serverButton(Servers.view(data), 'start-a'))
    serverAction('servers-edit')
    serverAction('servers-search')
    prompt('apps/web', nil, cx)
    view = Servers.view(data)
    assert(not serverButton(view, 'start-a') and table.find(view.c, 'web') and not table.find(view.c, 'Favorites'))
    serverAction('servers-clear')
    data.scripts = scripts
    Servers.view(data)
end
assert(#runs == 0)
data.root = '/another'
serverAction('start-workspace')
assert(#runs == 0)
data.root = '/repo'
Servers.start_workspace(cx, 10)
assert(#runs == 0)
commands['start-workspace'](cx)
assert(#runs == 1 and runs[1] == "cd '/repo' && npm run web\r")
serverAction('start-workspace')
assert(#runs == 1)
do
    local prefs = store['server-preset:' .. tern.sha256('/repo')]
    prefs.include.b = true
    serverAction('start-workspace')
    assert(#runs == 1 and table.find(Servers.view(data).c, 'web, api'))
    prefs.include.b = nil
    local pane = {pane=50, name='web', command=runs[1]:sub(1,-2), status='running', busy=true, output_shown=false}
    data.managed = {pane}
    local view = Servers.view(data)
    assert(not serverButton(view, 'start-a') and serverButton(view, 'logs-50').aria:find('web'))
    assert(serverButton(view, 'show-output-50').title:find('web') and serverButton(view, 'restart-script-50').aria:find('web'))
    local readPane = cx.session.read
    cx.session.read = function(_, id) assert(id == 50); return 'recent output' end
    serverAction('logs-50')
    assert(table.find(Servers.view(data).c, 'recent output'))
    pane.output_shown = true
    serverAction('logs-50')
    view = Servers.view(data)
    assert(not table.find(view.c, 'recent output') and serverButton(view, 'hide-output-50').aria:find('web'))
    local session, layout, work = cx.session, cx.layout, Sidebar.work[1]
    local serverTab = 1
    Sidebar.work[1] = 50
    cx.session = {
        pane = session.pane,
        tab_of = function(_, id) return if id == 50 then serverTab else 1 end,
        panes = function() return {{pane=1, tab=1, kind='terminal', cwd='/repo'}} end,
    }
    cx.layout = {
        move_to_new_tab = function(_, id, _, reveal)
            assert(id == 50 and serverTab == 1 and not reveal.focus)
            serverTab = 3
            return serverTab
        end,
        move = function(_, id, target, dir, reveal)
            assert(id == 50 and serverTab == 3 and target == 1 and dir == 'down' and reveal.focus)
            serverTab = 1
            return true
        end,
        resize = ignore,
    }
    serverAction('hide-output-50')
    assert(serverTab == 3 and Sidebar.work[1] == 1)
    serverAction('hide-output-50') -- stale click after the split disappeared
    serverAction('show-output-50')
    assert(serverTab == 1 and panes[50].running and #runs == 1)
    cx.session, cx.layout, Sidebar.work[1] = session, layout, work
    cx.session.read, data.managed = readPane, {}
end
serverAction('servers-edit')
serverAction('include-b')
serverAction('servers-edit')
assert(table.find(Servers.view(data).c, 'web, api'))
serverAction('start-workspace')
assert(#runs == 2 and runs[2] == "cd '/repo' && npm run api\r")
data.scripts = {scripts[2]}
Servers.view(data)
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
do
    local prefs = store['server-preset:' .. tern.sha256('/repo')]
    data.scripts = {}
    for i = 1, Sidebar.PAGE + 1 do
        local id = string.format('%x', i + 100)
        table.insert(data.scripts, {id=id, path='tools', name='tools · task' .. i, command='cd ./tools && npm run task' .. i})
        prefs.include[id] = true
    end
    local view = Servers.view(data)
    assert(serverButton(view, 'servers-review') and not serverButton(view, 'start-workspace'))
    Servers.start_workspace(cx, 9)
    view = Servers.view(data)
    assert(#runs == 4 and not serverButton(view, 'start-workspace') and serverButton(view, 'page-next'))
    Servers.start_workspace(cx, 9)
    assert(#runs == 4)
    Sidebar.offset = Sidebar.PAGE
    view = Servers.view(data)
    assert(serverButton(view, 'start-workspace') and view.c[3]:find('npm run task' .. (Sidebar.PAGE+1),1,true))
    data.scripts[1] = {id='fff', path='tools', name='tools · other', command='cd ./tools && npm run other'}
    prefs.include.fff = true
    view = Servers.view(data)
    assert(Sidebar.offset == 0 and not serverButton(view, 'start-workspace') and view.c[3]:find('npm run other',1,true))
    serverAction('servers-review')
    Sidebar.offset = Sidebar.PAGE
    assert(serverButton(Servers.view(data), 'start-' .. data.scripts[Sidebar.PAGE+1].id))
    serverAction('package-' .. data.scripts[1].id)
    assert(Sidebar.offset == 0 and not serverButton(Servers.view(data), 'page-next'))
end
print('Window regression checks passed')
LUA
luau "$file"
