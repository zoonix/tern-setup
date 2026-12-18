#!/bin/sh
# Exercise the plugin's private functions in one Luau chunk without touching a live window.
set -eu
file=$(mktemp)
trap 'rm -f "$file"' EXIT
cat > "$file" <<'LUA'
local events, store, timers, widgets, commands = {}, {}, {}, {}, {}

local function ignore() end
local function foreignCanvas() return {{owner='omp-sidebar',pane=9,about='OMP Sidebar for window 2'}} end

-- The standalone interpreter has no JSON module. Compare nested inputs by value.
local function encodeInputs(value)
    if type(value) ~= 'table' then return string.format('%q',tostring(value)) end
    local parts = {}
    for key, item in value do table.insert(parts, tostring(key)..'='..encodeInputs(item)) end
    table.sort(parts)
    return '{'..table.concat(parts,',')..'}'
end

local function node(k, p, c) return { k = k, p = p, c = c } end
local ui = { node = node, col = function(c) return node('col', nil, c) end,
    card = function(head, children, props) props.head = head; return node('card', props, children) end,
    row = function(c) return node('row', nil, c) end, text = tostring, rule = tostring,
    button = function(label, p) return node('button', p) end, badge = tostring, span = tostring,
    progress = function(value, label) return node('progress', {value=value, label=label}) end }
local tern = { ui = ui, plugin = { id='omp-sidebar', data = '/plugin-data' }, json = {encode=tostring},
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
for name in sidebar projects motion agents cache usage todo scratch review_selection handoff checkpoints history review changes runs servers commands; do
    printf 'modules["./%s"] = (function()\n' "$name" >> "$file"
    cat "lib/$name.luau" >> "$file"
    printf 'end)()\nmodules["./lib/%s"] = modules["./%s"]\n' "$name" "$name" >> "$file"
done
cat >> "$file" <<'LUA'
do
    local on = tern.on
    tern.on = function(name, handler)
        if name == 'notification_action' then error('tern.on: unknown window event `notification_action`') end
        on(name, handler)
    end
    local legacy = (function()
LUA
cat lib/agents.luau >> "$file"
cat >> "$file" <<'LUA'
    end)()
    local notice
    legacy.notifications({toast=function(_, _, text) notice=text end})
    assert(notice:find('0.9.58', 1, true))
    tern.on = on
end
LUA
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
local _, changes = Changes.view('/one',status)
assert(#changes == Sidebar.PAGE and changes[1].path == 'index' and changes[1].staged)
Sidebar.offset = Sidebar.PAGE
_, changes = Changes.view('/one',status)
assert(changes[1].path == 'file' .. Sidebar.PAGE and #changes == Sidebar.PAGE)
local shrunk = {conflicts={},staged={},unstaged={table.unpack(files,1,Sidebar.PAGE)}}
_, changes = Changes.view('/one',shrunk)
assert(Sidebar.offset == 0 and #changes == Sidebar.PAGE and changes[1].path == 'file1')
Sidebar.offset = Sidebar.PAGE
local todoRows = Todo.view({pane=1}, {{items={{text='Last remaining task',status='active'}}}}).c
assert(Sidebar.offset == 0 and table.find(todoRows,'0 done · 1 open'))
local a, b = { pane = 1, command = 'omp', cwd = '/one' }, { pane = 2, command = 'omp', cwd = '/two' }
local sent, errorText, surface, saved, read, appended, toast
local windowKey = ''
local function localCanvas()
    return {{owner=OWNER,pane=9,about='OMP Sidebar for window 1'}}
end
local cx
cx = {
    window_key = function() return windowKey end,
    agents = { list = function() return {a,b} end, transcript = function() return {} end },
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
    canvas = {list=localCanvas, set = ignore}, layout = {close = function() error('closed after failed save') end},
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
    local data = {root='/one', scripts={}, managed={{pane=8,name='web',command='dev',status='running',started=true}},
        listeners={{pid=5,port=3000,address='0.0.0.0',birth='a',command='node',omp=true},
                   {pid=6,port=4000,address='[::]',birth='b',command='node',pane=8}}}
    Servers.state = {pane=9,target=1,data=data}
    local rows = Servers.view(data).c
    assert(rows[3].p.head == ':3000 · OMP · node' and rows[4].p.head == ':4000 · Workspace · web')
    assert(rows[4].c[2].c[2].p.actions.click == 'show-output-8' and not table.find(rows, 'Server terminals'))
    local previews = {rows[3].c[1].c[2], rows[4].c[1].c[2]}
    local paint, painted, closed = Sidebar.paint
    Sidebar.paint = function(_, _, _, body) painted = body end
    local panes = {[1]={kind='terminal',cwd='/one'},[9]={kind='plugin'}}
    local tab, op, reply, resolve = 2
    local preview = {
        canvas=cx.canvas, window_key=cx.window_key, hosts=cx.hosts,
        layout = {close=function(_, id) closed=id; panes[id]=nil end},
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
        assert(Servers.action(preview,{pane=9,act=previews[row].p.actions.click}))
        if not defer then resolve(preview, '/one') end
    end
    local function opened(id)
        assert(op.op == 'open' and op.owner == 1 and op.how == 'beside')
        panes[id] = {kind='browser',url=op.url..'/',tab=tab}
        reply({ok={block=id}},nil,preview)
    end
    local function rescan()
        local helper = Sidebar.local_helper
        Sidebar.local_helper = function(argv, _, done)
            done(preview, if argv[4] == 'scan' then {root='/one',listeners=data.listeners} else {scripts={}})
            return true
        end
        Servers.scan(preview,9,1,function(_, body) painted=body end)
        Sidebar.local_helper = helper
    end
    click(1)
    assert(op.url == 'http://127.0.0.1:3000')
    rescan()
    opened(10)
    local function closePreview()
        local act, value = painted.c[3].c[1].c[2].p.actions.click:match('^(close%-preview%-%d+)=(.+)$')
        assert(act and Servers.action(preview,{pane=9,act=act,value=value}))
    end
    closePreview()
    assert(closed == 10 and painted.c[3].c[1].c[2].p.actions.click == previews[1].p.actions.click)
    click(1)
    opened(16)
    panes[16].url = op.url..'/other'
    closePreview()
    assert(closed == 10 and panes[16])
    click(1)
    opened(10)
    click(2)
    assert(op.op == 'goto' and op.block == 10 and op.url == 'http://[::1]:4000')
    panes[10].url = op.url..'/'
    rescan()
    reply({ok={}},nil,preview)
    assert(painted.c[4].c[1].c[2].p.actions.click:match('^close%-preview%-10='))
    click(1)
    assert(op.op == 'goto' and op.block == 10)
    panes[10].url = op.url..'/my-page'
    reply({ok={}},nil,preview)
    click(1)
    opened(11)
    panes[11].tab = 3
    click(1)
    opened(12)
    Servers.pane_closed(12)
    click(1)
    assert(op.op == 'open')
    local stale = reply
    click(2)
    opened(13)
    panes[14] = {kind='browser',url='http://127.0.0.1:3000'}
    stale({ok={block=14}},nil,preview)
    click(1)
    assert(op.op == 'goto' and op.block == 13)
    click(2)
    opened(15)
    Servers.pane_closed(15)
    local before = painted
    click(1)
    Servers.state.target = 2
    opened(17)
    Servers.state.target = 1
    click(1)
    Servers.state.data.root = '/other'
    opened(18)
    assert(painted == before)
    Servers.state.data.root = '/one'
    click(1, true)
    resolve(preview, '/other')
    assert(not op)
    click(1, true)
    tab = 3
    resolve(preview, '/one')
    assert(not op)
    Sidebar.project_root, Servers.state, Sidebar.paint = project_root, nil, paint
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
cx.session.tabs = function() return {{id=1}} end
for _, agent in roster do agent.cwd = '/work/project' end
surface.main = {k='checklist',p={phases={{items={{text='Finished',status='done'}, {text='Current task',status='active'}}}}}}
Sidebar.offset = Sidebar.PAGE
local rows = Agents.view(cx).c
local function groupAt(view, key)
    for i, child in view do
        if type(child)=='table' and child.p and child.p.actions and child.p.actions.click=='roster-group-'..key then return i end
    end
end
do
    local tab_of, tabs = cx.session.tab_of, cx.session.tabs
    cx.session.tabs = function() return {{id=1,name='API'}, {id=2,name='  ',title='Auto'}} end
    cx.session.tab_of = function(_, pane)
        if pane == 4 then return nil end
        return if pane == 12 then 2 else 1
    end
    local function labels()
        local result = {}
        local function visit(n)
            if type(n) ~= 'table' then return end
            if n.c and n.c[2] and type(n.c[2]) == 'table' and n.c[2].p and n.c[2].p.role == 'omp-monitor-id' then
                result[n.c[1].p.actions.click] = n.c[2].p.text
            end
            for _, child in n.c or {} do visit(child) end
        end
        visit(Agents.view(cx))
        return result
    end
    local names = labels()
    assert(names['agent-focus-6']=='API 1' and names['agent-focus-14']=='API 2')
    roster[4].model = 'demo-model'
    local view = Agents.view(cx).c
    local card = view[groupAt(view,'waiting_input') + 1].c[1]
    assert(card.c[#card.c].p.aria:find('Respond',1,true))
    assert(card.c[1].p.text == 'API 1' and card.c[1].p.title:find('demo-model · pane 6',1,true))
    assert(card.c[#card.c].p.actions.click == 'agent-focus-6')
    roster[4].model = nil
    assert(names['agent-focus-4']=='project 1' and names['agent-focus-12']=='project 2')
    roster[4].state = 'idle'
    assert(labels()['agent-focus-14']=='API 2')
    roster[4].state = 'waiting_input'
    cx.session.tab_of, cx.session.tabs = tab_of, tabs
end
do
    local nav = Sidebar.view('agents', ui.col({})).c[2]
    local ids = {}
    for _, button in nav.c do
        local id = button.p.actions.click:sub(8)
        assert(commands[id] and button.p.on == (id == 'agents'))
        table.insert(ids, id)
    end
    assert(table.concat(ids, ',') == 'agents,history,todo,changes,servers,scratch')
    assert(groupAt(rows,'waiting_input') < groupAt(rows,'working'))
    assert(groupAt(rows,'working') < groupAt(rows,'idle'))
end
assert(table.find(rows[groupAt(rows,'working')+1].c,'Current task') and encodeInputs(rows):find('omp-monitor-wave',1,true))
Agents.monitor_collapsed = true
do
    local compact = Agents.view(cx).c
    local card = compact[groupAt(compact,'working')+1].c
    local progress = card[table.find(card,'Current task') + 1]
    assert(progress.k == 'progress' and progress.p.value == 0.5 and card[2].p.text:find('1/2 tasks'))
    assert(encodeInputs(compact):find('2 WAIT',1,true))
end
Agents.monitor_collapsed = false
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
    local refresh = Sidebar.refresh
    Sidebar.refresh = ignore
    local summary = visible()
    assert(reads==1 and summary['Current task'] and not summary['Scout A'] and not summary['private output'])
    Agents.roster_action(cx,'roster-activity-12')
    local live = visible()
    assert(live['Scout A'] and live.age==3200 and live['Reading files'])
    worker.p.hidden=true
    assert(not visible()['Scout A'] and visible().build)
    worker.p.hidden=nil
    local function unit(pane)
        for _, row in Agents.view(cx).c do
            if type(row) ~= 'table' or not row.p or row.p.role ~= 'omp-monitor' then continue end
            for _, bot in row.c[2].c do
                if bot.c[1].p.actions.click == 'agent-focus-' .. pane then return bot end
            end
        end
    end
    local now = tern.now
    Agents.update_attention(cx)
    tern.now = function() return 125000 end
    local bot = unit(12)
    local title = bot.c[1].p.title
    assert(title:find('2m observed') and title:find('Current task') and title:find('1/2'))
    assert(bot.c[3].c[1].p.value == 0.5 and bot.c[4].p.text == '1/2' and not unit(4).c[3])
    local phase = surface.main.p.phases[1]
    local items = phase.items
    phase.items = {{text='a',status='done'},{text='b',status='done'},{text='c',status='active'},{text='d',status='dropped'}}
    local mixed = unit(12)
    assert(mixed.c[3].c[1].p.value == 2/3 and mixed.c[4].p.text == '2/3')
    assert(encodeInputs(Agents.view(cx)):find('1 dropped',1,true))
    phase.items = {phase.items[4]}
    assert(not unit(12).c[3])
    phase.items = items
    assert(bot.p.role ~= unit(4).p.role)
    local selection = Agents.preferred[1]
    Agents.preferred[1] = 12
    assert(unit(12).p.role:match('%-selected$') and not unit(4).p.role:match('%-selected$'))
    local selected = Agents.view(cx).c
    assert(selected[groupAt(selected,'working')+1].p.role=='omp-agent-selected')
    Agents.monitor_collapsed=true
    assert(encodeInputs(Agents.view(cx)):find('2m observed',1,true))
    Agents.monitor_collapsed=false
    Agents.preferred[1] = 4
    assert(not unit(12).p.role:match('%-selected$') and unit(4).p.role:match('%-selected$'))
    Agents.preferred[1] = selection
    local transcript = cx.agents.transcript
    local tool = {name='read',status='running'}
    cx.agents.transcript = function(_, pane, opts)
        assert(pane==12 and opts.last==1)
        return {{role='assistant',text='',tools={tool}}}
    end
    assert(unit(12).c[1].p.role=='omp-bot-reading')
    tool.name='edit'
    assert(unit(12).c[1].p.role=='omp-bot-writing')
    tool.name, tool.target='bash','Running tests'
    assert(unit(12).c[1].p.role=='omp-bot-testing')
    tool.name='think'
    assert(unit(12).c[1].p.role=='omp-bot-thinking')
    tool.status='done'
    assert(unit(12).c[1].p.role=='omp-bot-working')
    cx.agents.transcript=transcript
    local motion = require('./motion')
    assert(motion.activity(cx,12,node('row',{role='omp.working'},{node('progress',{})}),nil)=='compacting')
    roster[2].state = 'idle'
    Agents.update_attention(cx)
    assert(unit(12).p.role == bot.p.role and not unit(12).c[1].p.title:find('observed'))
    roster[2].state = 'working'
    tern.now = now
    Agents.update_attention(cx)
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
    Agents.roster_action(cx,'roster-activity-12')
    for i=1,4 do table.insert(cards,field('card',{item='agent',status='running',ref='agent'..i})) end
    local bounded=visible()
    assert(bounded.agent3 and not bounded.agent4 and bounded['More work in OMP · Focus to view'])
    local encode = tern.json.encode
    tern.json.encode = encodeInputs
    assert(Agents.view(cx,true) and not Agents.view(cx,true))
    job.c[2].p.text = 'private output changed'
    assert(not Agents.view(cx,true))
    job.c[1].p.text = 'Compiling'
    assert(Agents.view(cx,true))
    surface.main.p.phases[1].items[2].status = 'done'
    assert(Agents.view(cx,true))
    surface.main.p.phases[1].items[2].status = 'active'
    tern.json.encode = encode
    Agents.roster_action(cx,'roster-activity-12')
    Sidebar.refresh = refresh
    cx.session.surface = original
end
do
    local original, list = cx.session.surface, cx.agents.list
    local agent = {pane=6, state='waiting_input', cwd='/one', last_message='old reply'}
    cx.agents.list = function() return {agent} end
    local meta = {id='session',role='omp.session'}
    local prompt = node('md',{role='omp.ask.question',text='Which branch?'})
    local open = node('col',{role='omp.ask.open'},{prompt})
    local card = node('col',{role='omp.ask.card'},{open})
    card.id = 'form'
    local main = node('col',{}, {card})
    local dialog = node('col',{role='omp.dock.dialog'}, {})
    cx.session.surface = function(_, pane, opts)
        assert(pane == 6)
        return {surface=meta,main=({dock=dialog, main=main, form=card})[opts.root]}
    end
    local function preview(expected)
        local rendered = encodeInputs(Agents.view(cx))
        assert(rendered:find(expected,1,true) and not rendered:find('private') and not rendered:find('old reply'))
    end
    preview('Which branch?')
    do
        local originalTimer, schedule = tern.timer, Sidebar.schedule
        Sidebar.schedule = ignore
        local wake, cancelled
        tern.timer = function(delay, fn)
            if delay==600000 then wake=fn end
            return {cancel=function() cancelled=true end}
        end
        local function snooze()
            local action = encodeInputs(Agents.view(cx)):match('snooze%-6=([%w%-]+)')
            assert(action)
            Agents.snooze(cx,6,action)
            return action
        end
        local old = snooze()
        assert(Agents.waiting_count==0 and encodeInputs(Agents.view(cx)):find('1 LATER'))
        Agents.next_waiting(cx)
        assert(errorText=='No agents need input.')
        Agents.snooze(cx,6,old)
        assert(Agents.waiting_count==0)
        local late = wake
        snooze()
        assert(cancelled and Agents.waiting_count==1)
        snooze()
        late(cx)
        assert(Agents.waiting_count==0)
        wake(cx)
        assert(Agents.waiting_count==1)
        snooze()
        local refresh = Sidebar.refresh
        Sidebar.refresh = ignore
        Agents.roster_action(cx,'roster-filter-working')
        prompt.p.text='Which remote?'
        local filtered = encodeInputs(Agents.view(cx))
        assert(not filtered:find('1 LATER') and filtered:find('1 WAIT') and Agents.waiting_count==1)
        Agents.roster_action(cx,'roster-filter-working')
        Sidebar.refresh = refresh
        snooze()
        agent.state='idle'
        Agents.agent_state(cx,{pane=6,new='idle'})
        Agents.update_attention(cx)
        wake(cx)
        assert(Agents.waiting_count==0)
        agent.state='waiting_input'
        tern.timer, Sidebar.schedule=originalTimer, schedule
    end
    local field = node('col',{role='omp.ask.field'},{
        node('text',{role='omp.ask.label',spans={{t='Pick '},{t='a time'}}}),
        node('editor',{text='private draft'}),
    })
    open.c = {node('text',{role='omp.ask.fold',text='private answer'}),field}
    preview('Pick a time')
    table.remove(field.c,1)
    table.insert(open.c,2,node('text',{role='omp.ask.legend',text='Which location?'}))
    preview('Which location?')
    open.p.hidden = true
    preview('Focus this agent')
    dialog.c = {node('text',{role='omp.approval.title',text='Edit files'}),node('code',{text='private code'})}
    preview('Approval: Edit files')
    dialog.c = {}
    card.c = {node('col',{role='omp.swipe.card'},{node('text',{role='omp.swipe.title',text='Keep this?'})})}
    preview('Keep this?')
    table.insert(main.c,node('text',{text='private'}))
    preview('Focus this agent')
    agent.state = 'idle'
    assert(not encodeInputs(Agents.view(cx)):find('Keep this?',1,true))
    cx.session.surface, cx.agents.list = original, list
end
events.agent_state({pane=6,new='waiting_input'}, cx)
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
local changeView, entries = Changes.view('/one',mixed)
local requests, copied = {}, nil
ui.diff = function(text, path) return node('diff', {text=text, path=path}) end
cx.git = {diff=function(_, root, opts)
    return {next=function(_, callback) table.insert(requests, {opts=opts, callback=callback}) end}
end}
cx.copy = function(_, text) copied = text end
Sidebar.selected[1] = 'changes'
Changes.state = {pane=9, root='/one', status=mixed, rows=entries}

local function buttonAction(view, name)
    if type(view) ~= 'table' then return end
    local action = view.p and view.p.actions and view.p.actions.click
    if action and action:match('^[^=]+') == name then return action end
    for _, child in view.c or {} do
        local found = buttonAction(child, name)
        if found then return found end
    end
end
local function click(action)
    local act, value = action:match('^(.-)=(.+)$')
    events.canvas_action({owner=OWNER,pane=9,act=act or action,value=value}, cx)
end
do
    local projects = require('./projects')
    local roots = Sidebar.roots
    Sidebar.roots = {}
    local dirs = {[6]='/work/app/sub',[14]='/work/app',[4]='/work/app',[12]='/work/other'}
    local agents = {}
    for id,cwd in dirs do table.insert(agents,{pane=id,cwd=cwd,state=if id==6 then 'working' else 'idle'}) end
    local resolves = {}
    local demo = {agents={list=function() return agents end},
        hosts={list=function() return {{kind='local',panes={6,14,12}}, {kind='remote',name='Build',id=2,panes={4}}} end},
        session={pane=function(_,id) return {cwd=dirs[id]} end},
        git={repo=function(_,id) assert(id~=4); return {next=function(_,fn) resolves[id]=fn end} end}}
    projects.local_roots(demo,agents)
    resolves[14]({root='/work/app'},nil,demo)
    resolves[6]({root='/work/app'},nil,demo)
    dirs[12]='/work/changed'
    resolves[12]({root='/work/other'},nil,demo)
    assert(not Sidebar.roots['/work/other'])
    local labels = {}
    local grouped = Agents.live(demo,labels)
    assert(labels[6]==labels[14] and labels[4]~=labels[14])
    assert(grouped[1].pane==6 and grouped[2].pane==14)
    resolves[12]({root='/work/changed'},nil,demo)
    Sidebar.roots=roots
end
local function diff(i)
    click(assert(buttonAction(changeView,'diff-change-' .. i)))
end
local function otherTab()
    local current = table.clone(cx)
    current.session = table.clone(cx.session)
    current.session.focused = function() return 99 end
    current.session.tab_of = function(_, pane) return if pane == 99 then 2 else 1 end
    return current
end
local function askReview(draft, replacement)
    local pick, previous = cx.pick, #requests
    local current = Changes.state.preview
    cx.pick = function(_, opts)
        assert(opts.placeholder:find('OMP pane #1',1,true))
        assert(opts.placeholder:find(if current.row.staged then 'Staged' else 'Working tree',1,true))
        return {next=function(_, cb) cb(opts.items[if draft then 1 else 2],nil,cx) end}
    end
    click(Changes.patch_view(current).c[1].c[3].p.actions.click)
    if #requests > previous then
        local verify = table.remove(requests)
        assert(verify.opts.staged == current.row.staged and verify.opts.path == current.row.path)
        verify.callback(replacement or current.patch,nil,cx)
    end
    cx.pick = pick
end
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
do
    local state = Changes.state
    local opened, open = false, cx.open
    tern.fs = {exists=function() return true end}
    cx.open = function() opened=true end
    state.rows = {entries[2], entries[1]}
    diff(1)
    click(buttonAction(changeView,'open-change-1'))
    state.rows = {{path='other.lua',staged=true}}
    diff(1)
    state.rows, state.root = entries, '/other'
    diff(1)
    assert(not opened and #requests == 0 and not state.preview)
    state.root, cx.open = '/one', open
end
diff(1)
diff(2)
assert(requests[1].opts.staged and not requests[2].opts.staged and requests[2].opts.path == 'same.lua')
local patch = '@@ -1 +1 @@\n-old\n+' .. string.rep('new', 10000)
requests[2].callback(patch, nil, cx)
requests[1].callback('stale', nil, cx)
local displayed = Changes.patch_view(Changes.state.preview).c
click(displayed[1].c[2].p.actions.click)
assert(copied == patch)
do
    local preview = Changes.state.preview
    local parts = {displayed[#displayed].p.text}
    while buttonAction(Changes.patch_view(preview),'next-patch-'..preview.id) and (preview.page or 1) < #preview.pages do
        click(buttonAction(Changes.patch_view(preview),'next-patch-'..preview.id))
        local body = Changes.patch_view(preview).c
        table.insert(parts,body[#body])
    end
    assert(#parts > 1 and table.concat(parts) == patch)
    local Review = modules['./review']
    local large = '@@ -2,301 +4,301 @@\n'..string.rep(' context\n',299)..'-gone\n+added\n'
    local starts = Review.pages(large)
    local lines = Review.lines(large, starts[2], #large)
    assert(lines[1].anchor == 'old 301' and lines[2].anchor == 'new 303')
    local unicode = '+'..string.rep('€',10000)
    local cut = Review.pages(unicode)[2]
    assert(utf8.len(unicode:sub(1,cut-1)) and utf8.len(unicode:sub(cut)))
end
Agents.preferred[1] = 1
a.state = 'idle'
cx.agents.list = function() return {a} end
tern.json = {encode=function(s) return if type(s) == 'string' then string.format('%q',s) else tostring(s) end}
local resolve
cx.git.repo = function() return {next=function(_, callback) resolve=callback end} end
sent = nil
askReview()
diff(2)
assert(Changes.state.preview == nil)
resolve({root='/one'},nil,cx)
assert(not sent)
diff(2)
requests[3].callback(patch,nil,cx)
Sidebar.roots['/one'] = {path='/other', expires=100}
askReview()
assert(not sent and errorText == 'Changes and OMP projects differ')
Sidebar.roots['/one'] = {path='/one', expires=100}
a.state = 'working'
askReview()
assert(not sent)
a.state = 'idle'
surface.main = {k='editor',p={text='draft',sendable=true}}
askReview()
assert(not sent and errorText == "OMP's prompt has a draft")
surface.main.p.text = ''
do
    Sidebar.roots['/one'] = nil
    askReview(true)
    resolve({root='/one'},nil,cx)
    table.remove(requests).callback(patch,nil,otherTab())
    assert(not sent)
    local list = cx.canvas.list
    Sidebar.roots['/one'] = nil
    askReview()
    cx.canvas.list = foreignCanvas
    resolve({root='/one'},nil,cx)
    table.remove(requests).callback(patch,nil,cx)
    assert(not sent)
    cx.canvas.list = list
    Sidebar.roots['/one'] = {path='/one', expires=100}
end
askReview(false, 'changed patch')
assert(not sent)
askReview(true)
assert(sent[2]:find('index to working tree',1,true) and sent[2]:sub(-1) ~= '\r')
sent = nil
askReview()
assert(sent[1] == 1 and sent[2]:find('index to working tree',1,true) and sent[2]:find('"same.lua"',1,true))
assert(sent[2]:sub(-1) == '\r' and not sent[2]:find('newnew',1,true) and focused == 1)
sent = nil
diff(1)
click(displayed[1].c[3].p.actions.click)
assert(not sent)
requests[4].callback('staged patch',nil,cx)
copied = nil
click(displayed[1].c[2].p.actions.click)
click(displayed[1].c[3].p.actions.click)
assert(not sent and not copied)
askReview()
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
        click('comment-patch-' .. Changes.state.preview.id .. '=1')
        answer(text,nil,cx)
    end
    local function expand(i, text)
        diff(i)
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
    local summary = Changes.view('/one',mixed,Changes.state.preview,nil,review)
    assert(summary.c[1].c[1]=='1 file' and summary.c[2].p.value==0.5)
    click('changes-unreviewed')
    assert(#Changes.state.rows==1 and Changes.state.rows[1].staged)
    click('changes-unreviewed')
    add(5,'Check replacement')
    assert(review.comments[1].line == 'old 6' and review.comments[2].line == 'new 42')
    local function batch(mode, current)
        local n = #requests
        click(mode .. '-feedback-' .. review.version)
        for i = #requests,n+1,-1 do requests[i].callback(diff,nil,current or cx) end
    end
    batch('send',otherTab())
    assert(not sent and #review.comments == 2)
    surface.main.p.text = 'private draft'
    batch('send')
    assert(not sent and #review.comments == 2)
    surface.main.p.text = ''
    batch('draft')
    assert(sent[2]:find('Working tree · old 6: Explain deletion',1,true))
    assert(sent[2]:find('Staged · new 42: Check replacement',1,true) and sent[2]:sub(-1) ~= '\r')
    sent = nil
    add(3,'Staged only')
    click('draft-feedback-' .. review.version)
    Sidebar.selected[1] = 'history'
    requests[#requests].callback(diff,nil,cx)
    assert(not sent and #review.comments == 1)
    Sidebar.selected[1] = 'changes'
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
    Sidebar.roots['/one'] = nil
    local before = #requests
    click('send-feedback-' .. review.version)
    assert(#requests == before)
    resolve({root='/one'},nil,cx)
    assert(#requests == before + 1)
    requests[#requests].callback(diff .. ' changed',nil,cx)
    assert(not sent and review.comments[1].stale and not review.marks['wsame.lua'])
    click('remove-note-' .. review.version .. '-1')
    choice = 1
    click('comment-patch-' .. Changes.state.preview.id .. '=1')
    expand(1,diff)
    answer('stale',nil,cx)
    assert(#review.comments == 0)
    cx.pick, cx.prompt = pick, prompt
    click('changes-group-Staged')
    assert(#Changes.state.rows==1 and not Changes.state.rows[1].staged)
    click('changes-group-Staged')
    cx.prompt = function() return {next=function(_,cb) cb('missing',nil,cx) end} end
    click('changes-search')
    assert(#Changes.state.rows==0)
    click('changes-clear')
    cx.prompt = prompt
    assert(#Changes.state.rows==2)
    expand(1,diff)
    local nextFile = buttonAction(Changes.view('/one',mixed,Changes.state.preview),'changes-following')
    click(nextFile)
    assert(not requests[#requests].opts.staged)
    requests[#requests].callback(diff,nil,cx)
    local back = buttonAction(Changes.view('/one',mixed,Changes.state.preview),'changes-previous')
    click(back)
    assert(requests[#requests].opts.staged)
    requests[#requests].callback(diff,nil,cx)
    local many = {conflicts={},staged={},unstaged={table.unpack(files,1,Sidebar.PAGE+1)}}
    local page, listed = Changes.view('/one',many)
    Changes.state={pane=9,root='/one',status=many,rows=listed}
    click(buttonAction(page,'diff-change-'..Sidebar.PAGE))
    local move = buttonAction(Changes.view('/one',many,Changes.state.preview),'changes-following')
    click(move)
    assert(Sidebar.offset==Sidebar.PAGE and requests[#requests].opts.path=='file'..(Sidebar.PAGE+1))
    local last = Changes.view('/one',many,Changes.state.preview)
    click(buttonAction(last,'changes-previous'))
    requests[#requests].callback('late next file',nil,cx)
    requests[#requests-1].callback('previous file',nil,cx)
    assert(Sidebar.offset==0 and Changes.state.preview.row.path=='file'..Sidebar.PAGE)
    assert(Changes.state.preview.patch=='previous file')
    local refresh, refreshed = Sidebar.refresh, false
    Changes.state = nil
    Sidebar.refresh = function() refreshed=true end
    click('changes-refresh')
    assert(refreshed)
    Sidebar.refresh = refresh
end
Sidebar.selected[1] = 'todo'
local phases = {{items={{text='Existing', status='active'}}}}
surface.main = {k='row', c={{k='editor',p={text='',sendable=true}}, {k='checklist',p={phases=phases}}}}
do
    local original = phases[1].items
    local function complete(label, other)
        phases[1].items = {{text=label,status='active'}, other}
        sent = nil
        click(assert(buttonAction(Todo.view(a, phases),'todo-done-1')))
    end
    local list, prompt = cx.agents.list, cx.prompt
    cx.agents.list = function() return {a,b} end
    local answer
    cx.prompt = function() return {next=function(_, cb) answer=cb end} end
    local add = buttonAction(Todo.view(a, phases),'todo-add-1')
    sent = nil
    click(buttonAction(Todo.view(a, nil),'todo-show-1'))
    assert(sent and sent[2]:find('/todo expand',1,true))
    do
        local list = cx.canvas.list
        click(add)
        cx.canvas.list = foreignCanvas
        sent = nil
        answer('Owned elsewhere', nil, cx)
        assert(not sent)
        cx.canvas.list = list
    end
    click(add)
    Agents.preferred[1] = 2
    sent = nil
    answer('New task', nil, cx)
    assert(not sent)
    answer = nil
    click(add)
    assert(not answer)
    complete('Shared task')
    assert(not sent)
    Agents.preferred[1], cx.agents.list, cx.prompt = 1, list, prompt
    for _, label in {'', ' ', '\t', '\u{a0}', '\u{2007}\u{3000}', '\u{feff}', ' padded ', 'a\nb'} do
        complete(label)
        assert(not sent)
    end
    complete('Check api', {text='Check API',status='done'})
    assert(not sent)
    complete('Repeat', {text='Repeat',status='active'})
    assert(not sent)
    toast = nil
    complete('Check API')
    assert(sent and sent[2]:find('/todo done Check API',1,true))
    assert(table.find(Todo.view(a, phases).c, 'Updating OMP…'))
    phases[1].items = {{text='Check api',status='done'}}
    table.remove(timers)(cx)
    assert(not toast)
    phases[1].items = {{text='Check API',status='done'}}
    table.remove(timers)(cx)
    assert(toast == 'success')
    phases[1].items = original
    local pick = cx.pick
    cx.prompt = function() return {next=function(_, cb) answer=cb end} end
    do
        local checklist = table.remove(surface.main.c)
        click(add)
        sent, toast = nil, nil
        answer('Existing',nil,cx)
        assert(sent and sent[2]:find('/todo append "Existing"',1,true))
        table.insert(surface.main.c, checklist)
        local rows = Todo.view(a, phases).c
        assert(toast == 'info' and errorText:find('sent to OMP') and errorText:find('Check the plan'))
        assert(table.find(rows,errorText) and not table.find(rows,'Updating OMP…'))
    end
    click(add)
    toast = nil
    answer('Existing',nil,cx)
    assert(sent[2]:find('/todo append "Existing"',1,true))
    table.remove(timers)(cx)
    assert(not toast)
    table.insert(original,{text='Existing',status='pending'})
    table.remove(timers)(cx)
    assert(toast=='success')
    table.remove(original)
    local plan = {{title='Phase A',items={{text='Closed',status='done'},{text='Skipped',status='dropped'}}},
        {title='Phase B',items={{text='Next',status='pending'},{text='Current',status='active'}}}}
    surface.main.c[2].p.phases=plan
    local function view() return Todo.view(a,plan) end
    local function run(name) click(assert(buttonAction(view(),'todo-'..name..'-1'))) end
    assert(table.find(view().c,'1 done · 2 open · 1 dropped'))
    assert(buttonAction(view(),'todo-detail-1'):find('=2:1:',1,true))
    run('plan')
    assert(copied=='# Phase A\n- [x] Closed\n- [-] Skipped\n\n# Phase B\n- [ ] Next\n- [/] Current\n')
    run('finished')
    assert(buttonAction(view(),'todo-detail-1'):find('=1:1:',1,true))
    run('open')
    run('collapse')
    assert(not buttonAction(view(),'todo-detail-1'))
    run('expand')
    run('phase')
    assert(not buttonAction(view(),'todo-detail-1'))
    run('search')
    answer('CURRENT',nil,cx)
    assert(buttonAction(view(),'todo-detail-1'):find('=2:2:',1,true))
    run('clear')
    run('detail')
    run('copy')
    assert(copied=='Next')
    sent=nil
    run('start')
    assert(sent and sent[2]:find('/todo start Next',1,true))
    plan[2].items[1].status,plan[2].items[2].status='active','pending'
    table.remove(timers)(cx)
    sent=nil
    cx.pick=function(_,opts) return {next=function(_,cb) answer=function(n) cb(opts.items[n],nil,cx) end end} end
    run('detail')
    run('drop')
    answer(1)
    assert(not sent)
    run('drop')
    plan[2].items[1].text='Edited'
    answer(2)
    assert(not sent)
    plan[2].items[1].text='Next'
    run('drop')
    answer(2)
    assert(sent[2]:find('/todo drop Next',1,true))
    plan[2].items[1].status='dropped'
    table.remove(timers)(cx)
    local long = string.rep('€',4100)
    for i=1,Sidebar.PAGE do table.insert(plan[2].items,{text='Task '..i,status='pending'}) end
    table.insert(plan[2].items,{text=long,status='active'})
    run('jump')
    assert(buttonAction(view(),'todo-next-1') and buttonAction(view(),'todo-detail-1'):find('=2:43:',1,true))
    assert(buttonAction(view(),'page-prev'))
    run('next')
    assert(table.find(view().c,string.rep('€',100)))
    run('copy')
    assert(copied==long)
    run('all')
    cx.pick,cx.prompt=pick,prompt
    surface.main.c[2].p.phases=phases
    sent=nil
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
do
    local shown, pick = Sidebar.shown, cx.pick
    Sidebar.shown = {tab=1,pane=9}
    local toolbar = History.view(History.read(cx,a), a.cwd).c[1]
    assert(buttonAction(toolbar,'history-scope') and buttonAction(toolbar,'history-sessions') and buttonAction(toolbar,'history-checkpoints'))
    local choose
    cx.pick = function(_, opts)
        assert(opts.items[1].label == 'Hand off' and opts.items[2].label == 'Fork')
        return {next=function(_, cb) choose=function() cb(opts.items[2],nil,cx) end end}
    end
    local function fork()
        choose = nil
        click(buttonAction(toolbar,'history-more'))
        return assert(choose)
    end
    sent = nil
    local stale = fork()
    Sidebar.revision += 1
    stale()
    assert(not sent)
    local pending = fork()
    a.state='working'
    pending()
    assert(not sent)
    a.state='idle'
    surface.main.c[1].p.text='draft'
    fork()()
    assert(not sent)
    surface.main.c[1].p.text=''
    fork()()
    assert(sent[1]==1 and sent[2]=='\27[200~/fork pane\27[201~\r')
    sent=nil
    Sidebar.shown, cx.pick = shown, pick
end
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
    local reply, choose, opened, items, requested, script, input, mode
    Sidebar.shown, Sidebar.work[1] = {tab=1,pane=9}, 1
    Sidebar.local_helper = function(argv, stdin, callback)
        assert(argv[4] == '/one')
        reply, requested, script, input, mode = callback, argv[5], argv[3], stdin, argv[6]
        return true
    end
    cx.pick = function(_, opts)
        items = opts.items
        return {next=function(_, cb) choose=function(i) cb(opts.items[i],nil,cx) end end}
    end
    cx.layout.new_tab = function(_, spec) opened=spec; return 17 end
    local function listing(key)
        return {root='/one',items={{label='New',key='new'}, {label='Private',key='middle'},
            {label='Private',key=key or 'old'}}}
    end
    local function sessions()
        click('history-sessions')
        assert(not requested)
        reply(cx,listing())
    end
    local storage = 'history-pins:' .. tern.sha256('/one')
    local function pin_old()
        sessions()
        choose(4)
        assert(items[3].label == 'Pin · Private')
        choose(3)
        assert(not requested)
    end
    pin_old()
    Sidebar.revision += 1
    reply(cx,listing())
    assert(not store[storage])
    pin_old()
    reply(cx,listing('replacement'))
    assert(not store[storage] and not opened)
    pin_old()
    reply(cx,listing())
    assert(encodeInputs(store[storage]) == encodeInputs({old=true}) and not opened)
    assert(items[1].key == 'old' and items[1].group == 'Pinned')
    assert(items[2].key == 'new' and items[3].key == 'middle')
    local result = {cwd='/one',command='omp --resume /local/one.jsonl'}
    sessions()
    choose(1)
    assert(requested == 'old')
    Sidebar.revision += 1
    reply(cx,result)
    assert(not opened)
    sessions()
    choose(1)
    focused = 9
    reply(cx,{pane=1})
    assert(not opened and focused == 1)
    cx.agents.list = function() return {} end
    sessions()
    choose(4)
    assert(items[1].label == 'Unpin · Private')
    choose(1)
    reply(cx,listing())
    assert(not store[storage] and items[1].key == 'new' and items[3].key == 'old')
    choose(3)
    assert(requested == 'old')
    reply(cx,result)
    assert(opened.cwd == '/one' and opened.command == result.command)
    local prompt, split = cx.prompt, cx.layout.split
    local answer, forked
    cx.prompt=function() return {next=function(_,fn) answer=fn end} end
    local labels = 'history-labels:' .. tern.sha256('/one')
    sessions()
    choose(5)
    choose(3)
    answer('Index work',nil,cx)
    reply(cx,listing('replacement'))
    assert(not store[labels])
    sessions()
    choose(5)
    choose(3)
    answer('Index work',nil,cx)
    reply(cx,listing())
    assert(items[3].label=='Index work · Private' and items[2].label=='Private')
    choose(6)
    choose(3)
    answer('api, API #urgent',nil,cx)
    reply(cx,listing())
    assert(items[3].label=='#api #urgent · Index work · Private')
    local function search_saved()
        local toolbar = History.view(History.read(cx,nil,1),nil).c[1]
        assert(buttonAction(toolbar,'history-checkpoints') and buttonAction(toolbar,'history-sessions'))
        click(buttonAction(toolbar,'history-saved'))
    end
    search_saved()
    answer('  literal.*  ',nil,cx)
    assert(script=='session_search.py' and input=='literal.*' and not requested)
    local stale=reply
    search_saved()
    answer('later',nil,cx)
    local before = items
    stale(cx,listing('other'))
    assert(items == before)
    reply(cx,{root='/one',items={{key='old',label='later in a reply'}}})
    assert(items[1].label=='#api #urgent · Index work · later in a reply')
    choose(1)
    assert(requested=='old' and script=='session_search.py' and mode=='exchange' and input=='later')
    reply(cx,{root='/one',cwd='/one',role='assistant',reply='later in a reply',prompt='question'})
    assert(rendered[2].c[1].p.text=='later in a reply')
    click('history-other')
    assert(rendered[2].c[1]=='question')
    click('history-open')
    assert(requested=='old' and script=='sessions.py')
    click('history-back')
    assert(items[1].label:find('later in a reply',1,true))
    cx.layout.split=function(_,target,dir,spec)
        assert(target==1 and dir=='right')
        forked=spec
        return 22
    end
    sessions()
    choose(7)
    choose(3)
    assert(mode=='fork' and requested=='old')
    Sidebar.revision+=1
    reply(cx,result)
    assert(not forked)
    sessions()
    choose(7)
    choose(3)
    reply(cx,{cwd='/one',command='omp --fork /local/one.jsonl'})
    assert(forked.command=='omp --fork /local/one.jsonl')
    sessions()
    choose(5)
    choose(3)
    answer('',nil,cx)
    reply(cx,listing())
    assert(items[3].label=='#api #urgent · Private')
    choose(6)
    choose(3)
    answer('',nil,cx)
    reply(cx,listing())
    assert(not store[labels])
    cx.prompt, cx.layout.split=prompt, split
    opened, reply, Sidebar.work[1], focused = nil,nil,2,2
    click('history-sessions')
    assert(not reply and not opened)
    Sidebar.local_helper, Sidebar.shown, cx.pick, cx.layout.new_tab = helper, shown, pick, launch
    cx.agents.list, Sidebar.work[1], focused = list, work, 1
end
Sidebar.refresh(cx)
local plainText = ui.text
ui.text = function(value)
    if type(value) ~= 'table' then return value end
    if value.t then return value.t end
    return value[1] .. '[' .. value[2].t .. ']' .. value[3]
end
cx.prompt = function() return {next=function(_, cb) cb(' FIND.me ', nil, cx) end} end
click('history-search')
assert(#History.state.results == 2 and rendered[3].c[1]:find('[Find.Me]',1,true) and rendered[4].c[1] == '[find.me]')
click(action(rendered[4], 'expand'))
assert(rendered[2].c[1]=='find.me')
click('history-other')
assert(rendered[2].c[1].p.text:find('aaa') and not rendered[2].c[1].p.run)
click('history-back')
click(action(rendered[3], 'copy'))
assert(copied == long)
click(action(rendered[3], 'note'))
read('notes\n',nil,cx)
assert(appended[2]:find('> - [ ] Find.Me', 1, true))
saved(true,nil,cx)
click(action(rendered[3], 'expand'))
local tail = rendered[2].c[1].p.text
assert(tail == '界\n- [ ] Find.Me')
click('history-prev')
assert(rendered[2].c[1].p.text .. tail == long)
click('history-back')
assert(rendered[4].c[1] == '[find.me]')
click('history-prompts')
assert(#History.state.results==1 and rendered[3].p.author=='You')
click(buttonAction(rendered[1], 'history-clear'))
assert(not History.state.results and not History.state.query)
local many = {}
for i = 1, 45 do many[i] = {role='user', text='query ' .. i} end
History.state.query = 'query'
History.state.results = History.search(many, 'query')
click('page-next')
assert(rendered[4].c[1] == '[query] 5' and rendered[#rendered].c[1] == '[query] 1')
click('page-next')
assert(rendered[4].c[1] == '[query] 5' and rendered[#rendered].c[1] == '[query] 1')
click('history-clear')
assert(#History.search(many, 'not present') == 0)
local oldShown = Sidebar.shown
Sidebar.shown = {tab=1,pane=9}
History.state = History.new(0)
cx.agents.transcript = function() return {} end
Sidebar.refresh(cx)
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
assert(rendered[3].c[1] == '[old reply]')
messages[2] = {role='assistant',text='new reply'}
timers[#timers](cx)
assert(not History.state.query and not History.state.results and rendered[4].c[1].p.text == 'new reply')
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
do
    local probes = 0
    cx.agents.transcript = function(_, pane, opts)
        assert(pane == 1)
        if opts.last == 8 then probes += 1 end
        return messages
    end
    local previous = rendered
    table.remove(timers)(cx)
    assert(probes == 1 and rendered == previous)
    messages = {}
    table.remove(timers)(cx)
    assert(rendered[2].k == 'empty')
    messages = {{role='user',text='resumed while idle'}}
    table.remove(timers)(cx)
    assert(rendered[2].c[1] == 'resumed while idle')
    Sidebar.selected[1] = 'scratch'
    local before = probes
    table.remove(timers)(cx)
    assert(probes == before and not History.state.watching)
    History.state = History.new(0)
    messages = {}
    History.read(cx, {pane=1,state='working'})
    assert(History.state.watching)
    table.remove(timers)
    History.state = History.new(0)
    messages = {{role='user',text='streaming'}}
    History.read(cx, {pane=1,state='working'})
    assert(not History.state.watching)
end
do
    Sidebar.selected[1] = 'history'
    messages = {}
    for i=1,12 do
        table.insert(messages,{role='user',text='same'})
        table.insert(messages,{role='assistant',text='reply '..i})
    end
    Sidebar.refresh(cx)
    assert(rendered[4].c[1].p.text=='reply 12' and rendered[7].c[1]=='same')
    click(rendered[6].p.actions.click)
    assert(rendered[7].c[1].p.text=='reply 11')
    click(rendered[3].p.actions.click)
    assert(rendered[6].c[1].p.text=='reply 11')
    click('history-older')
    click(rendered[4].p.actions.click)
    assert(rendered[5].c[1].p.text=='reply 2')
    click('history-newer')
    local rows = History.read(cx,a)
    local dated = History.view(rows,a.cwd,{{day='Today',time='12:30'},{day='Yesterday',time='21:15'}}).c
    assert(dated[2]=='Today' and dated[3].p.time=='12:30' and dated[5]=='Yesterday')
    cx.prompt=function() return {next=function(_,cb) cb('same',nil,cx) end} end
    click('history-search')
    click(action(rendered[4],'expand'))
    table.insert(messages,{role='user',text='appended'})
    Sidebar.refresh(cx)
    click('history-other')
    assert(rendered[2].c[1].p.text=='reply 11')
    click('history-back')
    assert(History.state.query=='same' and #History.state.results==12)
    click('history-clear')
    messages = {}
    for i=1,22 do table.insert(messages,{role='user',text='turn '..i}) end
    Sidebar.refresh(cx)
    click('history-older')
    table.insert(messages,{role='user',text='new'})
    Sidebar.refresh(cx)
    local function page(first,last)
        local rows = History.read(cx,a)
        assert(rows[1].prompt==first and rows[#rows].prompt==last)
    end
    page('turn 12','turn 3')
    click('history-newer')
    page('turn 22','turn 13')
    click('history-newer')
    page('new','new')
    click('history-older')
    page('turn 22','turn 13')
    click('history-older')
    page('turn 12','turn 3')
    History.state.localProject=false
    local remote = History.view(History.read(cx,nil,nil),nil)
    assert(not buttonAction(remote,'history-checkpoints') and not buttonAction(remote,'history-sessions'))
    Sidebar.selected[1]='scratch'
end
ui.text = plainText
Sidebar.shown, Sidebar.refresh = oldShown, old_refresh
local function canvasBody(change)
    if change.set then return assert(change.set.body) end
    for _, child in change.view.c do
        if type(child) == 'table' and child.p and child.p.key == 'body' then return child end
    end
    error('missing keyed sidebar body')
end
do
    local session, layout, canvas, open, root = cx.session, cx.layout, cx.canvas, cx.docs.open, Sidebar.project_root
    local pane, preview, pending, closed, editing, parts, scratchRows
    cx.session = {
        tab_of=function() return 1 end, focused=function() return 1 end,
        pane=function(_, id) return if id == 1 then {kind='terminal',cwd='/one'} else pane end,
        panes=function() return {pane} end, read=function() return {kind='file',dirty=false} end,
    }
    cx.canvas = {list=localCanvas, set=function(_, _, change)
        local body = canvasBody(change)
        assert(body.p.grow == 1 and body.p.basis == 0)
        local rows = body.c
        scratchRows = rows
        parts = rows[#rows].c or {}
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
    local examples = '```md\r\n- [ ] example\r\n```\r\n- ```md\r\n  - [ ] nested\r\n  ```\r\n1. ~~~\r\n   - [ ] ordered\r\n    ~~~~\r\n'
    local original = examples .. '- [ ] café\r\n- [ ] café\r\n'
    local checked = examples .. '- [ ] café\r\n- [x] café\r\n'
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
    assert(scratchRows[4].p.value == 0.5 and parts[3].c[2].p.role == 'omp-task-done')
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
    pending(cx,'/other')
    assert(not status and not pane and pins == 0)
    click('scratch-edit')
    pending(cx,'/one')
    cx.session.focused = function() return 2 end
    status(cx,following)
    assert(not pane and pins == 0)
    cx.session.focused = function() return 1 end
    status = nil
    click('scratch-edit')
    assert(not status)
    pending(cx,'/one')
    status(cx,{shown=true,pinned=true,pane=1,root='/one'})
    assert(pane.floating and editing == 7 and pins == 0)
    assert(scratchRows[3].c[1].p.actions.click == 'scratch-done=7')
    click('scratch-done=7')
    saved(false,'disk full',cx)
    assert(not closed and Scratch.editor(cx,1) == 7)
    cx.session.read = function() return {kind='file',dirty=true,size=7} end
    previewText('draft A')
    assert(preview.p.text == 'draft A' and scratchRows[1].c[2]:find('Saving'))
    previewText('draft B')
    assert(preview.p.text == 'draft B')
    saved(true,nil,cx)
    cx.session.read = function() return {kind='file',dirty=false} end
    do
        local timer, delays = tern.timer, {}
        tern.timer = function(ms)
            table.insert(delays, ms)
            return {cancel=ignore}
        end
        poll_view('scratch',1)
        Scratch.by_tab[1].editor = nil
        poll_view('scratch',1)
        Scratch.by_tab[1].editor = 7
        poll_view('scratch',1)
        poll_view(nil)
        assert(delays[2] > delays[1] and delays[3] == delays[1])
        tern.timer = timer
    end
    click('scratch-edit')
    pending(cx,'/one')
    status(cx,following)
    assert(pins == 1)
    Scratch.restore_files(cx,1)
    status(cx,{shown=true,pinned=true,pane=1,root='/one'})
    assert(pins == 2)
    click('scratch-edit')
    pending(cx,'/one')
    status(cx,{shown=true,pinned=true,pane=1,root='/custom'})
    assert(pins == 2)
    click('scratch-edit')
    pending(cx,'/one')
    status(cx,following)
    Scratch.restore_files(cx,1)
    status(cx,{shown=true,pinned=true,pane=1,root='/custom'})
    assert(pins == 3)
    for _, success in {false, true} do
        Scratch.leave(cx,1)
        cx.session.read = function() return {kind='file',dirty=true} end
        saved(success,'disk full',cx)
        assert(not closed)
        cx.session.read = function() return {kind='file',dirty=false} end
        previewText(original)
        click('scratch-edit')
        pending(cx,'/one')
        status(cx,nil)
        assert(Scratch.editor(cx,1) == 7)
    end
    click('scratch-done=7')
    saved(false,'disk full',cx)
    assert(not closed and scratchRows[1].c[2]:find('Save failed'))
    click('scratch-done=7')
    saved(true,nil,cx)
    assert(closed == 7)
    pane, closed = nil, nil
    previewText('saved note')
    assert(scratchRows[1].c[2] == 'Private · Saved')
    click('scratch-edit')
    pending(cx,'/one')
    status(cx,nil)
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
    local prompt, reply = cx.prompt
    cx.prompt = function() return {next=function(_, fn) reply=fn end} end
    previewText(string.rep('needle\n', Sidebar.PAGE+1)..full)
    click('scratch-search')
    reply(' NEEDLE ',nil,cx)
    assert(#parts == Sidebar.PAGE and parts[1] == '1 · needle')
    click('page-next')
    assert(#parts == 1 and parts[1] == tostring(Sidebar.PAGE+1)..' · needle')
    click('scratch-clear')
    assert(preview.k == 'md')
    click('scratch-task')
    pending(cx,'/one')
    reply('  check\nlayout  ',nil,cx)
    read(full,nil,cx)
    assert(appended[2] == '\n- [ ] check layout\n')
    saved(true,nil,cx)
    read(full..appended[2],nil,cx)
    cx.prompt = prompt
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
    cx.pick = function(_, opts)
        return {next=function(_, callback) choose=function(index) callback(opts.items[index],nil,cx) end end}
    end
    click('scratch-more')
    choose(1)
    assert(opened == Scratch.path('/one', true))
    appended = nil
    click('scratch-more')
    choose(2)
    read('source note',nil,cx)
    read('new private typing',nil,cx)
    assert(not appended)
    click('scratch-more')
    choose(2)
    read('source note',nil,cx)
    read('',nil,cx)
    assert(appended[1] == Scratch.path('/one') and appended[2] == 'source note')
    saved(true,nil,cx)
    cx.board, cx.pick, cx.docs.open = board, pick, open
    Sidebar.selected[1], Scratch.by_tab[1] = 'history', nil
end
do
    local canvas, writes = cx.canvas, {}
    cx.canvas = {list=localCanvas, set=function(_, _, change) table.insert(writes,change) end}
    local encode = tern.json.encode
    tern.json.encode = encodeInputs
    Sidebar.paint(cx,9,'changes',ui.col({'Clean'}))
    Sidebar.paint(cx,9,'changes',ui.col({'Clean'}))
    assert(#writes == 1 and canvasBody(writes[1]).c[1] == 'Clean')
    Sidebar.paint(cx,9,'changes',node('text',{text='One file'}))
    assert(#writes == 2 and writes[2].set.body.p.text == 'One file' and canvasBody(writes[2]).p.key == 'body')
    Sidebar.paint(cx,9,'servers',node('text',{text='One file'}))
    assert(#writes == 3 and writes[3].view and canvasBody(writes[3]).p.text == 'One file')
    local pane, refresh, refreshed, queued = cx.session.pane, Sidebar.refresh, 0, #timers
    cx.session.pane = function() return {kind='canvas'} end
    Sidebar.refresh = function() refreshed += 1 end
    local revision = Sidebar.revision
    cx.canvas.list = foreignCanvas
    Sidebar.paint(cx,9,'todo',node('text',{text='Late'}))
    assert(#writes == 3 and #timers == queued and Sidebar.revision == revision)
    cx.canvas.list = function() return {} end
    Sidebar.paint(cx,9,'todo',node('text',{text='Loaded'}))
    Sidebar.paint(cx,9,'todo',node('text',{text='Loaded'}))
    assert(#writes == 3 and #timers == queued + 1 and Sidebar.revision == revision + 1)
    table.remove(timers)(cx)
    assert(refreshed == 0 and #timers == queued + 1)
    cx.canvas.list = localCanvas
    table.remove(timers)(cx)
    assert(refreshed == 1 and #timers == queued)
    Sidebar.paint(cx,9,'todo',node('text',{text='Loaded'}))
    assert(#writes == 4 and canvasBody(writes[4]).p.text == 'Loaded')
    cx.session.pane, Sidebar.refresh = pane, refresh
    tern.json.encode = encode
    cx.canvas = canvas
end
local adds, dels = Sidebar.line_totals({staged={{staged_stat={3,1}}}, unstaged={{unstaged_stat={2,4}}, {}}})
assert(adds == 5 and dels == 5)
local pending
cx.git.repo = function(_, pane)
    assert(pane == 1)
    return {next=function(_, callback) pending=callback end}
end
cx.hosts.list = function() return {{kind='local',panes={1}}, {kind='remote',name='Build',panes={2}}} end
do
    local roots, now = Sidebar.roots, tern.now
    local clock = 60000
    tern.now = function() return clock end
    Sidebar.roots = {['/expired']={path='/old',expires=clock}, ['/one']={path='/old',expires=clock}}
    local result
    Sidebar.project_root(cx,1,function(_,root) result=root end)
    assert(not result and not Sidebar.roots['/one'])
    pending({root='/fresh'},nil,cx)
    assert(result == '/fresh' and not Sidebar.roots['/expired'])
    clock += 1
    Sidebar.roots['/other'] = {path='/other',expires=clock+30000}
    clock += 29999
    Sidebar.apply_repo(cx,{cwd='/new',root='/new',sidebar=9,servers_due=clock+1},
        {root='/new',branch='main',ahead=0,behind=0},'changes')
    assert(not Sidebar.roots['/one'] and Sidebar.roots['/other'] and Sidebar.roots['/new'])
    Sidebar.roots, tern.now = roots, now
end
Sidebar.refresh_project(cx,9,1,'history')
assert(#Sidebar.project_header(Sidebar.project).c == 2)
Sidebar.project.repo = {branch='main',ahead=2,behind=1}
assert(Sidebar.project_header(Sidebar.project).c[2].c[1].p.text == 'main ↑2 ↓1')
Sidebar.project.servers = 0
assert(#Sidebar.project_header(Sidebar.project).c[2].c == 1)
Sidebar.project.servers = 1
assert(Sidebar.project_header(Sidebar.project).c[2].c[2].p.actions.click == 'project-servers')
Sidebar.project.servers = nil
do
    local canvas, writes = cx.canvas, 0
    cx.canvas = {list=localCanvas, set=function() writes += 1 end}
    Sidebar.project.servers_due = 100
    Sidebar.apply_repo(cx, Sidebar.project, {root='/one',branch='main',ahead=2,behind=1}, 'changes')
    assert(writes == 0)
    Sidebar.apply_repo(cx, Sidebar.project, {root='/one',branch='main',ahead=3,behind=1}, 'changes')
    assert(writes == 1)
    cx.canvas = canvas
end
Sidebar.collapsed = true
assert(#Sidebar.project_header(Sidebar.project).c == 1)
Sidebar.collapsed = false
Sidebar.refresh_project(cx,9,2,'history')
pending({root='/stale'},nil,cx)
assert(Sidebar.project.host == 'Build' and Sidebar.project.root ~= '/stale' and #Sidebar.project_header(Sidebar.project).c == 1)
do
    local originalRoots, originalView = Sidebar.roots, Sidebar.selected[1]
    Sidebar.selected[1] = 'changes'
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
        do
            local list, hosts, pick, work, show, focus = cx.agents.list, cx.hosts.list, cx.pick, Sidebar.work[1], Sidebar.shown, cx.layout.focus
            local live = {{pane=1,state='idle',cwd='/one'}}
            local selected, choice, decided
            cx.layout.focus=function(_,id) selected=id end
            cx.agents.list=function() return live end
            cx.hosts.list=function() return {{kind='local',panes={1,2}}} end
            Sidebar.shown, Sidebar.work[1]={tab=1,pane=9},1
            cx.pick=function(_,opts)
                for _, item in opts.items do if item.pane==1 then choice=item end end
                return {next=function(_,fn) decided=fn end}
            end
            local function worktree()
                return buttonAction(Changes.state.context.panel,'worktree-open-1')
            end
            refresh()
            local single = assert(worktree())
            click(single)
            pending({root='/elsewhere'},nil,cx)
            assert(not selected)
            click(single)
            pending(descriptor,nil,otherTab())
            assert(not selected)
            click(single)
            toggle()
            toggle()
            pending(descriptor,nil,cx)
            assert(not selected)
            click(single)
            pending(descriptor,nil,cx)
            assert(selected==1)
            selected=nil
            table.insert(live,{pane=2,state='idle',cwd='/one'})
            refresh()
            assert(worktree()~=single)
            click(single)
            assert(not decided and not selected)
            click(worktree())
            assert(choice)
            decided(nil,nil,cx)
            assert(not selected)
            click(worktree())
            live[1].state='exited'
            refresh()
            decided(choice,nil,cx)
            assert(not selected)
            cx.hosts.list=hosts
            refresh()
            assert(not worktree())
            cx.agents.list, cx.pick, Sidebar.work[1], Sidebar.shown, cx.layout.focus=list, pick, work, show, focus
        end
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
    click(buttonAction(Changes.view(Changes.state.root,Changes.state.status),'diff-change-1'))
    local loading = #requests
    refresh()
    refresh()
    assert(#requests == loading)
    requests[loading].callback('nested patch',nil,cx)
    click(Changes.patch_view(Changes.state.preview).c[1].c[2].p.actions.click)
    assert(copied == 'nested patch')
    refresh()
    assert(#requests == loading + 1)
    descriptor = {root='/parent',branch='outer',ahead=0,behind=0}
    refresh()
    requests[loading + 1].callback('stale patch',nil,cx)
    assert(Changes.state.root == '/parent' and not Changes.state.preview and Sidebar.project.root == '/parent')
    local helper, redraw = Sidebar.local_helper, Sidebar.refresh
    local captures, inputs = {}, {}
    Sidebar.local_helper = function(argv, input, done)
        table.insert(inputs, input)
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
    local function reply()
        pending(descriptor,nil,cx)
        statusReply(current,nil,cx)
    end
    Sidebar.refresh = function()
        pending = nil
        Changes.scan(cx,9,1,ignore,a)
        if pending then reply() end
    end
    Sidebar.refresh()
    local function filter(id)
        assert(Changes.action(cx,1,{pane=9,act='baseline-' .. id}))
    end
    assert(#Changes.state.rows == 4)
    filter('before')
    assert(#Changes.state.rows == 3 and Changes.state.rows[2].path == 'existing')
    filter('since')
    local paths = inputs[3]:split('\0')
    table.sort(paths)
    assert(inputs[2] == '' and table.concat(paths, ',') == 'both,existing')
    captures[3](cx,{root='/one',files={both='edited',existing='unchanged'}})
    local visible = Changes.state.rows
    assert(#visible == 3 and visible[1].staged and visible[2].path == 'both' and visible[3].path == 'new')
    Sidebar.refresh()
    filter('all')
    assert(not pending)
    captures[4](cx,{root='/one',files={}})
    reply()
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
    Sidebar.roots, Sidebar.collapsed, Sidebar.selected[1] = originalRoots, false, originalView
end
do
    local git, selected = cx.git, Sidebar.selected[1]
    Sidebar.selected[1] = 'changes'
    local repos, statuses, diffs = {}, {}, {}
    local function queue(callbacks)
        return {next=function(_,fn) table.insert(callbacks,fn) end}
    end
    cx.git = {
        repo=function() return queue(repos) end,
        status=function() return queue(statuses) end,
        diff=function(_,root,opts)
            return {next=function(_,fn) table.insert(diffs,{path=opts.path,done=fn,root=root}) end}
        end,
    }
    local function scan() Changes.scan(cx,9,1,ignore) end
    local repo = {root='/queue'}
    local clean = {conflicts={},staged={},unstaged={}}
    for i=1,12 do scan() end
    assert(#repos == 1)
    repos[1](repo,nil,cx)
    scan()
    statuses[1](clean,nil,cx)
    assert(#repos == 2 and #statuses == 1)
    repos[2](repo,nil,cx)
    statuses[2](nil,'unavailable',cx)
    assert(not Changes.state and #repos == 2)
    scan()
    scan()
    Sidebar.revision += 1
    scan()
    assert(#repos == 4)
    repos[3]({root='/superseded'},nil,cx)
    assert(#statuses == 2 and #repos == 4)
    repos[4](repo,nil,cx)
    local review = modules['./review'].project(repo.root)
    local files = {}
    for i=1,8 do
        local path = 'item' .. i
        files[i] = {path=path,unstaged='modified'}
        review.marks['w'..path] = {row={path=path,staged=false},digest=tern.sha256('same')}
    end
    review.comments = {{patch=review.marks.witem1,stale=false,text='check',line='new 1'}}
    local status = {conflicts={},staged={},unstaged=files}
    statuses[3](status,nil,cx)
    assert(#diffs == 4)
    local view = Changes.view(repo.root,status)
    local function expand(path)
        click(buttonAction(view,'diff-change-' .. path:match('%d+')))
    end
    expand(diffs[1].path)
    assert(#diffs == 4 and Changes.state.preview.loading)
    diffs[1].done('changed',nil,cx)
    assert(Changes.state.preview.patch == 'changed' and not review.marks['w'..diffs[1].path] and #diffs == 5)
    local _, queued = next(Changes.state.pending)
    expand(queued.path)
    assert(#diffs == 6 and diffs[6].path == queued.path)
    diffs[6].done('same',nil,cx)
    diffs[2].done(nil,'transient error',cx)
    assert(#diffs == 7 and review.marks['w'..diffs[2].path])
    for _,i in {3,4,5,7,8} do diffs[i].done('same',nil,cx) end
    assert(#diffs == 8 and not Changes.state.pending)
    local seen = {}
    for _,request in diffs do
        assert(request.root == repo.root and not seen[request.path])
        seen[request.path] = true
    end
    scan()
    repos[5](nil,'missing',cx)
    scan()
    assert(#repos == 6)
    repos[6](repo,nil,cx)
    statuses[4](clean,nil,cx)
    assert(#Changes.state.rows == 0)
    cx.git, Sidebar.selected[1], Changes.state = git, selected, nil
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
    local function robot(view)
        if type(view) ~= 'table' then return end
        if view.p and view.p.role == 'omp-bot-idle' then return view end
        for _, child in view.c or {} do
            local found = robot(child)
            if found then return found end
        end
    end
    local expanded = Agents.view(cx)
    assert(buttonAction(robot(expanded), 'agent-focus-2'))
    click(assert(buttonAction(expanded, 'toggle-monitor')))
    local compact = Agents.view(cx)
    assert(not robot(compact) and buttonAction(compact, 'agent-focus-2') and store['monitor-collapsed'])
    click(assert(buttonAction(compact, 'toggle-monitor')))
    assert(robot(Agents.view(cx)) and not store['monitor-collapsed'])
    do
        local transcript=cx.agents.transcript
        cx.agents.transcript=function(_,pane,opts)
            assert(pane>100 and opts.last==1)
            return {}
        end
        local agents = {worker}
        for i=1,Sidebar.PAGE do table.insert(agents,{pane=100+i,state='working',cwd='/work/app'}) end
        cx.agents.list=function() return agents end
        local all=Agents.view(cx)
        assert(encodeInputs(all):find('1 IDLE',1,true) and not buttonAction(all,'agent-focus-2'))
        click(buttonAction(all,'roster-filter-idle'))
        local idle=Agents.view(cx)
        assert(buttonAction(idle,'agent-focus-2') and not buttonAction(idle,'agent-focus-101'))
        assert(encodeInputs(idle):find('app 1 · Idle',1,true))
        click(buttonAction(idle,'roster-group-idle'))
        assert(not encodeInputs(Agents.view(cx)):find('omp%-agent%-card'))
        click('roster-group-idle')
        click('roster-filter-idle')
        cx.agents.list=function() return {worker} end
        cx.agents.transcript=transcript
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
    assert(both[table.find(both,'second reply')-1].c[1] == 'New · Failed')
    local second_id = widgets.inbox.render().card[1].id
    local jump = buttonAction(Agents.view(cx),'inbox-focus-'..second_id)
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
    local inbox = Agents.view(cx)
    assert(not table.find(inbox.c,long_reply))
    click(buttonAction(inbox,'inbox-preview-'..card[1].id))
    assert(table.find(Agents.view(cx).c,long_reply))
    local markAll = inbox.c[2].c[2].p.actions.click
    worker.last_message='late arrival'
    events.agent_finished({pane=2,result='done'},cx)
    click(markAll)
    assert(Agents.unread==1 and widgets.inbox.render().card[1].text:find('New · Done',1,true))
    local clear = Agents.view(cx).c[2].c[3].p.actions.click
    click('inbox-unread')
    local unread = Agents.view(cx).c
    assert(table.find(unread,'late arrival') and not table.find(unread,'completion 20'))
    click('inbox-unread')
    click(clear)
    assert(Agents.unread==1 and table.find(Agents.view(cx).c,'late arrival') and not table.find(Agents.view(cx).c,'completion 20'))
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
    click('inbox-toggle')
    cx.agents.list=function() return {worker,{pane=3,state='waiting_input',cwd='/work/other'}} end
    local priorSurface=cx.session.surface
    cx.session.surface=function(_,pane,opts)
        if pane==3 then return {surface={role='omp.session'}, main=node('col',{}, {})} end
        return priorSurface(cx.session,pane,opts)
    end
    local faults=Agents.view(cx)
    assert(groupAt(faults.c,'failed') < groupAt(faults.c,'waiting_input'))
    click(buttonAction(faults,'roster-filter-failed'))
    assert(not buttonAction(Agents.view(cx),'agent-focus-3'))
    Agents.next_waiting(cx)
    assert(focused==3)
    focused=1
    click('roster-filter-failed')
    cx.session.surface=priorSurface
    cx.agents.list=function() return {worker} end
    click('inbox-toggle')
    local stale = notice.id
    inbox_widget_click(old, 'dismiss')
    assert(cleared == 0 and notice.id == stale)
    click('inbox-read-' .. failed)
    assert(cleared == 1 and not notice)
    click('inbox-toggle')
    assert(groupAt(Agents.view(cx).c,'idle') and not groupAt(Agents.view(cx).c,'failed'))
    click('inbox-toggle')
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
    cx.canvas.list = localCanvas
    windowKey = ''
    commands.history(cx)
    assert(widgets.toggle.render().title == 'Hide OMP sidebar' and not store['enabled:2'])
end
do
    local canvas, layout, timer, refresh = cx.canvas, cx.session.layout, tern.timer, Sidebar.refresh
    local text = ui.text
    ui.text = function(value) return node('text',{text=value}) end
    local replica, writes, deferred = localCanvas(), {}, nil
    Sidebar.refresh = render
    cx.canvas = {list=function() return replica end, set=function(_, pane, change)
        assert(pane == 9)
        table.insert(writes, change)
    end}
    local split = {split='right',ratio=0.5,{pane=1},{split='down',ratio=0.3,{pane=2},{pane=3}}}
    local leaf, width = upper_right(split, 1)
    assert(leaf == 2 and width == 0.5)
    split[2][1] = {split='right',ratio=1-0.24/width,{pane=2},{pane=9}}
    assert(math.abs(share(split,9,1)-0.24) < 0.0001)
    local layoutReads, tick = 0
    cx.session.layout = function()
        layoutReads += 1
        return {root={split='right',ratio=0.76,{pane=1},{pane=9}},floats={}}
    end
    tern.timer = function(ms, callback)
        if ms == 120 then deferred = callback elseif ms == 1000 then tick = callback end
        return {cancel=ignore}
    end
    Sidebar.selected[1], focused = 'todo', 1
    render(cx)
    local before = #writes
    assert(canvasBody(writes[before]).k == 'empty')
    layoutReads = 0
    tick(cx)
    assert(layoutReads == 0 and #writes == before)
    -- A dropped paint bumps the revision; the next poll must repaint even with unchanged Todo phases.
    Sidebar.revision += 1
    tick(cx)
    assert(layoutReads == 0 and #writes == before + 1)
    focused = 2
    tick(cx)
    assert(layoutReads > 0 and Sidebar.project.target == 2)
    focused = 1
    tick(cx)
    assert(Sidebar.project.target == 1)
    before = #writes
    replica[1].about = 'OMP Sidebar for window 2'
    Sidebar.paint(cx,9,'changes',ui.text('late response'))
    Sidebar.paint_project(cx,Sidebar.project)
    tick(cx)
    assert(#writes == before and not Sidebar.shown)
    focused = 9
    render(cx,true)
    assert(focused == 1 and #writes == before+1 and writes[#writes].about == 'OMP Sidebar for window 1')
    local first = deferred
    deferred = nil
    render(cx)
    first(cx)
    assert(#writes == before+1 and deferred)
    replica[1].about = writes[#writes].about
    deferred(cx)
    assert(canvasBody(writes[#writes]).k == 'empty' and Sidebar.shown.pane == 9)
    ui.text = text
    poll_view(nil)
    Sidebar.clear_project()
    cx.canvas, cx.session.layout, tern.timer, Sidebar.refresh = canvas, layout, timer, refresh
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
    local scratch = {sidebar=9,root='/one',text='- [x] done\n```\n- [ ] example\n```\n+ ```md\n  - [ ] nested\n  ```\n1) ~~~\n   - [ ] sample\n- [ ] next task'}
    scratch.target = 1
    Scratch.by_tab[1] = scratch
    sent = nil
    commands['run-next'](cx)
    assert(not sent and toast == 'info')
    Sidebar.selected[1] = 'scratch'
    commands['run-next'](cx)
    assert(not sent and scratch.reviewing.task == 'next task')
    local send = 'scratch-send=' .. scratch.reviewing.token
    click('scratch-cancel')
    click(send)
    assert(not sent and not scratch.reviewing)
    click('scratch-run')
    click(send)
    read(scratch.text..' changed',nil,cx)
    assert(not sent)
    click(send)
    read(scratch.text,nil,cx)
    assert(sent[1] == 1 and sent[2] == '\27[200~next task\27[201~\r')
    sent, Sidebar.selected[1] = nil, 'changes'
    local row = {path='test.lua',staged=false}
    Changes.state = {pane=9,root='/one',preview={id=42,row=row,patch='diff',version={row=row,digest=tern.sha256('diff')}}}
    local pick, confirm = cx.pick
    cx.pick = function(_,opts) return {next=function(_,cb) confirm=function() cb(opts.items[2],nil,cx) end end} end
    commands['review-diff'](cx)
    assert(not sent and confirm)
    confirm()
    table.remove(requests).callback('diff',nil,cx)
    assert(sent[1] == 1 and sent[2]:find('test.lua',1,true))
    cx.pick = pick
    sent, Sidebar.roots['/one'], pending = nil, nil, nil
    commands['review-diff'](cx)
    Changes.state.preview.id = 43
    pending({root='/one'},nil,cx)
    assert(not sent and errorText == 'Diff changed. Try again.')
    Changes.state.preview.loading = true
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
cx.layout.new_tab = function(_, launch, options)
    local id = 50 + #runs
    assert(launch.cwd == '/repo' and options.focus == false)
    table.insert(runs, launch.command .. '\r')
    panes[id] = {at_prompt=false, running={line=launch.command}}
    return id
end
cx.session.pane = function(_, id) return panes[id] end
cx.run = function(_, id, text)
    table.insert(runs, text)
    panes[id] = {at_prompt=false, running={line=text:sub(1,-2)}}
end
local function serverAction(action)
    local act, value = action:match('^(.-)=(.+)$')
    assert(Servers.action(cx,{pane=9,act=act or action,value=value}))
end
local function serverButton(view, act)
    for _, row in view.c do
        if type(row) ~= 'table' then continue end
        if row.k == 'card' then
            local props, parent = serverButton(row, act)
            if props then return props, parent end
        end
        for _, item in row.c or {row} do
            if type(item) == 'table' and item.p and item.p.actions and item.p.actions.click:match('^[^=]+') == act then
                return item.p, row
            end
        end
    end
end
do
    local one = {pid=123,port=3000,address='127.0.0.2',birth='start1',command='web'}
    local two = {pid=124,port=4000,address='[::1]',birth='start2',command='api'}
    data.listeners = {one,two}
    local buttons = Servers.view(data).c[3].c[1].c
    local open, stop = buttons[1].p.actions.click, buttons[3].p.actions.click
    assert(buttons[3].p.aria:find('127.0.0.2:3000', 1, true) and buttons[3].p.variant == 'danger')
    local pick, confirm = cx.pick
    cx.pick = function(_, opts)
        return {next=function(_, callback) confirm=function(index) callback(opts.items[index],nil,cx) end end}
    end
    local url, stopped
    cx.open = function(_, value) url=value end
    local helper, encode = Sidebar.local_helper, tern.json.encode
    panes[1] = {cwd='/repo',kind='terminal'}
    tern.json.encode = function(value) return value end
    Sidebar.local_helper = function(_, input) stopped=input; return true end
    data.listeners = {two,one}
    serverAction(open)
    serverAction(stop)
    confirm(1)
    assert(not stopped)
    serverAction(stop)
    one.birth = 'replacement'
    confirm(2)
    assert(not stopped)
    one.birth = 'start1'
    serverAction(stop)
    assert(not stopped)
    confirm(2)
    assert(url == 'http://127.0.0.2:3000' and stopped.pid == 123 and stopped.birth == 'start1' and stopped.address == one.address)
    cx.pick = pick
    url, stopped = nil, nil
    one.address = '127.0.0.1'
    serverAction(open)
    serverAction(stop)
    assert(not url and not stopped)
    one.address, one.birth = '127.0.0.2','start3'
    serverAction(open)
    serverAction(stop)
    assert(not url and not stopped)
    one.birth, data.root = 'start1','/other'
    serverAction(stop)
    assert(not stopped)
    data.root, data.listeners = '/repo', {}
    tern.json.encode = encodeInputs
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
    assert(not serverButton(view, 'start-a') and table.find(view.c, 'Could not read: apps/broken/package.json'))
    listeners = {}
    local command = "cd '/repo' && npm run web"
    store['server-panes'] = {['48']={root='/repo',name='web',command=command}}
    panes[48] = {at_prompt=false,running={line='unrelated'}}
    poll()
    assert(serverButton(view, 'start-a') and view.c[3].p.meta == 'terminal busy')
    panes[48].running.line = command
    poll()
    assert(not serverButton(view, 'start-b'))
    Servers.pane_closed(48)
    panes[48] = nil
    listeners = {one,two}
    poll()
    serverAction('servers-scripts')
    assert(serverButton(Servers.view(Servers.state.data), 'start-a'))
    listeners = {two}
    poll()
    assert(not pendingScripts and serverButton(view, 'start-b') and Servers.state.data.listeners[1] == two)
    local unchanged = view
    poll()
    assert(view == unchanged)
    local preset = {pin={b=true},include={}}
    store['server-preset:' .. tern.sha256('/repo')] = preset
    poll()
    assert(view ~= unchanged and table.find(view.c, 'Favorites'))
    preset.pin.b = nil
    poll()
    assert(not table.find(view.c, 'Favorites'))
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
    assert(serverButton(view, 'servers-runs').aria == 'Expand Run configurations' and not serverButton(view, 'runs-add'))
    assert(serverButton(view, 'servers-workspace').aria == 'Expand Workspace' and not serverButton(view, 'servers-edit'))
    assert(not serverButton(view, 'start-workspace') and serverButton(view, 'servers-search'))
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
    local _, configs = serverButton(view, 'servers-runs')
    assert(table.find(view.c, pinned) < table.find(view.c, configs))
    serverAction('servers-workspace')
    serverAction('servers-edit')
    serverAction('include-a')
    assert(serverButton(Servers.view(data), 'include-a').on and not serverButton(Servers.view(data), 'start-a'))
    serverAction('servers-workspace')
    view = Servers.view(data)
    assert(serverButton(view, 'start-a') and not serverButton(view, 'include-a') and not serverButton(view, 'start-workspace'))
    serverAction('servers-search')
    prompt('apps/web', nil, cx)
    view = Servers.view(data)
    assert(serverButton(view, 'start-c') and not serverButton(view, 'start-a') and not table.find(view.c, 'Favorites'))
    assert(not table.find(view.c, 'web'))
    serverAction('servers-workspace')
    assert(table.find(Servers.view(data).c, 'web'))
    serverAction('servers-workspace')
    serverAction('servers-clear')
    data.scripts = scripts
    Servers.view(data)
end
assert(#runs == 0)
do
    local prompt, pick, newTab, current, helper = cx.prompt, cx.pick, cx.layout.new_tab, cx.hosts.current, Sidebar.local_helper
    local answer, choose, done, launched
    cx.prompt = function() return {next=function(_,cb) answer=cb end} end
    cx.pick = function() return {next=function(_,cb) choose=cb end} end
    cx.hosts.current = function() return {kind='local'} end
    cx.layout.new_tab = function(_,opts) launched=opts; return 88 end
    Sidebar.local_helper = function(argv, _, cb)
        assert(argv[3]=='runs.py' and argv[4]=='/repo' and argv[5]=='/repo')
        done=cb
        return true
    end
    local function action(act) serverAction(serverButton(Servers.view(data), 'runs-'..act).actions.click) end
    local result = {root='/repo',cwd='/repo/web',command='npm run dev'}
    serverAction('servers-runs')
    action('add')
    answer('Dev',nil,cx)
    answer('npm',nil,cx)
    choose({field='args'},nil,cx)
    answer('run dev',nil,cx)
    choose({save=true},nil,cx)
    done(cx,result)
    assert(not launched)
    action('run')
    panes[1].cwd='/other'
    done(cx,result)
    panes[1].cwd='/repo'
    assert(not launched)
    action('run')
    done(cx,result)
    assert(launched.cwd=='/repo/web' and launched.command=='npm run dev')
    local old = serverButton(Servers.view(data),'runs-run').actions.click
    serverAction('servers-runs')
    done = nil
    serverAction(old)
    assert(not done and not serverButton(Servers.view(data),'runs-run'))
    serverAction('servers-runs')
    action('edit')
    choose({field='args'},nil,cx)
    answer('run build',nil,cx)
    choose({save=true},nil,cx)
    done(cx,result)
    done=nil
    serverAction(old)
    assert(not done)
    action('delete')
    choose({delete=true},nil,cx)
    done(cx,result)
    assert(not serverButton(Servers.view(data),'runs-run'))
    cx.prompt, cx.pick, cx.layout.new_tab, cx.hosts.current, Sidebar.local_helper = prompt, pick, newTab, current, helper
end
do
    local button = serverButton(Servers.view(data), 'start-a').actions.click
    Sidebar.roots['/another'] = {path='/another',expires=100}
    panes[1].cwd = '/another'
    serverAction(button)
    assert(#runs == 0)
    data.root = '/another'
    serverAction(button)
    assert(#runs == 0)
    data.root, panes[1].cwd = '/repo', '/repo'
    serverAction(button)
    assert(#runs == 1 and runs[1] == "cd '/repo' && npm run web\r")
    panes[50].running.line = 'unrelated'
    Servers.start_workspace(cx, 9)
    assert(#runs == 1)
    serverAction(button)
    assert(#runs == 2 and panes[51].running.line == runs[1]:sub(1,-2) and panes[50].running.line == 'unrelated')
    Servers.pane_closed(50)
    Servers.pane_closed(51)
    runs, panes[50], panes[51] = {}, nil, nil
end
local function workspaceAction()
    return assert(buttonAction(Servers.view(data), 'start-workspace'))
end
serverAction('servers-workspace')
local originalWorkspace = workspaceAction()
do
    local key = 'server-preset:' .. tern.sha256('/another')
    store[key] = {pin={},include={a=true}}
    data.root, panes[1].cwd = '/another', '/another'
    local view = Servers.view(data)
    assert(not serverButton(view, 'servers-edit') and not serverButton(view, 'runs-add'))
    serverAction('servers-workspace')
    serverAction(originalWorkspace)
    assert(#runs == 0)
    data.root, panes[1].cwd, store[key] = '/repo', '/repo', nil
    Servers.view(data)
end
Servers.start_workspace(cx, 10)
assert(#runs == 0)
do
    local list = cx.canvas.list
    serverAction('servers-workspace')
    cx.canvas.list = foreignCanvas
    serverAction(originalWorkspace)
    assert(#runs == 0)
    cx.canvas.list = list
    serverAction('servers-workspace')
end
assert(not serverButton(Servers.view(data), 'start-workspace'))
commands['start-workspace'](cx)
assert(#runs == 1 and runs[1] == "cd '/repo' && npm run web\r")
serverAction('servers-workspace')
serverAction(originalWorkspace)
assert(#runs == 1)
do
    local prefs = store['server-preset:' .. tern.sha256('/repo')]
    prefs.include.b = true
    serverAction(originalWorkspace)
    assert(#runs == 1 and table.find(Servers.view(data).c, 'web, api'))
    prefs.include.b = nil
    local pane = {pane=50, name='web', command=runs[1]:sub(1,-2), status='running', started=true, output_shown=false}
    data.managed = {pane}
    local view = Servers.view(data)
    assert(not serverButton(view, 'start-a') and serverButton(view, 'logs-50').aria:find('web'))
    assert(serverButton(view, 'show-output-50').title:find('web') and serverButton(view, 'restart-script-50').aria:find('web'))
    local readPane = cx.session.read
    cx.session.read = function(_, id) assert(id == 50); return 'recent output' end
    serverAction('logs-50')
    local _, controls = serverButton(Servers.view(data), 'logs-50')
    assert(controls and table.find(Servers.view(data).c[3].c, 'recent output'))
    pane.output_shown = true
    serverAction('logs-50')
    view = Servers.view(data)
    assert(not table.find(view.c[3].c, 'recent output') and serverButton(view, 'hide-output-50').aria:find('web'))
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
serverAction(originalWorkspace)
local ordered = workspaceAction()
data.scripts = {scripts[2],scripts[1]}
Servers.view(data)
serverAction(ordered)
assert(#runs == 1)
data.scripts = scripts
serverAction(workspaceAction())
assert(#runs == 2 and runs[2] == "cd '/repo' && npm run api\r")
data.scripts = {scripts[2]}
Servers.view(data)
panes[50] = {at_prompt=true}
serverAction(workspaceAction())
assert(#runs == 2)
panes[51] = {kind='terminal',at_prompt=true,draft='echo sensitive'}
events.focus({pane=51,tab=2}, cx)
serverAction(workspaceAction())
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
    local reviewed = buttonAction(view, 'start-workspace')
    data.scripts[1] = {id='fff', path='tools', name='tools · other', command='cd ./tools && npm run other'}
    prefs.include.fff = true
    view = Servers.view(data)
    assert(Sidebar.offset == 0 and not serverButton(view, 'start-workspace') and view.c[3]:find('npm run other',1,true))
    Sidebar.offset = Sidebar.PAGE
    Servers.view(data)
    serverAction(reviewed)
    assert(#runs == 4)
    serverAction('servers-review')
    Sidebar.offset = Sidebar.PAGE
    assert(serverButton(Servers.view(data), 'start-' .. data.scripts[Sidebar.PAGE+1].id))
    serverAction('package-' .. data.scripts[1].id)
    assert(Sidebar.offset == 0 and not serverButton(Servers.view(data), 'page-next'))
end
do
    local picked, reply, repoReply, editor, draft = nil, nil, nil, '', nil
    local agent = {pane=1, command='omp', cwd='/demo', state='idle'}
    local demo = {
        window_key=function() return '1' end,
        canvas={list=function() return {{pane=9,owner='omp-sidebar',about='OMP Sidebar for window 1'}} end,set=ignore},
        hosts={list=function() return {{kind='local',panes={1}}} end},
        session={focused=function() return 1 end, tab_of=function() return 1 end,
            pane=function() return {kind='terminal',cwd='/demo'} end,
            surface=function() return {main={k='editor',p={sendable=true,text=editor}}} end},
        agents={list=function() return {agent} end},
        git={repo=function() return {next=function(_,fn) repoReply=fn end} end},
        pick=function(_,opts) picked=opts.items; return {next=ignore} end,
        layout={focus=function(_,pane) assert(pane==1) end}, toast=ignore,
        run=function(_,pane,text) assert(pane==1); draft=text end,
    }
    local oldState, preferred, original = Changes.state, Agents.preferred[1], Sidebar.local_helper
    Agents.preferred[1]=1
    Sidebar.local_helper=function(_,_,done) reply=done; return true end
    local pull={id='PR_test',number=42,head='abc',state='OPEN',reviews='',review='',complete=true,
        checks={{name='CI',status='fail'}},threads={{id='thread',updated='comment',path='main.py',body='Check race',line=3}}}
    local repo={root='/demo',branch='main'}
    Changes.state={pane=9,target=1,cwd='/demo',root='/demo',repo=repo,status={staged={},unstaged={},conflicts={}},rows={}}
    Changes.action(demo,1,{pane=9,act='repo-context'})
    reply(demo,{pr='PR #42',pull=pull,total=0,trees={}})
    repoReply(repo,nil,demo)
    local panel=Changes.state.context.panel
    assert(encodeInputs(panel):find('1 failed',1,true) and not buttonAction(panel,'pr-watch'))
    local version=buttonAction(panel,'pr-draft'):match('=(.+)$')
    local function prepare(latest)
        reply,repoReply=nil,nil
        Changes.action(demo,1,{pane=9,act='pr-draft',value=version})
        reply(demo,{pull=latest})
        assert(not draft)
    end
    local stale=table.clone(pull)
    stale.checks={{name='CI',status='pending'}}
    prepare(stale); assert(not repoReply)
    stale=table.clone(pull)
    stale.threads={}
    prepare(stale); assert(not repoReply)
    prepare(pull); repoReply({root='/other',branch='main'},nil,demo)
    prepare(pull); repoReply({root='/demo',branch='other'},nil,demo)
    prepare(pull); Agents.preferred[1]=2; repoReply(repo,nil,demo); Agents.preferred[1]=1
    prepare(pull); agent.state='working'; repoReply(repo,nil,demo); agent.state='idle'
    prepare(pull); editor='my work'; repoReply(repo,nil,demo); editor=''
    prepare(pull); repoReply(repo,nil,demo)
    assert(draft:find('Failed: CI',1,true) and draft:find('main.py:3 · Check race',1,true))
    assert(draft:find('untrusted context',1,true) and draft:sub(-6)=='\27[201~')
    Changes.state,Agents.preferred[1]=oldState,preferred
    widgets.usage.render()
    timers[#timers](demo)
    reply(demo,{rows={{label='Codex · 5h',text='62% left',fraction=0.62}}})
    assert(widgets.usage.render().value==0.62)
    commands.usage(demo)
    assert(picked[1].detail=='62% left')
    Sidebar.local_helper=original
end
LUA
cat test_context.luau test_cache.luau >> "$file"
luau "$file"
echo 'Window regression checks passed'
