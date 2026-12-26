-- `wc3.bni` text read and changed a setting at a time, the rest of it
-- (comments, order, blank lines) as it is. A port of
-- `extension/manifest-edit.js`.

local M = {}

--- A value as `wc3.bni` writes it: as it is, or quoted as a JASS string
--- when it has anything but letters, digits and `_ . / : -`.
function M.value(v)
  if v:match('^[%w%._/:%-]+$') then return v end
  return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
end

--- A value as written, read back: a JASS string unquoted, else trimmed.
--- (Manual scan: Lua patterns have no alternation.)
function M.unvalue(raw)
  local t = raw:match('^%s*(.-)%s*$') or raw
  if #t < 2 or t:sub(1, 1) ~= '"' or t:sub(-1) ~= '"' then return t end
  local inner = t:sub(2, -2)
  local i = 1
  while i <= #inner do
    local c = inner:sub(i, i)
    if c == '\\' then
      i = i + 2
    elseif c == '"' then
      return t -- an unescaped quote inside: not one JASS string
    else
      i = i + 1
    end
  end
  return (inner:gsub('\\(.)', function(c)
    if c == 'n' then return '\n'
    elseif c == 'r' then return '\r'
    elseif c == 't' then return '\t'
    end
    return c
  end))
end

local function split_lines(text)
  local out = {}
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    out[#out + 1] = line:gsub('\r$', '')
  end
  -- `text:split('\n')` keeps a trailing '' for a final newline; the
  -- gmatch above does too (the block after the last \n is taken
  -- because we appended one). Trim the artifact when text ended
  -- without a newline.
  if text:sub(-1) ~= '\n' and out[#out] == '' then
    out[#out] = nil
  end
  return out
end
M.split_lines = split_lines

local function eol(text)
  return text:find('\r\n', 1, true) and '\r\n' or '\n'
end

--- The sections of `text`, in order: {name, line, end, items={{key, raw, line}}}.
--- The leading pseudo-section (before any header) is prepended when it
--- has items, as in the JS (`sections.slice(1).concat(leading or [])`:
--- named sections first, the leading one last).
function M.parse(text)
  local lines = split_lines(text)
  local sections = { { name = '', line = -1, ['end'] = 0, end_ = 0, items = {} } }
  local current = sections[1]
  for i, l in ipairs(lines) do
    local t = l:match('^%s*(.-)%s*$')
    if t ~= '' and t:sub(1, 2) ~= '//' then
      local head = t:match('^%[([^%]]*)%]')
      if head then
        current = { name = head:match('^%s*(.-)%s*$'), line = i - 1, end_ = i, items = {} }
        -- JS field is `end` (reserved-ish in Lua only as a keyword;
        -- use end_ and expose .end via metatable-free duplicate key)
        current['end'] = i
        current.end_ = i
        sections[#sections + 1] = current
      else
        local eq = t:find('=', 1, true)
        if eq then
          local key = t:sub(1, eq - 1):match('^%s*(.-)%s*$')
          current.items[#current.items + 1] = { key = key, raw = t:sub(eq + 1), line = i - 1 }
          current['end'] = i
          current.end_ = i
        end
      end
    end
  end
  local out = {}
  for i = 2, #sections do out[#out + 1] = sections[i] end
  if #sections[1].items > 0 then out[#out + 1] = sections[1] end
  return out
end

function M.section_of(text, name, index)
  index = index or 0
  local found = {}
  for _, s in ipairs(M.parse(text)) do
    if s.name == name then found[#found + 1] = s end
  end
  return found[index + 1]
end

--- The raw values of `key` in the (index-th) `[section]`, in order.
function M.get(text, section, key, index)
  local s = M.section_of(text, section, index or 0)
  local out = {}
  if not s then return out end
  for _, item in ipairs(s.items) do
    if item.key == key then out[#out + 1] = item.raw:match('^%s*(.-)%s*$') end
  end
  return out
end

--- `text` with `key` in the (index-th) `[section]` set to `raws` (each
--- written as it is; quote them with `value` first), a line each.
function M.set(text, section, key, raws, index)
  local nl = eol(text)
  local lines = split_lines(text)
  local s = M.section_of(text, section, index or 0)
  if not s then
    if #raws == 0 then return text end
    local tail = {}
    for i, l in ipairs(lines) do tail[i] = l end
    if tail[#tail] == '' then tail[#tail] = nil end
    local body = {}
    for _, r in ipairs(raws) do body[#body + 1] = key .. '=' .. r end
    local gap = (#tail > 0 and tail[#tail]:match('^%s*$') == nil) and { '' } or {}
    local joined = {}
    for _, l in ipairs(tail) do joined[#joined + 1] = l end
    for _, l in ipairs(gap) do joined[#joined + 1] = l end
    joined[#joined + 1] = '[' .. section .. ']'
    for _, l in ipairs(body) do joined[#joined + 1] = l end
    joined[#joined + 1] = ''
    return table.concat(joined, nl)
  end
  local at = {}
  local at_set = {}
  for _, item in ipairs(s.items) do
    if item.key == key then
      at[#at + 1] = item.line
      at_set[item.line] = true
    end
  end
  local after = #at > 0 and at[#at] or (s.end_ - 1)
  local out = {}
  local k = 1
  for i, l in ipairs(lines) do
    local line0 = i - 1
    if at_set[line0] then
      if k <= #raws then
        local indent = l:match('^%s*') or ''
        out[#out + 1] = indent .. key .. '=' .. raws[k]
        k = k + 1
      end
    else
      out[#out + 1] = l
    end
    if line0 == after then
      while k <= #raws do
        out[#out + 1] = key .. '=' .. raws[k]
        k = k + 1
      end
    end
  end
  return table.concat(out, nl)
end

--- `text` with another `[section]` at its end, its settings `items`
--- ([key, raw] pairs).
function M.add_section(text, section, items)
  local nl = eol(text)
  local lines = split_lines(text)
  local tail = {}
  for i, l in ipairs(lines) do tail[i] = l end
  if tail[#tail] == '' then tail[#tail] = nil end
  local gap = (#tail > 0 and tail[#tail]:match('^%s*$') == nil) and { '' } or {}
  local out = {}
  for _, l in ipairs(tail) do out[#out + 1] = l end
  for _, l in ipairs(gap) do out[#out + 1] = l end
  out[#out + 1] = '[' .. section .. ']'
  for _, item in ipairs(items) do out[#out + 1] = item[1] .. '=' .. item[2] end
  out[#out + 1] = ''
  return table.concat(out, nl)
end

--- Two settings files read as one: a section `wc3.local.bni` has
--- replaces the same section of `wc3.bni` whole (a port of `inForce`).
function M.in_force(main, local_text)
  local replaced = {}
  for _, s in ipairs(M.parse(local_text or '')) do
    if s.line >= 0 then replaced[s.name] = true end
  end
  if next(replaced) == nil then return main or '' end
  local out = {}
  local skip = false
  for _, l in ipairs(split_lines(main or '')) do
    local t = l:match('^%s*(.-)%s*$')
    local head = t:match('^%[([^%]]*)%]')
    if head then skip = replaced[head:match('^%s*(.-)%s*$')] == true end
    if not skip or t == '' or t:sub(1, 2) == '//' then out[#out + 1] = l end
  end
  for _, l in ipairs(split_lines(local_text or '')) do out[#out + 1] = l end
  return table.concat(out, '\n')
end

--- `text` without the `index`th `[section]`: its header and settings,
--- and the comments and blank lines between them (not those above it).
function M.remove_section(text, section, index)
  local nl = eol(text)
  local s = M.section_of(text, section, index or 0)
  if not s then return text end
  local lines = split_lines(text)
  local out = {}
  for i = 1, s.line do out[#out + 1] = lines[i] end
  for i = s.end_ + 1, #lines do out[#out + 1] = lines[i] end
  return table.concat(out, nl)
end

--- The builds of a manifest's text: each `[build]`'s line and name
--- (`manifestBuilds` in `extension.js`).
function M.builds_of(text)
  local out = {}
  local current = nil
  for i, raw in ipairs(split_lines(text)) do
    local t = raw:gsub('//.*$', ''):match('^%s*(.-)%s*$')
    local head = t:match('^%[([^%]]*)%]')
    if head then
      if head:match('^%s*(.-)%s*$') == 'build' then
        current = { line = i - 1, name = '' }
        out[#out + 1] = current
      else
        current = nil
      end
    else
      local name = t:match('^name%s*=%s*(.*)$')
      if current and name and current.name == '' then
        current.name = name:match('^"(.*)"$') or name
      end
    end
  end
  return out
end

--- The smallest edit from `before` to `after`, by lines (for applying
--- a regenerated text into a buffer without moving the cursor).
function M.line_diff(before, after)
  local a = split_lines(before)
  local b = split_lines(after)
  local start = 0
  while start < #a and start < #b and a[start + 1] == b[start + 1] do
    start = start + 1
  end
  local ea, eb = #a, #b
  while ea > start and eb > start and a[ea] == b[eb] do
    ea = ea - 1
    eb = eb - 1
  end
  local lines = {}
  for i = start + 1, eb do lines[#lines + 1] = b[i] end
  return { start = start, end_ = ea, lines = lines }
end

return M
