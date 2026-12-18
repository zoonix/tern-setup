-- Included by test_window.sh after the window and its fixture have loaded.
do
    local file={path='same.lua',staged='added',unstaged='modified'}
    local view,rows=Changes.view('/demo',{conflicts={{path='merge.lua',conflict='both modified'}},
        staged={file},unstaged={file,{path='new.lua',unstaged='untracked'}}})
    local function status(index,code,label)
        for _, row in view.c do
            if buttonAction(row,'diff-change-'..index) then
                local facts=row.c[2].c
                assert(facts[1].p.text==code and facts[2].p.aria:find(label,1,true))
                return
            end
        end
        error('Missing change: '..label)
    end
    status(1,'!','Conflicts · both modified · merge.lua')
    status(2,'A','Staged · added · same.lua')
    status(3,'M','Unstaged · modified · same.lua')
    status(4,'?','Unstaged · untracked · new.lua')
    assert(rows[2].staged and not rows[3].staged)
end

do
    local capture = modules['./review_selection']
    local file = {kind='file',path='/one/demo.txt',dirty=true}
    local kind, selected, pending, draft, notice = 'terminal'
    local source = {
        session = {
            focused = function() return 1 end, tab_of = function() return 3 end,
            pane = function(_, id) assert(id == 1); return {kind=kind, path=file.path} end,
            selection = function(_, id) assert(id == 1 and kind ~= 'file'); return selected end,
            read = function(_, id) assert(id == 1 and kind == 'file'); return file end,
        },
        hosts = {list=function() return {{kind='local',panes={1}}} end},
        docs = {read = function(_, path)
            assert(path == file.path)
            return {next=function(_, fn) pending=fn end}
        end},
        toast = function(_, _, text) notice=text end,
    }
    local function review()
        pending, draft, notice = nil, nil, nil
        capture(source, 1, function(_, prompt) draft=prompt end)
    end
    local excerpt = '  first\n\tsecond  '
    selected = {pane=1,kind=kind,text=excerpt}
    review(); assert(draft:sub(-#excerpt) == excerpt and draft:find('terminal',1,true))
    kind, selected.kind = 'agent', 'agent'
    review(); assert(draft:sub(-#excerpt) == excerpt and draft:find('chat',1,true))
    selected.chars_clipped = true
    review(); assert(not draft and notice)
    selected = nil
    review(); assert(not draft and notice)

    kind = 'file'
    local prefix, fragment = 'café ', '你好\r\n  unsaved'
    file.selection = {anchor=#prefix+#fragment,head=#prefix}
    file.chars_clipped = true -- the metadata read omits text; docs:read supplies the live buffer
    local buffer = prefix .. fragment .. ' suffix'
    review(); pending(buffer,nil,source)
    assert(draft:find(file.path,1,true) and draft:sub(-#fragment) == fragment)
    review(); pending(prefix,nil,source)
    assert(not draft and notice)
    review(); file.selection.head = 0; pending(buffer,nil,source)
    assert(not draft and notice)
    file.selection.anchor = 64001
    review(); assert(not pending and not draft and notice)
    file.selection.anchor = 5
    source.hosts.list = function() return {{kind='remote',panes={1}}} end
    review(); assert(not pending and not draft and notice)
end

do
    local Handoff = require('./handoff')
    local source = {pane=51, state='idle', command='omp', cwd='/one'}
    local target = {pane=52, state='idle', command='python3 checkpoints.py launch', cwd='/two'}
    local tabs = {[51]=71,[52]=72,[53]=72,[54]=73,[55]=72}
    local machine = {id=1,panes={51,52,53,55}}
    local input, pick, rows, sent, focused, draft
    local messages = {
        {role='user',text='earlier'}, {role='assistant',text='earlier reply'},
        {role='user',text='fix this\nwith tests'},
        {role='assistant',text='final '..string.rep('é',5000),tools={{text='secret'}}},
    }
    local other = {{role='user',text='same'}, {role='assistant',text='before'}}
    local ctx = {
        agents={list=function() return {source,target,
            {pane=53,state='working',command='omp',cwd='/two'},
            {pane=54,state='idle',command='omp',cwd='/two'},
            {pane=55,state='idle',command='other',cwd='/two'}} end,
            transcript=function(_,id) return if id==51 then messages elseif id==52 then other else {} end},
        session={focused=function() return 51 end,tab_of=function(_,id) return tabs[id] end,
            pane=function(_,id) return {cwd=if id==51 then '/one' else '/two'} end,
            surface=function() return {main={k='editor',p={sendable=true,text=draft or ''}}} end},
        hosts={current=function() return machine end},
        prompt=function() return {next=function(_,fn) input=fn end} end,
        pick=function(_,opts) rows=opts.items; return {next=function(_,fn) pick=fn end} end,
        run=function(_,id,text) sent={id,text} end, toast=ignore,
        layout={focus=function(_,id) focused=id end},
    }
    Agents.preferred[71],Agents.preferred[72]=51,53
    Handoff.start(ctx,source)
    messages[4].text='changed reply'
    input('continue',nil,ctx)
    assert(not pick)
    messages[4].text='final '..string.rep('é',5000)
    local function open()
        Handoff.start(ctx,source)
        input('continue',nil,ctx)
        assert(#rows==1 and rows[1].pane==52 and rows[1].label:find('two') and rows[1].label:find('52'))
    end
    local function reject()
        pick(rows[1],nil,ctx)
        assert(not sent and not focused and Agents.preferred[72]==53)
    end
    open(); other[2].text='resumed'; reject()
    open(); tabs[52]=73; reject(); tabs[52]=72
    open(); target.state='working'; reject(); target.state='idle'
    open(); machine.panes={51,53,55}; reject(); machine.panes={51,52,53,55}
    open(); Agents.preferred[71]=53; reject(); Agents.preferred[71]=51
    open(); draft='keep me'; reject(); draft=nil
    open(); pick(rows[1],nil,ctx)
    assert(sent[1]==52 and focused==52 and Agents.preferred[72]==52 and Agents.preferred[71]==51)
    local text=sent[2]
    assert(text:sub(1,6)=='\27[200~' and text:sub(-6)=='\27[201~' and text:find('continue') and text:find('/one'))
    assert(text:find('fix this\nwith tests') and text:find('final') and not text:find('secret') and not text:find('earlier'))
    assert(#text<9000 and utf8.len(text))
    sent,focused=nil,nil
    Handoff.choose(ctx,'review\nthis',nil)
    pick(rows[1],nil,ctx)
    assert(focused==51 and sent[2]=='\27[200~review\nthis\27[201~')
    Agents.preferred[71],Agents.preferred[72]=nil,nil
end

do
    local checkpoints = require('./checkpoints')
    assert(Agents.reply_text('Initial plan\n·\n2 tok this turn')=='Initial plan')
    local active, answer, choose, done, shown, opened = true
    local original, root = Sidebar.local_helper, Sidebar.project_root
    local ctx
    ctx = {
        prompt=function() return {next=function(_,fn) answer=fn end} end,
        pick=function(_,opts) return {next=function(_,fn) choose=function(i) fn(opts.items[i],nil,ctx) end end} end,
        toast=ignore,
    }
    Sidebar.project_root=function(current,_,callback) callback(current,'/demo') end
    Sidebar.local_helper=function(_,_,callback) done=callback; return true end
    local function start(text)
        checkpoints(ctx,5,'/demo',function() return active end,
            function(_,message) shown=message end,function(_,result) opened=result.command end,text,true)
    end
    local mark={root='/demo',session='one',role='user',token='verified'}
    local key='history-checkpoints:'..tern.sha256('/demo')
    start('Plan'); answer('Before edits',nil,ctx)
    active=false; done(ctx,mark); assert(not store[key])
    active=true; start('Plan'); answer('Before edits',nil,ctx); done(ctx,mark)
    assert(store[key][1].name=='Before edits' and not encodeInputs(store[key]):find('Plan'))
    start(); choose(1); choose(1); done(ctx,{root='/demo',text='Plan'})
    assert(shown=='Plan')
    start(); choose(1); choose(2)
    active=false; done(ctx,{root='/demo',command='wrong'}); assert(not opened)
    active=true; start(); choose(1); choose(2); done(ctx,{root='/demo',command='fork'})
    assert(opened=='fork')
    start(); choose(1); choose(3); assert(not store[key])
    Sidebar.local_helper,Sidebar.project_root=original,root
end

