-- Screen transitions (`:Wc3Transitions`): the transitions of wc3-run's
-- natives (`wc3 transitions`), picked and configured in the terminal,
-- their script (`wc3 transitions code`) inserted into the buffer the
-- command was run from. The browser's WebGL preview is the extension's
-- page; here it is the picker and the generated JASS/Zinc.

local util = require('neowar.util')
local project = require('neowar.project')
local pick = require('neowar.pick')

local M = {}

local function clean(v)
  if type(v) ~= 'table' then return v end
  local out = {}
  for k, item in pairs(v) do
    if item ~= vim.NIL then out[k] = clean(item) end
  end
  return out
end

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function trim_end(s)
  return ((s or ''):gsub('[%s]+$', ''))
end

local function numstr(x)
  if type(x) ~= 'number' then return tostring(x) end
  if x == math.floor(x) and math.abs(x) < 1e15 then return ('%d'):format(x) end
  return tostring(x)
end

--- The catalogue (`wc3 transitions`), cached for the session.
function M.fetch_catalogue(cb, force)
  if M._catalogue and not force then return cb(M._catalogue) end
  project.run_wc3({ 'transitions' }, {}, function(r)
    if r.code ~= 0 then
      return cb(nil, trim(r.err) ~= '' and trim(r.err) or ('wc3 transitions: exit code ' .. tostring(r.code)))
    end
    local ok, list = pcall(vim.json.decode, r.out or '')
    if not ok or type(list) ~= 'table' then
      return cb(nil, 'wc3 transitions: the answer is not JSON')
    end
    for i, t in ipairs(list) do list[i] = clean(t) end
    M._catalogue = list
    cb(list)
  end)
end

--- A transition's script: `asked` is `{name, seconds, params, language}`;
--- `cb(text|nil, error)`.
function M.code(asked, cb)
  local input = asked
  if next(asked.params or {}) == nil then
    input = vim.deepcopy(asked)
    input.params = nil
  end
  project.run_wc3({ 'transitions', 'code' }, { input = vim.json.encode(input) }, function(r)
    if r.code ~= 0 then
      local err = trim(r.err)
      return cb(nil, err ~= '' and err or ('wc3 transitions code: exit code ' .. tostring(r.code)))
    end
    cb(trim(r.out))
  end)
end

--- The default value shown for a parameter (a colour's 0..1 as 0..255,
--- as `wc3 transitions code` takes them).
function M.format_default(p)
  local d = p.default or {}
  if p.kind == 'boolean' then
    return (d[1] and d[1] ~= 0) and 'true' or 'false'
  elseif p.kind == 'color' then
    local out = {}
    for i = 1, 4 do
      local x = d[i]
      if x == nil then x = 1 end
      out[#out + 1] = tostring(math.floor(x * 255 + 0.5))
    end
    return table.concat(out, ', ')
  elseif p.kind == 'vector' then
    local out = {}
    for i = 1, #d do out[#out + 1] = numstr(d[i]) end
    return table.concat(out, ', ')
  end
  return d[1] ~= nil and numstr(d[1]) or ''
end

--- A value as the prompt asks for it.
function M.format_value(p, value)
  if p.kind == 'boolean' then
    return value and 'true' or 'false'
  elseif p.kind == 'vector' or p.kind == 'color' then
    local out = {}
    for _, x in ipairs(value or {}) do out[#out + 1] = numstr(x) end
    return table.concat(out, ', ')
  elseif type(value) == 'number' then
    return numstr(value)
  end
  return tostring(value)
end

--- A typed parameter value as JSON for `wc3 transitions code`, or nil +
--- why. Empty input means "leave at default" (nil with no error).
function M.parse_value(p, input)
  local s = trim(input)
  if s == '' then return nil end
  local kind = p.kind
  if kind == 'boolean' then
    local l = s:lower()
    if l == 'true' or l == '1' or l == 'yes' or l == 'on' then return true end
    if l == 'false' or l == '0' or l == 'no' or l == 'off' then return false end
    return nil, 'expected true or false'
  elseif kind == 'real' or kind == 'integer' then
    local n = tonumber(s)
    if not n then return nil, 'expected a number' end
    if kind == 'integer' and n ~= math.floor(n) then return nil, 'expected a whole number' end
    return n
  elseif kind == 'vector' or kind == 'color' then
    local nums = {}
    for part in s:gmatch('[^,%s]+') do
      local n = tonumber(part)
      if not n then
        return nil, kind == 'vector' and 'expected two numbers (x, y)'
          or 'expected red, green, blue, alpha (0 to 255)'
      end
      nums[#nums + 1] = n
    end
    local want = kind == 'vector' and 2 or 4
    if #nums ~= want then
      return nil, kind == 'vector' and 'expected two numbers (x, y)'
        or 'expected red, green, blue, alpha (0 to 255)'
    end
    return nums
  end
  return nil, 'this parameter cannot be set by a native'
end

--- The buffer's script language: Zinc in a Zinc buffer, JASS otherwise.
function M.language_for(buf)
  local ft = vim.bo[buf].filetype
  return ft == 'zinc' and 'zinc' or 'jass'
end

--- Insert `text` at `row`, `col` (0-based byte column) of `buf`, each
--- line at the cursor line's indent; returns the window's cursor to the
--- end of what was inserted.
function M.insert_code(buf, row, col, text)
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return nil, 'the buffer is gone'
  end
  if not vim.bo[buf].modifiable then return nil, 'the buffer is not modifiable' end
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
  -- A whitespace-only line: the cursor sits on its last space in normal
  -- mode; insert after the whole indent, not before that space.
  if line:match('^[ \t]*$') then col = #line end
  local before = line:sub(1, col)
  local indent = line:match('^[ \t]*') or ''
  local start = before:find('%S') and ('\n' .. indent) or ''
  local body = trim_end(text)
  local new = vim.split(body, '\n', { plain = true })
  local repl = vim.split(start .. table.concat(new, '\n' .. indent), '\n', { plain = true })
  vim.api.nvim_buf_set_text(buf, row, col, row, col, repl)
  local win = nil
  if vim.api.nvim_win_is_valid(0) and vim.api.nvim_win_get_buf(0) == buf then
    win = 0
  else
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(w) == buf then win = w; break end
    end
  end
  if win then
    local end_row, end_col
    if #repl == 1 then
      end_row, end_col = row, col + #repl[1]
    else
      end_row, end_col = row + #repl - 1, #repl[#repl]
    end
    pcall(vim.api.nvim_win_set_cursor, win, { end_row + 1, end_col })
  end
  return true
end

local function format_transition(t)
  local tags = (t.tags and #t.tags > 0) and (' [' .. table.concat(t.tags, ', ') .. ']') or ''
  return t.name .. (t.description and (' — ' .. t.description) or '') .. tags
end

local function menu(t, state, target, opts)
  local function back()
    menu(t, state, target, opts)
  end
  local items = {
    { key = 'insert', label = ('Insert script (%s)'):format(state.lang) },
    { key = 'time', label = ('Time — %ss (0 to 60)'):format(numstr(state.seconds)) },
  }
  local params = {}
  for _, p in ipairs(t.params or {}) do
    if p.kind ~= nil and p.kind ~= vim.NIL then
      params[#params + 1] = p
      local current = state.params[p.name]
      local shown = current ~= nil and M.format_value(p, current) or 'default'
      local desc = p.description and (' — ' .. p.description) or ''
      items[#items + 1] = {
        key = 'param', param = p,
        label = ("%s (%s): %s%s"):format(p.name, p.kind, shown, desc),
      }
    end
  end
  for _, name in ipairs(t.textures or {}) do
    local cur = state.params[name]
    items[#items + 1] = {
      key = 'texture', name = name,
      label = ("texture %s: %s"):format(name, cur and cur ~= '' and cur or '(none)'),
    }
  end
  items[#items + 1] = { key = 'cancel', label = 'Cancel' }
  pick.select(items, {
    prompt = t.name .. (t.description and (' — ' .. t.description) or ''),
    format_item = function(it) return it.label end,
  }, function(choice)
    if not choice or choice.key == 'cancel' then return end
    if choice.key == 'insert' then
      local asked = {
        name = t.name, seconds = state.seconds, language = state.lang,
      }
      if next(state.params) ~= nil then asked.params = state.params end
      M.code(asked, function(text, err)
        if err then
          util.error('WC3 Transitions: ' .. err)
          return
        end
        local ok, ierr = M.insert_code(target.buf, target.row, target.col, text)
        if not ok then return util.error('WC3 Transitions: ' .. tostring(ierr)) end
        util.info(('WC3: inserted the %s transition (%s)'):format(t.name, state.lang))
      end)
      return
    elseif choice.key == 'time' then
      vim.ui.input({
        prompt = 'Time, seconds (0 to 60): ',
        default = numstr(state.seconds),
      }, function(v)
        if v ~= nil then
          local n = tonumber(trim(v))
          if n and n >= 0 and n <= 60 then
            state.seconds = n
          else
            util.notify('WC3: time: a number 0 to 60.', vim.log.levels.WARN)
          end
        end
        back()
      end)
    elseif choice.key == 'param' then
      local p = choice.param
      local cur = state.params[p.name]
      vim.ui.input({
        prompt = p.name .. ' ' .. (p.description or ''),
        default = cur ~= nil and M.format_value(p, cur) or M.format_default(p),
      }, function(v)
        if v ~= nil then
          local value, perr = M.parse_value(p, v)
          if perr then
            util.notify('WC3: ' .. p.name .. ': ' .. perr, vim.log.levels.WARN)
          elseif value == nil then
            state.params[p.name] = nil
          else
            state.params[p.name] = value
          end
        end
        back()
      end)
    elseif choice.key == 'texture' then
      local name = choice.name
      vim.ui.input({
        prompt = 'Texture path for ' .. name .. ': ',
        default = state.params[name] or '',
      }, function(v)
        if v ~= nil then
          v = trim(v)
          state.params[name] = v ~= '' and v or nil
        end
        back()
      end)
    end
  end)
end

--- `:Wc3Transitions [name] [jass|zinc]`: pick a transition (Telescope
--- when installed) and its script, configured, inserted at the cursor.
--- `opts`: {name, language, buf, catalogue} (the last two for tests).
function M.open(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return util.error('WC3 Transitions: no buffer to insert into.')
  end
  if not vim.bo[buf].modifiable then
    return util.error('WC3 Transitions: the buffer is not modifiable.')
  end
  local win = nil
  if vim.api.nvim_win_is_valid(0) and vim.api.nvim_win_get_buf(0) == buf then
    win = 0
  else
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(w) == buf then win = w; break end
    end
  end
  local cursor = win and vim.api.nvim_win_get_cursor(win) or { 1, 0 }
  local target = { buf = buf, row = cursor[1] - 1, col = cursor[2] }
  local language = opts.language
  if language and language ~= '' then
    language = language:lower()
    if language ~= 'jass' and language ~= 'zinc' then
      return util.error("WC3 Transitions: language is jass or zinc, not " .. language .. '.')
    end
  else
    language = M.language_for(buf)
  end
  local function chosen(t)
    if not t then return end
    menu(t, { seconds = 1, params = {}, lang = language }, target, opts)
  end
  if opts.catalogue then
    local list = opts.catalogue
    if opts.name then
      for _, t in ipairs(list) do
        if t.name == opts.name or t.name:lower() == opts.name:lower() then return chosen(t) end
      end
      return util.error('WC3 Transitions: no transition "' .. opts.name .. '".')
    end
    return pick.select(list, {
      prompt = 'WC3 Screen Transitions',
      format_item = format_transition,
    }, chosen)
  end
  M.fetch_catalogue(function(list, err)
    if not list then return util.error('WC3 Transitions: ' .. tostring(err)) end
    if opts.name then
      for _, t in ipairs(list) do
        if t.name == opts.name or t.name:lower() == opts.name:lower() then return chosen(t) end
      end
      return util.error('WC3 Transitions: no transition "' .. opts.name .. '".')
    end
    pick.select(list, {
      prompt = 'WC3 Screen Transitions',
      format_item = format_transition,
    }, chosen)
  end)
end

return M
