local U = dofile(debug.getinfo(1, "S").source:gsub("^@", ""):match("(.*/)") .. "util.lua")
local M = {}
local function argv(cwd, args) local out={"git","-C",cwd}; for _, v in ipairs(args) do out[#out+1]=v end; return out end
function M.run(cwd, args) return U.command(argv(cwd,args), {env={GIT_OPTIONAL_LOCKS="0"}}) end
function M.try(cwd, args) local ok, value=pcall(M.run,cwd,args); if ok then return U.trim(value) end end
local function start(cwd,args) return U.start(argv(cwd,args),{env={GIT_OPTIONAL_LOCKS="0"}}) end
local function parse_worktrees(stdout, seed, common, canonical)
  local records = U.array()
  for _, record in ipairs(U.split(stdout, "\0\0")) do
    local cwd, branch, head, prunable
    for _, field in ipairs(U.split(record, "\0")) do
      if field:sub(1, 9) == "worktree " then cwd = field:sub(10)
      elseif field:sub(1, 18) == "branch refs/heads/" then branch = field:sub(19)
      elseif field:sub(1, 5) == "HEAD " then head = field:sub(6)
      elseif field == "prunable" or field:sub(1, 9) == "prunable " then prunable = true end
    end
    if cwd and not prunable then records[#records + 1] = { cwd = cwd, branch = branch or (head and head:find("[^0]") and "detached " .. head:sub(1, 8) or "unborn") } end
  end
  local primary = records[1] and records[1].cwd or seed
  return { key = canonical and common or U.real(common), label = U.basename(primary), primary = primary }, records
end
local function git_group(seed, common, canonical)
  return parse_worktrees(M.run(seed, { "worktree", "list", "--porcelain", "-z" }), seed, common, canonical)
end
local function has_git(dir)
  local f = io.open(dir == "/" and "/.git" or dir .. "/.git", "r")
  if f then f:close(); return true end
  return false
end
function M.in_repo(directory)
  local dir = directory
  local found = has_git(dir) or os.getenv("GIT_DIR") ~= nil
  while not found do
    local up = dir:match("^(.*)/[^/]+$")
    if not up then break end
    dir = up == "" and "/" or up
    if has_git(dir) then found = true end
    if dir == "/" then break end
  end
  if not found then return nil end
  return M.try(directory, { "rev-parse", "--show-toplevel" })
end
local function resolve_common_fast(seed)
  local dotgit = seed == "/" and "/.git" or seed .. "/.git"
  local f = io.open(dotgit, "rb")
  if not f then return nil end
  local data = f:read(4096); f:close()
  local gitdir
  if data ~= nil then
    local raw = data:match("^gitdir:%s*(.+)$")
    if not raw then return nil end
    raw = raw:gsub("\r?\n$", "")
    if raw == "" then return nil end
    gitdir = raw:sub(1, 1) == "/" and raw or U.absolute(raw, seed)
    local gf, gerr, gcode = io.open(gitdir, "r")
    if not gf then
      if U.is_enoent(gerr, gcode) then return false end
      return nil
    end
    gf:close()
  else
    gitdir = dotgit
  end
  local common = gitdir
  local cf = io.open(gitdir .. "/commondir", "rb")
  if cf then
    local rel = cf:read(4096); cf:close()
    rel = rel and rel:gsub("\r?\n$", "")
    if not rel or rel == "" then return nil end
    common = rel:sub(1, 1) == "/" and rel or U.absolute(rel, gitdir)
  end
  local hf, herr, hcode = io.open(common .. "/HEAD", "rb")
  if not hf then
    if data ~= nil and U.is_enoent(herr, hcode) then return false end
    return nil
  end
  hf:close()
  local of, oerr, ocode = io.open(common .. "/objects", "r")
  if not of then
    if data ~= nil and U.is_enoent(oerr, ocode) then return false end
    return nil
  end
  of:close()
  return common
end
local function parse_head(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local line = f:read(512); f:close()
  if not line then return nil end
  local branch = line:match("^ref:%s*refs/heads/([^\r\n]+)")
  if branch then return branch end
  local sha = line:match("^([0-9a-fA-F]+)%s*$")
  if sha and (#sha == 40 or #sha == 64) then
    return sha:find("[^0]") and ("detached " .. sha:sub(1, 8)) or "unborn"
  end
  return nil
end
local function valid_linked_worktree(wt_cwd)
  local dotgit = wt_cwd == "/" and "/.git" or wt_cwd .. "/.git"
  local f, err, code = io.open(dotgit, "rb")
  if not f then return not U.is_enoent(err, code) end
  local data = f:read(4096); f:close()
  if data ~= nil then
    local raw = data:match("^gitdir:%s*(.+)$")
    if not raw then return false end
    raw = raw:gsub("\r?\n$", "")
    if raw == "" then return false end
    local gitdir = raw:sub(1, 1) == "/" and raw or U.absolute(raw, wt_cwd)
    local gf, gerr, gcode = io.open(gitdir, "r")
    if not gf then return not U.is_enoent(gerr, gcode) end
    gf:close()
  end
  return true
end
local function git_group_fast(common)
  if common:sub(-5) ~= "/.git" then return nil end
  local primary = common:sub(1, -6)
  if primary == "" then primary = "/" end
  local cf = io.open(common .. "/config", "rb")
  if not cf then return nil end
  local cfg = cf:read(65536); cf:close()
  if not cfg then return nil end
  local lower = cfg:lower()
  if lower:find("worktree%s*=") or lower:find("%[include") or lower:find("\n%s*bare%s*\r?\n") then return nil end
  for val in lower:gmatch("bare%s*=%s*(%S+)") do
    if val ~= "false" and val ~= "0" and val ~= "no" and val ~= "off" then return nil end
  end
  local primary_branch = parse_head(common .. "/HEAD")
  if not primary_branch then return nil end
  local records = U.array({ { cwd = primary, branch = primary_branch } })
  local wtf, wterr, wtcode = io.open(common .. "/worktrees", "r")
  if wtf then
    wtf:close()
    local ok, entries = pcall(U.entries, common .. "/worktrees")
    if not ok then return nil end
    for _, entry in ipairs(entries) do
      if not entry.file and not entry.symlink then
        local wt_dir = common .. "/worktrees/" .. entry.name
        local gf = io.open(wt_dir .. "/gitdir", "rb")
        if not gf then return nil end
        local raw = gf:read(4096); gf:close()
        raw = raw and raw:gsub("\r?\n$", "")
        if not raw or raw == "" then return nil end
        local gitfile = raw:sub(1, 1) == "/" and raw or U.absolute(raw, wt_dir)
        if gitfile:sub(-5) ~= "/.git" then return nil end
        local wt_cwd = gitfile:sub(1, -6)
        if wt_cwd == "" then wt_cwd = "/" end
        if valid_linked_worktree(wt_cwd) then
          local wt_branch = parse_head(wt_dir .. "/HEAD")
          if not wt_branch then return nil end
          records[#records + 1] = { cwd = wt_cwd, branch = wt_branch }
        end
      end
    end
  elseif not U.is_enoent(wterr, wtcode) then
    return nil
  end
  return { key = common, label = U.basename(primary), primary = primary }, records
end
function M.repository(directory)
  local cwd=U.real(directory); local common=M.try(cwd,{"rev-parse","--path-format=absolute","--git-common-dir"}); if not common then return end
  local repo,records=git_group(cwd,common); local selected
  for _,record in ipairs(records) do if U.inside(record.cwd,cwd) and (not selected or #record.cwd>#selected.cwd) then selected=record end end
  repo.branch=selected and selected.branch; return repo
end
-- Accept both Worktrunk JSON schemas, as the upstream extension does. Only physical worktrees belong here.
function M.worktrunk(text,seed,common,canonical)
  local json=U.decode(text); local items=json.items or json
  if type(items)~="table" or (json.items==nil and text:match("^%s*%[")==nil) then error("Unsupported Worktrunk list JSON schema",0) end
  local records,primary={},nil
  for _,item in ipairs(items) do
    local tree=type(item.worktree)=="table" and item.worktree or nil
    local kind=item.kind or (tree and "worktree" or "branch"); local cwd=item.path or (tree and tree.path)
    if kind=="worktree" then
      if type(cwd)~="string" or cwd:sub(1,1)~="/" then error("Worktrunk returned an invalid worktree path",0) end
      local isMain=item.is_main or (tree and tree.main)
      if isMain then primary=cwd end
      local head=item.head or item.commit or {}; local branch=item.branch or (head.sha and "detached "..head.sha:sub(1,8) or "unborn")
      local changes=tree and tree.changes or item.working_tree; local dirty
      if type(changes)=="table" then
        local complete=true; dirty=false
        for _,key in ipairs({"staged","modified","untracked","renamed","deleted"}) do if changes[key]==nil then complete=false elseif changes[key] then dirty=true end end
        if changes.conflicted or item.operation_state=="conflicts" then dirty=true end
        if not complete and not dirty then dirty=nil end
      end
      records[#records+1]={cwd=cwd,branch=branch,dirty=dirty}
    end
  end
  if #records==0 then error("Worktrunk returned no worktrees",0) end
  primary=primary or records[1].cwd or seed
  return {repo={key=canonical and common or U.real(common),label=U.basename(primary),primary=primary},records=records}
end
local skip_names = {
  [".git"] = true, node_modules = true, vendor = true, dist = true, build = true,
  [".next"] = true, [".venv"] = true, [".Trash"] = true, [".cache"] = true, [".tmp"] = true,
  [".npm"] = true, [".yarn"] = true, [".pnpm-store"] = true, [".nuget"] = true,
  [".cargo"] = true, [".rustup"] = true, [".nvm"] = true, [".bun"] = true,
  [".gradle"] = true, [".m2"] = true, ["__pycache__"] = true,
  [".pytest_cache"] = true, [".mypy_cache"] = true, [".ruff_cache"] = true, [".tox"] = true,
}
-- OS/app/media/credential folders skipped only as direct children when scanning $HOME itself.
local home_skip_names = {
  Library = true, Applications = true, Movies = true, Music = true, Pictures = true, Public = true,
  OrbStack = true, [".orbstack"] = true, [".dotnet"] = true, [".docker"] = true, [".ollama"] = true,
  [".ssh"] = true, [".aws"] = true, [".azure"] = true, [".kube"] = true,
  [".zsh_sessions"] = true, [".zcompcache"] = true, [".thumbnails"] = true, [".terminfo"] = true,
  [".homebrew"] = true, [".cloudflared"] = true, [".IdentityService"] = true, [".ServiceHub"] = true,
  [".aspnet"] = true, [".templateengine"] = true, [".atuin"] = true,
}
local find_filter = { "-mindepth", "1", "-maxdepth", "1", "-type", "d" }
do
  local names = {}
  for name in pairs(skip_names) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    find_filter[#find_filter + 1] = "!"
    find_filter[#find_filter + 1] = "-name"
    find_filter[#find_filter + 1] = name
  end
  find_filter[#find_filter + 1] = "-print0"
end
local function is_home_dir(root)
  local home = os.getenv("HOME")
  if not home or home == "" then return false end
  home = home:gsub("/+$", "")
  if home == "" then home = "/" end
  return root == home or root == "/private" .. home
end
local function start_level_find(parents)
  if #parents == 0 then return {} end
  local workers = math.min(4, math.max(1, math.floor((#parents + 11) / 12)))
  local chunks = {}
  for w = 1, workers do chunks[w] = { "find", "-P" } end
  for i, p in ipairs(parents) do
    local chunk = chunks[(i - 1) % workers + 1]
    chunk[#chunk + 1] = p
  end
  local handles = {}
  for w = 1, workers do
    local argv = chunks[w]
    if #argv > 2 then
      for _, f in ipairs(find_filter) do argv[#argv + 1] = f end
      handles[#handles + 1] = U.start(argv)
    end
  end
  return handles
end
local function finish_level_find(handles, root, warnings)
  local dirs = {}
  for _, h in ipairs(handles) do
    local r = U.checked(h:wait())
    if r.stderr and r.stderr ~= "" then
      for _, line in ipairs(U.split(r.stderr, "\n")) do
        line = U.trim(line); if line ~= "" then warnings[#warnings + 1] = line end
      end
    end
    for _, path in ipairs(U.split(r.stdout or "", "\0")) do
      if path ~= "" then
        if root == "/" then path = path:gsub("^//", "/") end
        dirs[#dirs + 1] = path
      end
    end
  end
  return dirs
end
local status_args = { "status", "--porcelain=v1", "-z", "--untracked-files=normal", "--no-renames" }
local function linked_worktree_dirs(dotgit)
  local wtf = io.open(dotgit .. "/worktrees", "r")
  if not wtf then return end
  wtf:close()
  local ok, entries = pcall(U.entries, dotgit .. "/worktrees")
  if not ok then return end
  local out = {}
  for _, entry in ipairs(entries) do
    if not entry.file and not entry.symlink then
      local wt_dir = dotgit .. "/worktrees/" .. entry.name
      local gf = io.open(wt_dir .. "/gitdir", "rb")
      if gf then
        local raw = gf:read(4096); gf:close()
        raw = raw and raw:gsub("\r?\n$", "")
        if raw and raw ~= "" then
          local gitfile = raw:sub(1, 1) == "/" and raw or U.absolute(raw, wt_dir)
          if gitfile:sub(-5) == "/.git" then
            local wt_cwd = gitfile:sub(1, -6)
            if wt_cwd == "" then wt_cwd = "/" end
            if valid_linked_worktree(wt_cwd) then out[#out + 1] = wt_cwd end
          end
        end
      end
    end
  end
  return out
end
function M.discover(directory, options)
  options = options or {}
  local root = options.canonical and directory or U.real(directory)
  local is_home = is_home_dir(root)
  local seeds, seen, warnings, canonical, truncated = {}, {}, U.array(), { [root] = true }, false
  local use_wt = options.worktrunk == true
  local wt_checked, wt_bin = false, ""
  local function get_wt()
    if not wt_checked then wt_checked = true; wt_bin = use_wt and U.which("wt") or "" end
    return wt_bin
  end
  local can_prefetch = not use_wt
  local prefetch_allowed, prefetch_ready = false, false
  local prefetched, prefetch_count = {}, 0
  local fast_commons, fast_groups, fast_group_count = {}, {}, 0
  local function inspect_seed(value)
    local common = fast_commons[value]
    if common == nil then
      common = resolve_common_fast(value)
      fast_commons[value] = common == nil and "fallback" or common
      if type(common) == "string" and not fast_groups[common] then
        fast_groups[common] = true
        fast_group_count = fast_group_count + 1
      end
    end
    return fast_commons[value]
  end
  local function prefetch_one(cwd)
    if can_prefetch and prefetch_count < 32 and not prefetched[cwd] then
      prefetched[cwd] = start(cwd, status_args)
      prefetch_count = prefetch_count + 1
    end
  end
  local function prefetch_seed(value)
    local common = inspect_seed(value)
    if common == false then return end
    prefetch_one(value)
    local worktree_root = type(common) == "string" and common or (value == "/" and "/.git" or value .. "/.git")
    local linked = linked_worktree_dirs(worktree_root)
    if linked then for _, wt_cwd in ipairs(linked) do prefetch_one(wt_cwd) end end
  end
  local function maybe_flush_prefetch()
    if not can_prefetch or not prefetch_allowed or prefetch_ready then return end
    if options.dirty_if_multiple and fast_group_count < 2 then return end
    prefetch_ready = true
    for _, value in ipairs(seeds) do prefetch_seed(value) end
  end
  local function seed(value)
    if not seen[value] then
      seen[value] = true
      seeds[#seeds + 1] = value
      if can_prefetch then
        inspect_seed(value)
        if prefetch_ready then prefetch_seed(value)
        elseif prefetch_allowed then maybe_flush_prefetch() end
      end
    end
  end
  -- Depth 0 -> Depth 1: fast in-process RPC with find fallback.
  local visited, frontier = 1, {}
  if has_git(root) then seed(root) end
  local ok0, entries0 = pcall(U.entries, root)
  if ok0 then
    for _, entry in ipairs(entries0) do
      if not entry.file and not entry.symlink and not skip_names[entry.name] and (not is_home or not home_skip_names[entry.name]) then
        if visited >= 1500 then truncated = true; break end
        visited = visited + 1
        local d = U.join(root, entry.name)
        canonical[d] = true
        if has_git(d) then seed(d) else frontier[#frontier + 1] = d end
      end
    end
  else
    local d1 = finish_level_find(start_level_find({ root }), root, warnings)
    for _, d in ipairs(d1) do
      if not is_home or not home_skip_names[U.basename(d)] then
        if visited >= 1500 then truncated = true; break end
        visited = visited + 1; canonical[d] = true
        if has_git(d) then seed(d) else frontier[#frontier + 1] = d end
      end
    end
  end
  -- BFS depths 2 and 3 in parallel chunks; prune discovered repos so we don't descend into them,
  -- keep depth-2 find contention-free, then overlap status prefetching with depth-3 find.
  local handles2 = (not truncated and #frontier > 0) and start_level_find(frontier) or {}
  if #handles2 > 0 then
    local d2 = finish_level_find(handles2, root, warnings)
    local frontier2 = {}
    for _, d in ipairs(d2) do
      if visited >= 1500 then truncated = true; break end
      visited = visited + 1; canonical[d] = true
      if has_git(d) then seed(d) else frontier2[#frontier2 + 1] = d end
    end
    local handles3 = (not truncated and #frontier2 > 0) and start_level_find(frontier2) or {}
    prefetch_allowed = true
    maybe_flush_prefetch()
    if #handles3 > 0 then
      local d3 = finish_level_find(handles3, root, warnings)
      for _, d in ipairs(d3) do
        if visited >= 1500 then truncated = true; break end
        visited = visited + 1; canonical[d] = true
        if has_git(d) then seed(d) end
      end
    end
  else
    prefetch_allowed = true
    maybe_flush_prefetch()
  end
  if not seen[root] then
    local containing = M.in_repo(root)
    if containing then seed(containing) end
  end
  local raw_commons, fallback_indices = {}, {}
  for i, value in ipairs(seeds) do
    local common = inspect_seed(value)
    if type(common) == "string" then raw_commons[i] = common
    elseif common ~= false then fallback_indices[#fallback_indices + 1] = i end
  end
  if #fallback_indices > 0 then
    local resolved = U.parallel(fallback_indices, function(idx)
      return start(seeds[idx], { "rev-parse", "--path-format=absolute", "--git-common-dir" })
    end, function(handle)
      local r = U.checked(handle:wait())
      return r.ok and U.trim(r.stdout) or false
    end)
    for j, idx in ipairs(fallback_indices) do raw_commons[idx] = resolved[j] or nil end
  end
  local to_real, real_map = {}, {}
  for i = 1, #seeds do
    local c = raw_commons[i]
    if c and not real_map[c] then real_map[c] = #to_real + 1; to_real[#to_real + 1] = c end
  end
  local real_commons = U.real_many(to_real)
  local unique, groups = {}, {}
  for i, value in ipairs(seeds) do
    local c = raw_commons[i]
    local common = c and real_commons[real_map[c]] or false
    if common and not unique[common] then unique[common] = true; groups[#groups + 1] = { seed = value, common = common } end
  end
  local skip_status = options.dirty_if_multiple and #groups <= 1
  local wt = skip_status and "" or get_wt()
  local listings = wt ~= "" and U.parallel(groups, function(entry)
    -- Same list command and schema normalization as rex-worktrunk, without its switch/create actions.
    -- Force local-only collection even when the user's Worktrunk config enables full mode.
    return U.start({ wt, "--config-set", "list.full=false", "list", "--format=json" }, { cwd = entry.seed, env = { GIT_OPTIONAL_LOCKS = "0" } })
  end, function(handle) return U.checked(handle:wait()) end) or {}
  local group_repos, group_records, git_fallbacks = {}, {}, {}
  for i, entry in ipairs(groups) do
    local repo, records
    if listings[i] then
      local ok, result = pcall(function()
        if not listings[i].ok then error(listings[i].stderr, 0) end
        return M.worktrunk(listings[i].stdout, entry.seed, entry.common, true)
      end)
      if ok then repo, records = result.repo, result.records
      else warnings[#warnings + 1] = "Worktrunk listing failed for " .. entry.seed .. "; using Git: " .. tostring(result) end
    end
    if not records then
      repo, records = git_group_fast(entry.common)
      if not records then git_fallbacks[#git_fallbacks + 1] = i end
    end
    group_repos[i], group_records[i] = repo, records
  end
  if #git_fallbacks > 0 then
    local fb_results = U.parallel(git_fallbacks, function(idx)
      return start(groups[idx].seed, { "worktree", "list", "--porcelain", "-z" })
    end, function(handle, idx)
      local r = U.checked(handle:wait())
      if not r.ok then return { err = r.stderr ~= "" and r.stderr or r.stdout } end
      local ok, a, b = pcall(parse_worktrees, r.stdout, groups[idx].seed, groups[idx].common, true)
      if ok then return { repo = a, records = b } end
      return { err = tostring(a) }
    end)
    for j, idx in ipairs(git_fallbacks) do
      local res = fb_results[j]
      if res.records then group_repos[idx], group_records[idx] = res.repo, res.records
      else warnings[#warnings + 1] = groups[idx].seed .. ": " .. tostring(res.err) end
    end
  end
  local unresolved_paths, unresolved_map = {}, {}
  for i = 1, #groups do
    local repo = group_repos[i]
    for _, record in ipairs(group_records[i] or {}) do
      if record.dirty ~= nil or record.cwd == repo.primary or valid_linked_worktree(record.cwd) then
        if not canonical[record.cwd] and not unresolved_map[record.cwd] then
          unresolved_map[record.cwd] = #unresolved_paths + 1
          unresolved_paths[#unresolved_paths + 1] = record.cwd
        end
      end
    end
  end
  local resolved_paths = U.real_many(unresolved_paths)
  local checkouts, paths = {}, {}
  for i = 1, #groups do
    local repo = group_repos[i]
    for _, record in ipairs(group_records[i] or {}) do
      if record.dirty ~= nil or record.cwd == repo.primary or valid_linked_worktree(record.cwd) then
        local absolute = canonical[record.cwd] and record.cwd or resolved_paths[unresolved_map[record.cwd]]
        if absolute and not checkouts[absolute] then
          checkouts[absolute] = { repo = repo, branch = record.branch, dirty = record.dirty, raw_cwd = record.cwd }
          paths[#paths + 1] = absolute
        end
      end
    end
  end
  local consumed = {}
  local items = U.parallel(paths, function(cwd)
    local entry = checkouts[cwd]
    if skip_status or entry.dirty ~= nil then return false end
    if prefetched[cwd] then consumed[cwd] = true; return prefetched[cwd] end
    if entry.raw_cwd and prefetched[entry.raw_cwd] then consumed[entry.raw_cwd] = true; return prefetched[entry.raw_cwd] end
    return start(cwd, status_args)
  end, function(handle, cwd)
    local entry = checkouts[cwd]; local dirty = entry.dirty or false
    if handle then
      local r = U.checked(handle:wait())
      if not r.ok then warnings[#warnings + 1] = cwd .. ": " .. r.stderr; return false end
      dirty = r.stdout ~= ""
    end
    return { cwd = cwd, group = entry.repo.key, repository = entry.repo.label, primary = entry.repo.primary, branch = entry.branch, dirty = dirty }
  end)
  for cwd, handle in pairs(prefetched) do
    if not consumed[cwd] then pcall(function() handle:wait() end) end
  end
  items = U.filter(items, function(item) return item end)
  table.sort(items, function(a, b) if a.repository ~= b.repository then return a.repository < b.repository elseif a.group ~= b.group then return a.group < b.group else return a.cwd < b.cwd end end)
  if truncated then warnings[#warnings + 1] = "Directory scan stopped at 1,500 directories. Choose a narrower directory if a repository is missing." end
  return { root = root, items = items, warnings = warnings }
end
function M.base(cwd)
  local configured=M.try(cwd,{"config","--get","hunk.reviewBase"}) or M.try(cwd,{"config","--get","pi.hunkBase"})
  local branch=M.try(cwd,{"symbolic-ref","--quiet","--short","HEAD"})
  local upstream=M.try(cwd,{"rev-parse","--abbrev-ref","--symbolic-full-name","@{upstream}"})
  local remote=M.try(cwd,{"symbolic-ref","--quiet","refs/remotes/origin/HEAD"})
  local candidates={configured or false,upstream and (not branch or upstream:sub(-#branch-1)~="/"..branch) and upstream or false,
    remote and remote:gsub("^refs/remotes/","") or false,"origin/main","origin/master","origin/trunk","main","master","trunk"}
  for _,ref in ipairs(candidates) do if ref and M.try(cwd,{"rev-parse","--verify","--end-of-options",ref.."^{commit}"}) then return ref end end
end
local function commit(cwd,ref)
  if type(ref)~="string" or U.trim(ref)=="" or ref:sub(1,1)=="-" or ref:find("[%z\r\n]") then error("Choose a valid Git commit or branch ref.",0) end
  return U.trim(M.run(cwd,{"rev-parse","--verify","--end-of-options",ref.."^{commit}"}))
end
M.scopes={{"full","Full changes since base"},{"working","Uncommitted"},{"staged","Staged"},{"branch","Branch commits"},{"commit","Commit"},{"stash","Latest stash"},{"auto","Auto"}}
M.labels={}; for _,entry in ipairs(M.scopes) do M.labels[entry[1]]=entry[2] end
function M.recent(cwd)
  local fields=U.split(M.run(cwd,{"log","-80","--format=%H%x00%s%x00"}),"\0"); local out={}
  for i=1,#fields-1,2 do local sha=U.trim(fields[i]); if sha~="" then out[#out+1]={value=sha,label=sha:sub(1,8).." "..fields[i+1]} end end; return out
end
function M.resolve(item,options)
  local cwd=U.real(item.cwd); local head=commit(cwd,"HEAD"); local mode,base=options.mode,options.base; local merge,ref,args
  if mode=="auto" then base=base or M.base(cwd); mode=(M.run(cwd,{"status","--porcelain=v1","-z","--untracked-files=normal"})~="" or not base) and "working" or "branch" end
  if mode=="full" or mode=="branch" then
    base=base or M.base(cwd); if not base then error("No base found for "..cwd..". Choose a base or another scope.",0) end
    merge=U.trim(M.run(cwd,{"merge-base",commit(cwd,base),head})); ref=mode=="full" and merge or merge..".."..head
    args={"diff",ref}; if mode=="full" then args[#args+1]="--no-exclude-untracked" end
  elseif mode=="working" then args={"diff",head,"--no-exclude-untracked"}
  elseif mode=="staged" then args={"diff","--staged"}
  elseif mode=="commit" then ref=commit(cwd,options.ref or "HEAD"); args={"show",ref}
  elseif mode=="stash" then ref=commit(cwd,"stash@{0}"); args={"stash","show",ref}
  else error("Unknown review scope: "..tostring(mode),0) end
  return U.extend(item,{cwd=cwd,mode=mode,base=base,mergeBase=merge,ref=ref,head=head,args=args,
    scope=M.labels[mode]..((mode=="full" or mode=="branch") and " · "..base or mode=="commit" and " · "..ref:sub(1,8) or "")})
end
return M
