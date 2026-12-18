-- Included by test_window.sh after test_context.luau.
do
    local meter, render = require('./cache'), widgets.cache.render
    local helper, base = Sidebar.local_helper, #timers
    local pane = {pane=97, state='idle', command='omp', cwd='/demo'}
    local localHost = {kind='local',panes={97}}
    local text, picked, notice, reply = 'start'
    local ctx = {
        agents={list=function() return {pane} end,
            transcript=function() return {{role='user',text=text}} end},
        session={focused=function() return 98 end, tab_of=function() return 93 end,
            pane=function() return {cwd='/demo'} end},
        hosts={list=function() return {localHost} end},
        toast=function(_,_,msg) notice=msg end,
        pick=function(_,opts) picked=opts.items end,
    }
    Agents.preferred[93]=97
    Sidebar.local_helper=function(argv,input,done)
        assert(argv[2]=='cache.py' and argv[3]=='97' and input=='')
        reply=done
        return true
    end
    local result={rows={{label='Reused',text='75 of 100 input tokens'}}, text='75% cached',
        fraction=.75, warning='May expire soon'}
    commands.cache(ctx)
    text='resumed'
    reply(ctx,result)
    assert(not picked and notice and not render().value)
    commands.cache(ctx)
    local old=reply
    meter.invalidate(97)
    render(); table.remove(timers)(ctx)
    reply(ctx,result)
    old(ctx,{})
    assert(not picked and render().value==.75 and render().tone=='warn')
    reply=nil
    table.remove(timers)(ctx)
    assert(not reply) -- removing the widget does not start a new inspection
    commands.cache(ctx)
    reply(ctx,result)
    assert(picked[1].detail=='75 of 100 input tokens')
    picked,notice,reply=nil,nil,nil
    localHost.kind='remote'
    commands.cache(ctx)
    assert(not picked and not reply and notice)
    meter.invalidate()
    Sidebar.local_helper,Agents.preferred[93]=helper,nil
    while #timers>base do table.remove(timers) end
end
