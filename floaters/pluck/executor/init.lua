local directory = debug.getinfo(1, "S").source:gsub("^@", ""):match("(.*/)")
local Picker = dofile(directory .. "../../../lib/picker.lua")
local Actions = require("pluck.executor.actions")
local collect = require("pluck.collect")
local Snapshot = require("pluck.collect.snapshot")
local concat = require("pluck.collect.concat")
local UI = require("pluck.executor.ui")

local b64_chars = {}
do
  local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i = 1, 64 do b64_chars[i] = alphabet:sub(i, i) end
end
local function base64(text)
  local out, len = {}, #text
  for index = 1, len, 3 do
    local a, b, c = text:byte(index, index + 2)
    b, c = b or 0, c or 0
    local value = a * 65536 + b * 256 + c
    local n = #out
    out[n + 1] = b64_chars[math.floor(value / 262144) % 64 + 1]
    out[n + 2] = b64_chars[math.floor(value / 4096) % 64 + 1]
    out[n + 3] = index + 1 <= len and b64_chars[math.floor(value / 64) % 64 + 1] or "="
    out[n + 4] = index + 2 <= len and b64_chars[value % 64 + 1] or "="
  end
  return concat(out)
end
local function clean_message(message)
  message = tostring(message)
  local out, cursor = {}, 1
  while cursor <= #message do
    local cp, after = Snapshot.codepoint(message, cursor)
    if cp <= 0x1F or cp >= 0x7F and cp <= 0x9F then out[#out + 1] = " "
    else out[#out + 1] = message:sub(cursor, after - 1) end
    cursor = after
  end
  return concat(out)
end
local function compact_title(text, limit)
  local cleaned = clean_message(text)
  if Snapshot.cell_width(cleaned) <= limit then return cleaned end
  local out, used = {}, 0
  for _, segment in ipairs(Snapshot.segments(cleaned)) do
    local width = Snapshot.cell_width(segment)
    if used + width > limit - 1 then break end
    out[#out + 1] = segment
    used = used + width
  end
  return concat(out) .. "…"
end

return function(ctx)
  local ok, err = pcall(function()
    local snapshot, tokens = collect(ctx)
    local selected = UI.pick_token(snapshot, tokens)
    if selected ~= nil then
      local deps = Actions.default_deps(function(value)
        io.write("\27]52;c;", base64(value), "\7"); io.flush()
      end)
      local list, open_target = Actions.available(selected, ctx, deps)
      local action = list[1].value
      if #list > 1 then
        local picked = Picker.choose("Pluck · " .. compact_title(selected.value, 72), list, { multiple = false })
        if not picked then return end
        action = picked[1]
      end
      Actions.execute(action, selected, open_target, ctx, deps)
    end
  end)
  if not ok then io.stderr:write("Pluck: ", clean_message(err), "\n"); io.stderr:flush() end
  return ok and 0 or 1
end
