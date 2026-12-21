local H = assert(_G.H)
local Actions = require("pluck.executor.actions")

local function deps_fixture(files, dirs, env_map, commands)
  local calls = {}
  env_map = env_map or { VISUAL = "nvim" }
  return calls, {
    rex_bin = "/opt/rex",
    home = "/home/tester",
    env = function(name) return env_map[name] end,
    has_command = function(name) return commands and commands[name] == true end,
    is_file = function(path) return files[path] == true end,
    pane_dir = function(block_id)
      local d = dirs and dirs[block_id]
      if d then return d.cwd, d.home end
    end,
    copy = function(value) calls[#calls + 1] = { kind = "copy", value = value } end,
    exec = function(argv, opts)
      calls[#calls + 1] = { kind = "exec", argv = argv, opts = opts }
      return { ok = true, code = 0, stdout = "", stderr = "" }
    end,
    open_editor = function(argv, cwd, label)
      calls[#calls + 1] = { kind = "editor", argv = argv, cwd = cwd, label = label }
      return { layer_id = "layer:editor" }
    end,
    paste = function(session_id, block_id, text)
      calls[#calls + 1] = { kind = "paste", session_id = session_id, block_id = block_id, text = text }
      return { bytes_written = #text }
    end,
  }
end

local function names(list)
  local out = {}
  for _, item in ipairs(list) do out[#out + 1] = item.value end
  return out
end

H.test("Pluck offers Copy/Open/Paste for openable URLs and existing files, and Copy-only for plain tokens", function()
  local ctx = { cwd = "/repo", origin = { session_id = "session:1", block_id = "block:origin", window_id = "window:1", client_id = "client:app" } }
  local _, deps = deps_fixture(
    { ["/repo/src/app.lua"] = true, ["/home/tester/notes.md"] = true, ["/other/readme.txt"] = true },
    { ["block:origin"] = { cwd = "/repo" }, ["block:other"] = { cwd = "/other" } }
  )

  for _, url in ipairs({ "https://example.test/a", "http://localhost:3000", "file:///tmp/a.txt", "ftp://host/f", "ssh://host" }) do
    local list, target = Actions.available({ value = url, kind = "url", pane_ids = { "block:origin" } }, ctx, deps)
    H.equal(names(list), { "copy", "open", "paste" })
    H.equal(target, { kind = "url", target = url })
    H.equal(list[2].description, "Open URL with Rex")
  end

  -- git@ and plain tokens remain one-step Copy.
  for _, token in ipairs({
    { value = "git@github.com:org/repo.git", kind = "url" },
    { value = "deadbeef", kind = "sha" },
    { value = "550e8400-e29b-41d4-a716-446655440000", kind = "uuid" },
    { value = "123456", kind = "number" },
    { value = "pod/nginx", kind = "resource" },
    { value = "/repo/missing.lua", kind = "path" },
    { value = "/repo", kind = "path" }, -- directory (not in files table)
  }) do
    local list, target = Actions.available({ value = token.value, kind = token.kind, pane_ids = { "block:origin" } }, ctx, deps)
    H.equal(names(list), { "copy" })
    H.equal(target, nil)
  end

  -- Relative file with :line:col resolves against pane cwd and keeps location for the editor.
  local list, target = Actions.available({ value = "src/app.lua:42:7", kind = "path", pane_ids = { "block:origin" } }, ctx, deps)
  H.equal(names(list), { "copy", "open", "paste" })
  H.equal(target, { kind = "file", path = "/repo/src/app.lua", line = 42, col = 7, cwd = "/repo" })
  H.equal(list[2].description, "Open in nvim at 42:7")

  -- Home (~) expansion resolves regular files.
  local hlist, htarget = Actions.available({ value = "~/notes.md:5", kind = "path", pane_ids = { "block:origin" } }, ctx, deps)
  H.equal(names(hlist), { "copy", "open", "paste" })
  H.equal(htarget, { kind = "file", path = "/home/tester/notes.md", line = 5, cwd = "/repo" })

  -- Token from another pane resolves against that pane's cwd.
  local olist, otarget = Actions.available({ value = "readme.txt", kind = "file", pane_ids = { "block:other" } }, ctx, deps)
  H.equal(names(olist), { "copy", "open", "paste" })
  H.equal(otarget, { kind = "file", path = "/other/readme.txt", cwd = "/other" })
end)

H.test("Pluck action execution routes URLs to rex open, files to editor with line/col, and preserves safety limits", function()
  local ctx = { cwd = "/repo", origin = { session_id = "session:1", block_id = "block:origin", window_id = "window:1", client_id = "client:app" } }
  local calls, deps = deps_fixture({}, {}, { VISUAL = "nvim" })

  Actions.execute("copy", { value = "https://example.test/" }, { kind = "url", target = "https://example.test/" }, ctx, deps)
  Actions.execute("open", { value = "https://example.test/" }, { kind = "url", target = "https://example.test/" }, ctx, deps)
  Actions.execute("open", { value = "-weird.txt:12:5" }, { kind = "file", path = "/repo/-weird.txt", line = 12, col = 5, cwd = "/repo" }, ctx, deps)
  Actions.execute("open", { value = "plain.lua:9" }, { kind = "file", path = "/repo/plain.lua", line = 9, cwd = "/repo" }, ctx, deps)
  Actions.execute("paste", { value = "src/app.lua:12" }, { kind = "file", path = "/repo/src/app.lua", line = 12, cwd = "/repo" }, ctx, deps)

  H.equal(calls[1], { kind = "copy", value = "https://example.test/" })
  H.equal(calls[2].kind, "exec")
  H.equal(calls[2].argv, { "/opt/rex", "--autostart=false", "open", "-C", "client:app", "--", "https://example.test/" })
  H.equal(calls[3], { kind = "editor", argv = { "nvim", "+call cursor(12,5)", "--", "/repo/-weird.txt" }, cwd = "/repo", label = "-weird.txt" })
  H.equal(calls[4], { kind = "editor", argv = { "nvim", "+9", "--", "/repo/plain.lua" }, cwd = "/repo", label = "plain.lua" })
  H.equal(calls[5], { kind = "paste", session_id = "session:1", block_id = "block:origin", text = "src/app.lua:12" })

  -- Editor fallback prefers nvim on PATH before vi when VISUAL/EDITOR are unset.
  local _, fallback_nvim = deps_fixture({}, {}, {}, { nvim = true })
  H.equal(Actions.resolve_editor(fallback_nvim), { "nvim" })
  local _, fallback_vi = deps_fixture({}, {}, {}, {})
  H.equal(Actions.resolve_editor(fallback_vi), { "vi" })
  H.equal(Actions.editor_argv({ "code", "--wait" }, "/repo/a.lua", 7, 3), { "code", "--wait", "--goto", "/repo/a.lua:7:3" })
  H.equal(Actions.editor_argv({ "hx" }, "/repo/a.lua", 7, 3), { "hx", "--", "/repo/a.lua:7:3" })

  local huge = string.rep("a", 65537)
  H.rejects(function() Actions.execute("copy", { value = huge }, nil, ctx, deps) end, "64 KiB copy limit")
  H.rejects(function() Actions.execute("paste", { value = huge }, nil, ctx, deps) end, "64 KiB paste limit")
end)
