-- The vendored Git discovery contract is exercised independently in each standalone package.
return function(H,kind)
H.test("Git/Worktrunk discovery, supported JSON schemas, and safe fallback without Node",function(t)
  local f=H.fixture(t,kind)
  local function discover(opts) return f:lua("return G.discover(rex.args.directory, rex.args.options)",{directory=f.workspace,options=opts}) end
  local fallback=discover(); local paths={}; for _,item in ipairs(fallback.items) do paths[item.cwd]=item.dirty end
  H.equal(paths,{[f.core]=false,[f.web]=false,[f.linked]=true})
  local wtFile,wtLog=f.bin.."/wt",f.directory.."/wt.args"
  local wt=H.which("wt")
  -- Default discovery reads Git metadata directly without spawning Worktrunk.
  H.write(wtFile,"#!/bin/sh\nprintf '%s\\n' \"$@\" >> "..H.quote(wtLog).."\nexit 99\n"); H.command({"chmod","700",wtFile})
  local fast=discover(); H.equal(fast.items,fallback.items); H.equal(fast.warnings,{})
  assert(not H.read(wtLog),"Default discovery should not spawn Worktrunk unless opted in")
  -- Opt-in worktrunk=true uses Worktrunk list JSON and safely falls back to Git on invalid output.
  if wt then
    H.write(wtFile,"#!/bin/sh\nprintf '%s\\n' \"$@\" >> "..H.quote(wtLog).."\nexec "..H.quote(wt).." \"$@\"\n"); H.command({"chmod","700",wtFile})
    local result=discover({worktrunk=true}); H.equal(result.items,fallback.items); H.equal(result.warnings,{})
    H.contains(H.read(wtLog),"list.full=false\nlist\n--format=json")
  end
  for _,schema in ipairs({1,2}) do
    local row={branch="from-worktrunk"}
    if schema==1 then row.kind="worktree"; row.path=f.linked; row.is_main=true; row.working_tree={staged=false,modified=true,untracked=false,renamed=false,deleted=false}
    else row.worktree={path=f.linked,main=true,changes={staged=false,modified=true,untracked=false,renamed=false,deleted=false}} end
    local items={row,{branch="branch-without-checkout"}}
    local data=f.directory.."/wt.json"; H.write_json(data,schema==1 and items or {schema=2,items=items})
    H.write(wtFile,"#!/bin/sh\n/bin/cat "..H.quote(data).."\n"); H.command({"chmod","700",wtFile})
    local result=discover({worktrunk=true}); H.equal(#result.items,1); H.equal(result.items[1].branch,"from-worktrunk"); H.equal(result.items[1].dirty,true)
  end
  H.write(wtFile,"#!/bin/sh\nprintf 'invalid JSON'\n")
  local broken=discover({worktrunk=true}); H.equal(broken.items,fallback.items)
  for _,warning in ipairs(broken.warnings) do assert(warning:find("Worktrunk.*using Git")) end
  H.command({"rm",wtFile}); H.equal(discover().items,fallback.items); f:no_node()
end)

H.test("Git discovery handles weird paths, depth/skip/symlink limits, HEAD states, and 1,500-dir truncation",function(t)
  local f=H.fixture(t,kind)
  local root=f.directory.."/build" -- root itself named build must still be scanned
  local weird_space=root.."/repo with spaces"
  local weird_quote=root.."/it's \"quoted\""
  local weird_dash=root.."/-leading-dash"
  local weird_nl=root.."/line1\nline2"
  local depth3=root.."/a/b/c"
  local depth4=root.."/a/b/c/d"
  local skipped=root.."/node_modules/hidden-repo"
  local skipped_trash=root.."/.Trash/deleted-repo"
  local skipped_tmp=root.."/.tmp/temp-repo"
  local skipped_cache=root.."/.cache/cached-repo"
  local nested_in_repo=weird_space.."/nested-sub-repo"
  local sym_target=f.directory.."/outside-symlink-target"
  local unborn=root.."/unborn-repo"
  local detached=root.."/detached-repo"
  for _,dir in ipairs({weird_space,weird_quote,weird_dash,weird_nl,depth3,depth4,skipped,skipped_trash,skipped_tmp,skipped_cache,nested_in_repo,sym_target,unborn,detached}) do
    H.command({"mkdir","-p","--",dir}); f:git(dir,{"init","-q","-b","main"})
    if dir~=unborn then
      H.write(dir.."/f.txt","ok\n"); f:git(dir,{"add","."})
      f:git(dir,{"-c","user.name=Test","-c","user.email=test@example.test","-c","commit.gpgsign=false","-c","core.hooksPath=/dev/null","commit","-q","-m","init"})
    end
  end
  -- Orphaned worktree .git file and prunable registered worktree must be skipped cleanly without warnings.
  local dead_wt=root.."/dead-worktree"
  H.command({"mkdir","-p",dead_wt}); H.write(dead_wt.."/.git","gitdir: "..f.directory.."/missing-repo/.git/worktrees/dead\n")
  local stale_wt=f.directory.."/stale-wt"
  f:git(weird_space,{"worktree","add","-q","-b","stale",stale_wt})
  H.write(stale_wt.."/.git","gitdir: "..f.directory.."/moved-repo/.git/worktrees/stale\n")
  local sha=f:git(detached,{"rev-parse","HEAD"}):gsub("%s+$","")
  f:git(detached,{"checkout","-q","--detach","HEAD"})
  H.command({"ln","-s",sym_target,root.."/sym-dir"})
  local res=f:lua("return G.discover(rex.args.directory)",{directory=root})
  H.equal(res.warnings,{})
  local by_cwd={}
  for _,item in ipairs(res.items) do by_cwd[item.cwd]=item end
  for _,expected in ipairs({weird_space,weird_quote,weird_dash,weird_nl,depth3,unborn,detached}) do
    assert(by_cwd[expected],"Missing discovered repo: "..expected)
  end
  assert(not by_cwd[depth4],"Depth-4 repo must not be discovered")
  for _,ignored in ipairs({skipped,skipped_trash,skipped_tmp,skipped_cache,nested_in_repo,sym_target,dead_wt,stale_wt}) do
    assert(not by_cwd[ignored],"Skipped/broken repo must not be discovered: "..ignored)
  end
  H.equal(by_cwd[unborn].branch,"main")
  H.equal(by_cwd[detached].branch,"detached "..sha:sub(1,8))
  -- Scanning $HOME skips macOS/OS folders like Library, while explicitly scanning Library still works.
  local fake_home=f.directory.."/fake-home"
  local home_proj=fake_home.."/Projects/app"
  local home_lib=fake_home.."/Library/nested/app"
  for _,dir in ipairs({home_proj,home_lib}) do
    H.command({"mkdir","-p",dir}); f:git(dir,{"init","-q","-b","main"})
    H.write(dir.."/f.txt","ok\n"); f:git(dir,{"add","."})
    f:git(dir,{"-c","user.name=Test","-c","user.email=test@example.test","-c","commit.gpgsign=false","-c","core.hooksPath=/dev/null","commit","-q","-m","init"})
  end
  local old_home=f.env.HOME; f.env.HOME=fake_home
  local from_home=f:lua("return G.discover(rex.args.directory)",{directory=fake_home})
  local from_lib=f:lua("return G.discover(rex.args.directory)",{directory=fake_home.."/Library"})
  f.env.HOME=old_home
  local home_cwds={}; for _,item in ipairs(from_home.items) do home_cwds[item.cwd]=true end
  local lib_cwds={}; for _,item in ipairs(from_lib.items) do lib_cwds[item.cwd]=true end
  assert(home_cwds[home_proj] and not home_cwds[home_lib],"$HOME scan should find Projects/app and skip Library")
  assert(lib_cwds[home_lib],"Explicitly scanning Library as root must still discover repos inside it")
  -- Starting inside a checkout still discovers the repo and its external linked worktree.
  local inside=f:lua("return G.discover(rex.args.directory)",{directory=f.core.."/src"})
  local inside_cwds={}; for _,item in ipairs(inside.items) do inside_cwds[item.cwd]=true end
  assert(inside_cwds[f.core] and inside_cwds[f.linked],"Starting inside a checkout missed repo or linked worktree")
  -- Exceeding 1,500 visited directories emits the truncation warning.
  local huge=f.directory.."/huge"
  H.command({"/bin/sh","-c",'mkdir -p "$1"; i=0; while [ $i -lt 32 ]; do j=0; while [ $j -lt 50 ]; do mkdir -p "$1/d$i/s$j"; j=$((j+1)); done; i=$((i+1)); done',"_",huge})
  local trunc=f:lua("return G.discover(rex.args.directory)",{directory=huge})
  assert(#trunc.warnings>=1 and trunc.warnings[#trunc.warnings]:find("1,500 directories",1,true),"Missing 1,500-directory truncation warning")
  f:no_node()
end)
end
