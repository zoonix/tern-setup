do
    local helper, project, encode = Sidebar.local_helper, Sidebar.project_root, tern.json.encode
    local choice, done, input, opened, launch, opts
    local machine = {id=1, kind='local', panes={1,2,4}}
    local panes = {[1]={kind='terminal',cwd='/repo'}, [2]={kind='agent',cwd='/repo/web'},
        [3]={kind='terminal',cwd='/private'}, [4]={kind='canvas',cwd='/repo'}}
    local demo
    demo = {
        session={focused=function() return 1 end, tab_of=function() return 20 end,
            pane=function(_,id) return panes[id] end,
            tabs=function() return {{id=20,session=5,name='Build'},{id=21,session=5}} end,
            layout=function(_,tab)
                return {root=if tab==20 then {split='right',ratio=0.4,{pane=1},{pane=2}} else {pane=3}}
            end},
        agents={list=function() return {{pane=2,state='idle',command='omp'}} end},
        hosts={current=function() return machine end,list=function() return {machine} end},
        layout={tab=function(_,spec) opened=spec; return 50 end,new_tab=function(_,spec) launch=spec; return 51 end},
        toast=ignore,
        pick=function(_,options)
            opts=options.items
            return {next=function(_,fn) choice=function(i) fn(options.items[i],nil,demo) end end}
        end,
    }
    local key='project-workspaces'
    local old=store[key]
    store[key]=nil
    Sidebar.project_root=function(current,_,callback) callback(current,'/repo') end
    tern.json.encode=encodeInputs
    Sidebar.local_helper=function(_,payload,callback) input,done=payload,callback; return true end
    local saved={snapshot={version='one',shells=1,agents=1,options={{name='test',id='cfg'}}},skipped=0}
    commands.workspaces(demo); choice(1)
    assert(input:find('/repo/web',1,true) and not input:find('/private',1,true))
    panes[2].cwd='/different'; done(demo,saved); assert(not store[key]); panes[2].cwd='/repo/web'
    commands.workspaces(demo); choice(1); done(demo,saved)
    local result={tabs={{name='Build',tree={split='right',ratio=0.4,left={cwd='/repo'},right={cwd='/repo/web',command='omp --resume file'}}}},
        scripts={},runs={},skipped=0}
    commands.workspaces(demo); choice(2); choice(1)
    assert(input:find('selected={}',1,true))
    machine.kind='remote'; done(demo,result); machine.kind='local'; assert(not opened)
    commands.workspaces(demo); choice(2); choice(2); assert(opts[2].current); choice(1)
    assert(input:find('selected={cfg=',1,true))
    store[key]['/repo']=table.clone(saved.snapshot)
    store[key]['/repo'].version='replaced'; done(demo,result); assert(not opened)
    commands.workspaces(demo); choice(2); choice(1); done(demo,result)
    assert(not launch and opened.name=='Build' and opened[1].launch.cwd=='/repo' and opened[2].launch.command=='omp --resume file')
    commands.workspaces(demo); choice(2); choice(3); choice(2); assert(not store[key]['/repo'])
    store[key]=old
    Sidebar.local_helper,Sidebar.project_root,tern.json.encode=helper,project,encode
end
