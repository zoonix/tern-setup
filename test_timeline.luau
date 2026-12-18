-- Included by test_window.sh after test_context.luau.
do
    local timeline = require('./timeline')
    local roots, helper = Sidebar.roots, Sidebar.local_helper
    local focused, callback, picker, toast = 81
    local project = '/timeline'
    local folders = {[81]=project,[82]=project..'/lib',[83]=project,[84]=project..'/nested'}
    Sidebar.roots = {}
    for pane, cwd in folders do
        Sidebar.roots[cwd] = {path=if pane==84 then cwd else project, git=true, expires=math.huge}
    end
    local ctx = {
        hosts={list=function() return {{kind='local',panes={81,82,84}}, {kind='remote',panes={83}}} end},
        agents={list=function() return {} end},
        session={focused=function() return focused end, tab_of=function() return 7 end,
            pane=function(_, id) return {cwd=folders[id],kind='terminal'} end},
        pick=function(_, opts) picker=opts end, toast=function(_, _, text) toast=text end,
    }
    Sidebar.local_helper=function(argv, input, done)
        assert(argv[3]==project and input=='')
        callback=done
        return true
    end
    local function shell(line, status)
        timeline.finished(ctx,{pane=81,line=line,status=status,took_ms=20})
    end
    timeline.finished(ctx,{pane=82,result='done'})
    timeline.finished(ctx,{pane=83,result='failed'})
    timeline.finished(ctx,{pane=84,result='failed'})
    shell('echo pytest',0)
    shell('pytest -q && echo ok',0)
    shell('/usr/bin/python3 -m unittest private_module',0)
    shell('pnpm run test --token private_key',1)
    assert(not callback)
    commands.timeline(ctx)
    local older=callback
    commands.timeline(ctx)
    older(ctx,nil); assert(not picker)
    focused=82
    callback(ctx,nil); assert(not picker)
    focused=81
    commands.timeline(ctx)
    folders[81]=project..'/nested'
    callback(ctx,nil); assert(not picker)
    folders[81]=project
    commands.timeline(ctx)
    callback(ctx,{ci=true,rows={{at=1,label='Commit · oldest'},{at=4102444800,label='CI · newest'}}})
    local rows=picker.items
    assert(#rows==5 and rows[1].label:find('newest') and rows[5].label:find('oldest'))
    assert(rows[2].label:find('pnpm test') and rows[2].label:find('failed') and rows[3].label:find('unittest'))
    assert(rows[4].label:find('Agent #82') and not encodeInputs(rows):find('private'))
    picker, callback, focused=nil,nil,83
    commands.timeline(ctx)
    assert(toast and not picker and not callback)
    focused=81
    for _=1,100 do shell('pytest tests',0) end
    commands.timeline(ctx)
    callback(ctx,nil)
    assert(#picker.items==100 and picker.items[100].label:find('pytest') and picker.placeholder:find('CI unavailable'))
    Sidebar.roots, Sidebar.local_helper = roots, helper
end
