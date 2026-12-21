local directory = debug.getinfo(1, "S").source:gsub("^@", ""):match("(.*/)")
local H = dofile(directory .. "harness.lua")(assert(_G.H))
local function decode_base64(encoded)
  local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  return (encoded:gsub("....", function(block)
    local a = alphabet:find(block:sub(1, 1), 1, true) - 1
    local b = alphabet:find(block:sub(2, 2), 1, true) - 1
    local c_char, d_char = block:sub(3, 3), block:sub(4, 4)
    local c = c_char == "=" and 0 or alphabet:find(c_char, 1, true) - 1
    local d = d_char == "=" and 0 or alphabet:find(d_char, 1, true) - 1
    local value = a * 262144 + b * 4096 + c * 64 + d
    local bytes = string.char(math.floor(value / 65536) % 256, math.floor(value / 256) % 256, value % 256)
    return bytes:sub(1, c_char == "=" and 1 or d_char == "=" and 2 or 3)
  end))
end
local function copied(ui)
  local result = {}
  for _, value in ipairs(ui:copies()) do result[#result + 1] = decode_base64(value) end
  return result
end
local function row(frame, number)
  for _, item in ipairs(frame.rows) do if item.row == number then return item.text end end
end

H.test("Rex embedded Lua paints fixed colored hints and sends only the selected token through OSC 52", function(test)
  local fixture = H.fixture(test)
  fixture:new_session("header  \r\n  https://example.test/a?q=x, tail /tmp/项目.ts:2\r\n界 é 项目.ts : end\r\n")
  fixture:popup()
  local ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  local frame = ui:frame()
  H.equal(row(frame, 1), "header  ")
  H.contains(row(frame, 2) or "", "ttps://example.test/a?q=x")
  H.contains(row(frame, 3) or "", "界 é")
  H.contains(frame.raw, "\27[0;1;30;48;5;14ma\27[0;38;5;11mttps://example.test")
  H.contains(frame.raw, "\27[0;2;38;5;8mheader")
  ui:press("s")
  ui:done()
  H.equal(copied(ui), { "/tmp/项目.ts:2" }, "OSC 52 must preserve exact UTF-8 bytes, not painted hint characters")
  H.contains(fixture:call({ "capture", "-s", fixture.session, "-b", fixture.source, "--trim" }), "https://example.test/a?q=x")
end)

H.test("a dense large viewport paints and copies a long UTF-8 token without registry overflow", function(test)
  local fixture = H.fixture(test)
  local columns, rows = 240, 80
  local value = "https://copy.test/" .. string.rep("界", 512) .. string.rep("x", 4096)
  fixture:new_session(string.rep(string.rep(" ", columns - 1) .. "x\r\n", 40) .. value .. "\r\n")
  fixture:popup()
  -- A persistent owner keeps the synthetic source at a real desktop-sized viewport.
  -- One-shot resize requests lose to the existing owner's 80x24 preference.
  local ready = fixture.directory .. "/owner-ready"
  local script = "local o,e=rex.session.own_block{block_ids={rex.block_id}}; assert(o,e); "
    .. "local s,se=rex.block.call('com.superlogical.terminal','resize',{block_id=rex.block_id,columns=240,rows=80}); assert(s,se); "
    .. "local f=assert(io.open(" .. H.json(ready) .. ",'w')); f:write('ready'); f:close(); rex.sleep(60)"
  local owner = assert(rex.exec.start({ fixture.rexbin, "--server", fixture.server_address, "--autostart=false",
    "do", "-s", fixture.session, "-b", fixture.source, "-e", script }, { env = fixture.env, stdout = false }))
  test:after(function() if owner:running() then owner:kill("SIGTERM") end; owner:wait(10) end)
  H.wait(function()
    if not owner:running() then error(assert(owner:wait(1)).stderr, 0) end
    return H.read(ready) == "ready"
  end, "The synthetic terminal owner did not resize the source")
  local size = fixture:json({ "block", "call", "-s", fixture.session, "-b", fixture.source, "size" })
  H.equal({ size.columns, size.rows }, { columns, rows })
  local ui = H.terminal(test, fixture, { columns = columns, rows = rows })
  H.wait(function()
    local output = ui:output()
    assert(not output:find("registry overflow", 1, true), output:match("Pluck: [^\r\n]+"))
    return output:find("tokens · hint: _", 1, true)
  end, "The dense picker did not paint")
  ui:press("a")
  ui:expect("Copy")
  ui:press("\r")
  ui:done()
  H.equal(copied(ui), { value }, "A large frame and long copy must preserve the exact UTF-8 bytes")
  H.equal(require("pluck.collect.snapshot").plain_snapshot(string.rep("\27[31mx\27[0m\t", 70000)), string.rep("x ", 70000),
    "ANSI-heavy captures must also sanitize without overflowing Rex's registry")
end)

H.test("Escape cancels without OSC 52 or source input; bracketed paste never selects hints", function(test)
  local fixture = H.fixture(test)
  fixture:new_session("https://example.test/\r\n")
  fixture:popup()
  local ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  ui:press("\27")
  ui:done()
  H.equal(copied(ui), {})
  H.contains(fixture:call({ "capture", "-s", fixture.session, "-b", fixture.source, "--trim" }), "https://example.test/")
end)

H.test("multi-letter hints wait for completion, Backspace clears, resize clears partial input, and paste is ignored", function(test)
  local fixture = H.fixture(test)
  local lines = {}
  for index = 0, 24, 2 do
    lines[#lines + 1] = "https://example.test/" .. index .. " https://example.test/" .. (index + 1)
  end
  lines[#lines + 1] = "https://example.test/26"
  fixture:new_session(table.concat(lines, "\r\n") .. "\r\n")
  fixture:popup()
  local ui = H.terminal(test, fixture)
  ui:expect("27 tokens")
  ui:press("a", "hint: a")
  H.equal(copied(ui), {})
  local offset = #ui:output() + 1
  ui:resize(true)
  ui:expect("hint: _", offset)
  offset = #ui:output() + 1
  ui:resize(false)
  ui:expect("27 tokens", offset)
  ui:press("a", "hint: a")
  ui:press("\127", "hint: _")
  ui:press("\27[200~aa\27[201~")
  ui:press("s", "hint: s")
  assert(ui.child:running(), "Paste must not copy or close the picker")
  ui:press("a")
  ui:expect("Copy")
  ui:press("\r")
  ui:done()
  H.equal(copied(ui), { "https://example.test/26" }, "Hints in later rows must remain selectable after resize")
end)

H.test("the picker clips without reflow, makes hidden hints unselectable, and accepts only cancel on a one-column terminal", function(test)
  local fixture = H.fixture(test)
  local lines = {}
  for index = 0, 11 do lines[#lines + 1] = "https://example.test/" .. index end
  fixture:new_session(table.concat(lines, "\r\n") .. "\r\n")
  fixture:popup()
  local ui = H.terminal(test, fixture)
  ui:expect("12 tokens")
  local offset = #ui:output() + 1
  ui:resize(true)
  ui:expect("12 tokens", offset)
  H.equal(#ui:frame().rows, 4, "Resize must crop the frozen screen to four rows")
  H.equal(row(ui:frame(), 1), "attps://exam", "Narrowing must clip rather than reflow the original row")
  ui:press("g", "hint: _")
  H.equal(copied(ui), {})
  assert(ui.child:running())
  ui:resize(false)
  ui:press("a")
  ui:expect("Copy")
  ui:press("\r")
  ui:done()
  H.equal(copied(ui), { "https://example.test/0" })

  local tiny = H.fixture(test)
  tiny:new_session("https://example.test/\r\n")
  tiny:popup()
  local small = H.terminal(test, tiny, { rows = 8, columns = 1 })
  small:expect("resize to select")
  small:press("a\27")
  small:done()
  H.equal(copied(small), {})
end)

H.test("a real pinned Rex tail capture aligns paged UTF-8 data and offers only the latest screen", function(test)
  local fixture = H.fixture(test)
  fixture:new_session({ command = "i=0; while [ $i -lt 30000 ]; do printf '界'; i=$((i+1)); done; printf '\\r\\n/tmp/latest.txt\\r\\n'; exec sleep 60" })
  H.wait(function()
    local output = fixture:call({ "capture", "-s", fixture.session, "-b", fixture.source, "--trim" }, true)
    return output.ok and output.stdout:find("/tmp/latest.txt", 1, true)
  end, "The large source fixture did not finish printing", 15)
  fixture:popup()
  local ui = H.terminal(test, fixture, { rows = 48 })
  ui:expect("1 tokens")
  ui:press("a")
  ui:done()
  H.equal(copied(ui), { "/tmp/latest.txt" })
end)

H.test("the automatically zoomed composition captures visible tiled/floating terminals but not another tab or the picker", function(test)
  local fixture = H.fixture(test)
  fixture:new_session("LEFT\r\nhttps://left.test/\r\nhttps://shared.test/\r\n")
  local split = fixture:json({ "split", "-s", fixture.session, "-b", fixture.source, "--split=right", "--ratio", "50", "--focus=false", "--json", "--", "/bin/sh", "-c", "printf '%b' 'RIGHT\\r\\nhttps://right.test/\\r\\nhttps://shared.test/\\r\\n'; exec sleep 60" })
  local right = split.block_ids[1]
  fixture.env.REX_BLOCK = fixture.source
  local float_script = "local c,e=rex.session.new_layer{window_id=" .. H.json(fixture.window)
    .. ",bounds={0.55,0.45,0.4,0.45},focus=false,layout=rex.layout.block{flavor='com.superlogical.terminal.shell',options={command={'/bin/sh','-c',\"printf '%b' 'FLOAT\\\\r\\\\nhttps://float.test/\\\\r\\\\n'; exec sleep 60\"},exit={on_completion=false}}}}; if not c then error(e) end; return c"
  local floating = fixture:script(float_script).block_ids[1]
  local other = fixture:json({ "window", "new", "-s", fixture.session, "Hidden", "--focus=false", "--json", "--", "/bin/sh", "-c", "printf '%b' 'https://forbidden-other-tab.test/\\r\\n'; exec sleep 60" })
  assert(other.window_id ~= fixture.window)
  local popup = fixture:popup()
  local ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  local frame = ui:frame()
  assert(not frame.raw:find("forbidden-other-tab.test", 1, true), "Do not capture another tab")
  H.contains(row(frame, 1) or "", "LEFT")
  H.contains(frame.raw, "ttps://right.test/")
  H.contains(frame.raw, "ttps://float.test/")
  ui:press("d")
  ui:expect("Copy")
  ui:press("\r")
  ui:done()
  H.equal(copied(ui), { "https://right.test/" })
  local view = fixture:view()
  local window
  for _, item in ipairs(view.windows) do if item.window_id == fixture.window then window = item end end
  assert(window and window.focused_block_id == fixture.source)
  assert(floating ~= popup.block_ids[1] and right ~= fixture.source)
end)

H.test("the bundled Pluck action zooms, hides and restores its frozen picker across reload, then restores the source view", function(test)
  local fixture = H.fixture(test)
  fixture:new_session("VISIBLE\r\nhttps://visible.test/\r\n")
  local neighbor = fixture:json({ "split", "-s", fixture.session, "-b", fixture.source,
    "--split=right", "--focus=false", "--shell=none", "--json", "--", "/bin/sh", "-c",
    "printf 'https://neighbor.test/\\r\\n'; exec sleep 60" }).block_ids[1]
  H.wait(function() return fixture:capture(neighbor):find("neighbor.test/", 1, true) end, "Neighbor did not paint")
  local found = 0
  for _, binding in ipairs(fixture:json({ "api", "call", "client.keymap", "{}" }).bindings) do
    if binding.action == "floaters_pluck_toggle" then
      H.equal(#binding.keys, 1)
      local parts = {}
      for part in binding.keys[1]:gmatch("[^+]+") do parts[#parts + 1] = part end
      table.sort(parts)
      H.equal(parts, { "cmd", "shift", "y" })
      found = found + 1
    end
  end
  H.equal(found, 1, "Pluck must be available through the normal Floaters setup")
  H.wait(function() return fixture:call({ "capture", "-s", fixture.session, "-b", fixture.source, "--trim" }):find("https://visible.test/", 1, true) end, "Source did not paint")
  for _, zoomed in ipairs({ false, true }) do
    if zoomed then fixture:call({ "zoom", "-s", fixture.session, fixture.source, "--on" }) end
    local before = fixture:view()
    local size = fixture:json({ "block", "call", "-s", fixture.session, "-b", fixture.source, "size" })
    local original = fixture:call({ "capture", "-s", fixture.session, "-b", fixture.source, "--trim" })
    local opened = fixture:json({ "do", "floaters_pluck_toggle", "-s", fixture.session, "-b", fixture.source })
    local picker = opened.block_ids[1]
    H.wait(function() return fixture:call({ "capture", "-s", fixture.session, "-b", picker, "--trim" }):find("ttps://visible.test/", 1, true) end, "Configured Lua picker did not paint")
    local screen = fixture:capture(picker)
    if zoomed then
      assert(not screen:find("neighbor.test/", 1, true), "A pre-zoomed source must exclude its hidden neighbor")
    else
      H.contains(screen, "neighbor.test/")
    end
    fixture:call({ "config", "reload" })
    local process = fixture:json({ "block", "call", "-s", fixture.session, "-b", picker, "process" })
    fixture:call({ "do", "floaters_pluck_toggle", "-s", fixture.session, "-b", picker })
    H.equal(fixture:view().windows[1].focused_block_id, fixture.source)
    fixture:call({ "do", "floaters_pluck_toggle", "-s", fixture.session, "-b", fixture.source })
    local after = fixture:json({ "block", "call", "-s", fixture.session, "-b", picker, "process" })
    H.equal(after.child.pid, process.child.pid, "Showing Pluck must keep the same frozen picker process")
    local window = fixture:view().windows[1]
    H.equal(window.focused_block_id, picker)
    H.equal(window.zoomed_block_id, picker)
    H.equal(#window.layers, #before.windows[1].layers + 1)
    fixture:call({ "send-key", "-s", fixture.session, "-b", picker, "escape" })
    H.wait(function() for _, block in ipairs(fixture:blocks()) do if block.block_id == picker then return false end end; return true end, "Cancelled picker remained")
    local after = fixture:view()
    H.equal(after.windows, before.windows, "Cancellation must restore the exact source view")
    H.equal(fixture:json({ "block", "call", "-s", fixture.session, "-b", fixture.source, "size" }), size)
    H.equal(fixture:call({ "capture", "-s", fixture.session, "-b", fixture.source, "--trim" }), original)
  end
  fixture:no_node()
end)

H.test("Pluck honors Rex 1.0+ dual zoom when invoked over a zoomed tiled pane with a visible floater", function(test)
  local fixture = H.fixture(test)
  fixture:new_session("ZOOMED_TILED\r\nhttps://zoomed-tiled.test/\r\n")
  local neighbor = fixture:json({ "split", "-s", fixture.session, "-b", fixture.source,
    "--split=right", "--focus=false", "--shell=none", "--json", "--", "/bin/sh", "-c",
    "printf 'https://hidden-neighbor.test/\\r\\n'; exec sleep 60" }).block_ids[1]
  H.wait(function() return fixture:capture(neighbor):find("hidden-neighbor.test/", 1, true) end, "Neighbor did not paint")
  fixture:call({ "zoom", "-s", fixture.session, fixture.source, "--on" })
  local floater = fixture:json({ "api", "call", "session.new_layer", H.json({ session_id = fixture.session,
    window_id = fixture.window, bounds = { 0.5, 0.5, 0.45, 0.45 }, focus = true, layout = { block = {
      flavor = "com.superlogical.terminal.shell", label = "Visible floater", options = {
        command = { "/bin/sh", "-c", "printf 'https://visible-floater.test/\\r\\n'; exec sleep 60" },
      },
    } } }) }).block_ids[1]
  H.wait(function() return fixture:capture(floater):find("visible-floater.test/", 1, true) end, "Floater did not paint")
  local opened = fixture:json({ "do", "floaters_pluck_toggle", "-s", fixture.session, "-b", floater })
  local picker = opened.block_ids[1]
  H.wait(function() return fixture:capture(picker):find("ttps://zoomed-tiled.test/", 1, true) end, "Pluck did not paint zoomed tiled pane")
  local screen = fixture:capture(picker)
  H.contains(screen, "ttps://visible-floater.test/")
  assert(not screen:find("hidden-neighbor.test/", 1, true), "Dual-zoom Pluck must exclude hidden tiled neighbors")
  fixture:call({ "send-key", "-s", fixture.session, "-b", picker, "escape" })
  H.wait(function() for _, block in ipairs(fixture:blocks()) do if block.block_id == picker then return false end end; return true end, "Cancelled picker remained")
  local after = fixture:view().windows[1]
  H.equal(after.focused_block_id, floater)
  H.equal(after.tiled_zoomed_block_id, fixture.source)
  fixture:no_node()
end)

H.test("Pluck opens the fzf action picker for URLs and existing files (Copy, Open, Paste) while plain tokens copy directly", function(test)
  local fixture = H.fixture(test)
  local existing = fixture.directory .. "/existing note.txt"
  local open_log = fixture.directory .. "/open-args"
  H.write(existing, "hello\n")
  -- Intercept `rex open` without opening a real desktop browser/app; forward all other commands to real rex.
  local wrapper = fixture.bin .. "/rex-open-spy"
  H.write(wrapper, "#!/bin/sh\nfor arg in \"$@\"; do\n  if [ \"$arg\" = open ]; then\n    printf '%s\\n' \"$@\" > "
    .. H.quote(open_log) .. "\n    exit 0\n  fi\ndone\nexec " .. H.quote(fixture.rexbin) .. " \"$@\"\n")
  H.command({ "chmod", "700", wrapper })

  -- 1) Plain token (SHA) copies immediately without invoking fzf.
  fixture:new_session("commit deadbeef1234 and dir " .. fixture.directory .. "\r\n")
  fixture:popup()
  local saved_fzf = fixture.env.REX_FLOATERS_FZF
  fixture.env.REX_FLOATERS_FZF = "/missing-fzf"
  local ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  ui:press("a")
  ui:done()
  H.equal(copied(ui), { "deadbeef1234" }, "Plain tokens must copy immediately without opening fzf")

  -- 2) Directory path is not openable via rex open, so it also copies immediately without fzf.
  fixture:popup()
  ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  ui:press("s")
  ui:done()
  H.equal(copied(ui), { fixture.directory }, "Directories must copy directly without offering rex open")
  fixture.env.REX_FLOATERS_FZF = saved_fzf

  -- 3) URL opens the action picker: Esc cancels cleanly without copying or opening.
  fixture:new_session("https://open-me.test/path\r\n")
  fixture:popup()
  fixture.env.REX_FLOATERS_REX = wrapper
  ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  ui:press("a")
  ui:expect("Copy"); ui:expect("Open"); ui:expect("Paste")
  ui:press("\27")
  ui:done()
  H.equal(copied(ui), {})
  assert(not H.read(open_log), "Cancelling the action picker must not run rex open")

  -- 4) URL Open runs `rex open` with the URL and skips clipboard copy.
  fixture:popup()
  ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  ui:press("a")
  ui:expect("Open")
  ui:press("open"); ui:press("\r")
  ui:done()
  H.equal(copied(ui), {})
  H.contains(H.read(open_log) or "", "open\n--\nhttps://open-me.test/path\n")

  -- 5) Existing file with :line:col opens the action picker and launches the editor in a new Rex floating pane.
  local editor_log = fixture.directory .. "/editor-args"
  local fake_nvim = fixture.bin .. "/nvim"
  H.write(fake_nvim, "#!/bin/sh\nprintf '%s\\n' \"$PWD\" \"$@\" > " .. H.quote(editor_log) .. "\nexec sleep 60\n")
  H.command({ "chmod", "700", fake_nvim })
  fixture.env.REX_FLOATERS_EDITOR = fake_nvim
  local line_file = fixture.directory .. "/sample.lua"
  H.write(line_file, "return 1\n")
  fixture:new_session("error at sample.lua:12:5\r\n")
  fixture:popup()
  ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  ui:press("a")
  ui:expect("Open in nvim at 12:5")
  ui:press("open"); ui:press("\r")
  local result = assert(ui.child:wait(10))
  H.equal(result.code, 0, ui:output():sub(-1000) .. result.stderr)
  H.equal(copied(ui), {})
  H.wait(function() return H.read(editor_log) end, "Pluck did not launch the editor floater")
  H.equal(H.read(editor_log), fixture.directory .. "\n+call cursor(12,5)\n--\n" .. line_file .. "\n")
  -- The new editor floating pane should now be focused in the window.
  local editor_block = fixture:view().windows[1].focused_block_id
  assert(editor_block and editor_block ~= fixture.source and editor_block ~= fixture.popup_block, "Editor floater did not take focus")
  fixture:call({ "block", "close", "-s", fixture.session, editor_block })
  fixture.env.REX_FLOATERS_EDITOR = nil

  -- 6) Paste sends the token directly into the invoking source pane via com.superlogical.terminal.input.
  local pasted_file = fixture.directory .. "/pasted"
  fixture:new_session({ command = "printf 'https://paste-me.test/ok\\r\\n'; read -r line; printf '%s' \"$line\" > " .. H.quote(pasted_file) .. "; exec sleep 60" })
  H.wait(function() return fixture:capture(fixture.source):find("https://paste-me.test/ok", 1, true) end, "Paste source did not paint")
  fixture:popup()
  fixture.env.REX_FLOATERS_REX = fixture.rexbin
  ui = H.terminal(test, fixture)
  ui:expect("tokens · hint: _")
  ui:press("a")
  ui:expect("Paste")
  ui:press("paste"); ui:press("\r")
  ui:done()
  H.equal(copied(ui), {})
  fixture:call({ "send-key", "-s", fixture.session, "-b", fixture.source, "enter" })
  H.wait(function() return H.read(pasted_file) == "https://paste-me.test/ok" end, "Pluck Paste did not deliver the token to the invoking pane")
  fixture:no_node()
end)

H.test("a deliberately mismatched server refuses capture without falling back to a different pane", function(test)
  local fixture = H.fixture(test)
  fixture:new_session("https://wrong.test/\r\n")
  fixture:popup()
  local env = {}
  for key, value in pairs(fixture.env) do env[key] = value end
  env.REX_TEST_PTY_OUTPUT = fixture.directory .. "/unverified-output"
  H.write(env.REX_TEST_PTY_OUTPUT, "")
  fixture.origin.server_id = "server:wrong"
  local argv = { "python3", fixture.root .. "/tests/terminal.py", "/bin/sh", fixture.root .. "/launch.sh",
    H.json({ entry = fixture:entry(), window = fixture.window, focus = fixture.source, zoom = "" }) }
  local child = assert(rex.exec.start(argv, { env = env, cwd = fixture.directory, stdin = true }))
  test:after(function() if child:running() then child:kill("SIGTERM") end; child:wait(10) end)
  local output = function() return H.read(env.REX_TEST_PTY_OUTPUT) or "" end
  local ok, err = pcall(H.wait, function() return output():find("The Rex server or picker changed", 1, true) end, "Expected server verification failure", 10)
  if not ok then if child:running() then child:kill("SIGTERM") end; local result = child:wait(3); error(tostring(err) .. (result and result.stderr or ""), 0) end
  local result = assert(child:wait(15))
  H.equal(result.code, 1, result.stderr .. output())
  assert(output():match("\27%]52;c;([^\7]*)\7") == nil, "A failed verification must not copy")
  fixture:no_node()
end)
