-- Resolve and execute post-selection actions for Pluck tokens.
local M = {}

local terminal = "com.superlogical.terminal"

function M.is_openable_url(value)
  if type(value) ~= "string" then return false end
  local lower = value:lower()
  return lower:match("^https?://") ~= nil
    or lower:match("^file://") ~= nil
    or lower:match("^ftp://") ~= nil
    or lower:match("^ssh://") ~= nil
    or lower:match("^mailto:") ~= nil
end

function M.parse_location(value)
  if type(value) ~= "string" then return "", nil, nil end
  local path, line, col = value:match("^(.-):(%d+):(%d+)$")
  if path then return path, tonumber(line), tonumber(col) end
  path, line = value:match("^(.-):(%d+)$")
  if path then return path, tonumber(line), nil end
  return value, nil, nil
end

function M.strip_location(value)
  local path = M.parse_location(value)
  return path
end

local function normalize_path(path)
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then table.remove(parts)
    elseif part ~= "." then parts[#parts + 1] = part end
  end
  return "/" .. table.concat(parts, "/")
end

local function basename(path)
  return tostring(path or ""):gsub("/+$", ""):match("([^/]+)$") or "editor"
end

function M.resolve_file(value, bases, home, is_file)
  local raw, line, col = M.parse_location(value)
  if raw == "" or raw:find("%z") then return nil end
  if raw == "~" or raw:sub(1, 2) == "~/" then
    if type(home) ~= "string" or home == "" then return nil end
    raw = home .. raw:sub(2)
  end
  if raw:sub(1, 1) == "/" then
    local normalized = normalize_path(raw)
    if is_file(normalized) then
      return { kind = "file", path = normalized, line = line, col = col, cwd = bases and bases[1] or nil }
    end
    return nil
  end
  local seen = {}
  for _, base in ipairs(bases or {}) do
    if type(base) == "string" and base:sub(1, 1) == "/" and not seen[base] then
      seen[base] = true
      local candidate = normalize_path(base .. "/" .. raw)
      if is_file(candidate) then
        return { kind = "file", path = candidate, line = line, col = col, cwd = base }
      end
    end
  end
  return nil
end

function M.resolve_editor(deps)
  local env = deps.env or os.getenv
  local configured = env("REX_FLOATERS_EDITOR") or env("VISUAL") or env("EDITOR")
  if type(configured) == "string" and configured:find("%S") then
    if configured:find("%z") then error("Editor command cannot contain NUL bytes.", 0) end
    local argv = {}
    for word in configured:gmatch("%S+") do argv[#argv + 1] = word end
    if #argv > 0 then return argv end
  end
  if deps.has_command and deps.has_command("nvim") then return { "nvim" } end
  return { "vi" }
end

function M.editor_argv(editor_argv, file_path, line, col)
  local argv = {}
  for _, part in ipairs(editor_argv) do argv[#argv + 1] = part end
  local name = basename(argv[1]):lower()
  if name == "nvim" or name == "vim" or name == "vi" or name == "view" or name == "vimdiff" then
    if line and col then argv[#argv + 1] = "+call cursor(" .. line .. "," .. col .. ")"
    elseif line then argv[#argv + 1] = "+" .. line end
    argv[#argv + 1] = "--"
    argv[#argv + 1] = file_path
  elseif name == "code" or name == "code-insiders" or name == "cursor" or name == "codium" then
    if line then
      argv[#argv + 1] = "--goto"
      argv[#argv + 1] = file_path .. ":" .. line .. (col and (":" .. col) or "")
    else
      argv[#argv + 1] = file_path
    end
  elseif name == "hx" or name == "helix" or name == "zed" or name == "subl" or name == "sublime_text" or name == "micro" then
    local target = file_path .. (line and (":" .. line .. (col and (":" .. col) or "")) or "")
    if name == "hx" or name == "helix" or name == "micro" then argv[#argv + 1] = "--" end
    argv[#argv + 1] = target
  elseif name == "nano" then
    if line then argv[#argv + 1] = "+" .. line .. (col and ("," .. col) or "") end
    argv[#argv + 1] = "--"
    argv[#argv + 1] = file_path
  elseif name == "emacs" or name == "emacsclient" then
    if line then argv[#argv + 1] = "+" .. line .. (col and (":" .. col) or "") end
    argv[#argv + 1] = "--"
    argv[#argv + 1] = file_path
  else
    argv[#argv + 1] = "--"
    argv[#argv + 1] = file_path
  end
  return argv
end

local function ordered_panes(pane_ids, origin_block)
  local ordered, seen = {}, {}
  if origin_block then
    for _, id in ipairs(pane_ids or {}) do
      if id == origin_block then ordered[#ordered + 1] = id; seen[id] = true; break end
    end
  end
  for _, id in ipairs(pane_ids or {}) do
    if not seen[id] then ordered[#ordered + 1] = id; seen[id] = true end
  end
  return ordered
end

-- Determine which actions apply to a selected token.
-- Openable URLs (rex open) and existing regular files (editor) get Copy, Open, and Paste; plain tokens copy directly.
function M.available(selection, ctx, deps)
  local value, kind = selection.value, selection.kind
  local open_target
  if kind == "url" and M.is_openable_url(value) then
    open_target = { kind = "url", target = value }
  elseif kind == "path" or kind == "git-path" or kind == "file" then
    local bases, home = {}, deps.home or (deps.env or os.getenv)("HOME")
    local origin_block = ctx.origin and ctx.origin.block_id
    for _, block_id in ipairs(ordered_panes(selection.pane_ids, origin_block)) do
      local cwd, pane_home = deps.pane_dir(block_id)
      if type(cwd) == "string" and cwd ~= "" then bases[#bases + 1] = cwd end
      if (not home or home == "") and type(pane_home) == "string" and pane_home ~= "" then home = pane_home end
    end
    if type(ctx.cwd) == "string" and ctx.cwd ~= "" then bases[#bases + 1] = ctx.cwd end
    open_target = M.resolve_file(value, bases, home, deps.is_file)
  end
  local actions = {
    { value = "copy", label = "Copy", description = "Copy to clipboard" },
  }
  if open_target then
    if open_target.kind == "file" then
      local editor = M.resolve_editor(deps)
      local loc = open_target.line and (":" .. open_target.line .. (open_target.col and (":" .. open_target.col) or "")) or ""
      actions[#actions + 1] = { value = "open", label = "Open",
        description = "Open in " .. basename(editor[1]) .. (loc ~= "" and (" at " .. loc:sub(2)) or "") }
    else
      actions[#actions + 1] = { value = "open", label = "Open", description = "Open URL with Rex" }
    end
    if ctx.origin and ctx.origin.session_id and ctx.origin.block_id then
      actions[#actions + 1] = { value = "paste", label = "Paste", description = "Paste into invoking pane" }
    end
  end
  return actions, open_target
end

function M.execute(action, selection, open_target, ctx, deps)
  local value = selection.value
  if action == "copy" then
    if #value > 65536 then error("This token exceeds the 64 KiB copy limit. Copy a smaller selection manually.", 0) end
    deps.copy(value)
  elseif action == "open" then
    if not open_target then error("This token cannot be opened.", 0) end
    if open_target.kind == "file" then
      local editor = M.resolve_editor(deps)
      local argv = M.editor_argv(editor, open_target.path, open_target.line, open_target.col)
      local ok, err = deps.open_editor(argv, open_target.cwd or ctx.cwd, basename(open_target.path), ctx)
      if not ok then error(err or ("Could not open " .. open_target.path .. " in " .. editor[1] .. "."), 0) end
    elseif open_target.kind == "url" then
      local argv = { deps.rex_bin or "rex", "--autostart=false", "open" }
      if ctx.origin and type(ctx.origin.client_id) == "string" and ctx.origin.client_id ~= "" then
        argv[#argv + 1] = "-C"
        argv[#argv + 1] = ctx.origin.client_id
      end
      argv[#argv + 1] = "--"
      argv[#argv + 1] = open_target.target
      local result, err = deps.exec(argv, { timeout = 15 })
      if not result then error(err or "Could not run rex open.", 0) end
      if not result.ok then
        local detail = (result.stderr ~= "" and result.stderr or result.stdout or ""):gsub("^%s+", ""):gsub("%s+$", "")
        error("Could not open " .. open_target.target .. (detail ~= "" and (": " .. detail) or "."), 0)
      end
    else
      error("This token cannot be opened.", 0)
    end
  elseif action == "paste" then
    if #value > 65536 then error("This token exceeds the 64 KiB paste limit.", 0) end
    local origin = ctx.origin
    if not origin or not origin.session_id or not origin.block_id then
      error("Pluck has no invoking pane to paste into.", 0)
    end
    local ok, err = deps.paste(origin.session_id, origin.block_id, value)
    if not ok then error(err or "Could not paste into the invoking pane.", 0) end
  else
    error("Unknown Pluck action: " .. tostring(action), 0)
  end
end

function M.default_deps(copy_fn)
  local dir_cache = {}
  return {
    rex_bin = os.getenv("REX_FLOATERS_REX") or os.getenv("REX_HUNK_REX") or "rex",
    home = os.getenv("HOME"),
    env = os.getenv,
    copy = copy_fn,
    exec = function(argv, opts) return rex.exec(argv, opts) end,
    has_command = function(name)
      local result = rex.exec({ "/bin/sh", "-c", 'command -v "$1" >/dev/null 2>&1', "pluck", name }, { timeout = 5 })
      return result ~= nil and result.ok
    end,
    is_file = function(path)
      local result = rex.exec({ "test", "-f", path }, { timeout = 5 })
      return result ~= nil and result.ok
    end,
    pane_dir = function(block_id)
      if dir_cache[block_id] then return dir_cache[block_id].cwd, dir_cache[block_id].home end
      local info = rex.block.call(terminal, "process", { block_id = block_id })
      local cwd = info and (info.foreground and info.foreground.cwd or info.child and info.child.cwd) or nil
      local home = info and info.home or nil
      dir_cache[block_id] = { cwd = cwd, home = home }
      return cwd, home
    end,
    open_editor = function(argv, cwd, label, ctx)
      local origin = ctx.origin or {}
      if not origin.window_id then return nil, "Pluck has no target window to open the editor in." end
      return rex.session.new_layer{
        session_id = origin.session_id,
        window_id = origin.window_id,
        bounds = { 0.05, 0.05, 0.9, 0.9 },
        focus = true,
        layout = rex.layout.block{
          flavor = "com.superlogical.terminal.shell",
          label = label,
          options = {
            command = argv,
            cwd = cwd,
            exit = { on_completion = true, quick_exit_threshold_ms = 0 },
          },
        },
      }
    end,
    paste = function(session_id, block_id, text)
      return rex.block.call(terminal, "input", {
        session_id = session_id,
        block_id = block_id,
        parts = { { paste = text } },
      })
    end,
  }
end

return M
