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

--- Preview lines for the picker: author, description, tags, textures and
--- every parameter with its kind, default and range (`state`: current
--- time and values).
function M.preview(t, state)
  local lines = { t.name }
  if t.author or t.license then
    lines[#lines + 1] = ('by %s%s'):format(t.author or '?',
      t.license and (' (' .. t.license .. ')') or '')
  end
  if t.description and t.description ~= '' then
    lines[#lines + 1] = ''
    lines[#lines + 1] = t.description
  end
  if t.tags and #t.tags > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Tags: ' .. table.concat(t.tags, ', ')
  end
  if t.textures and #t.textures > 0 then
    lines[#lines + 1] = 'Textures: ' .. table.concat(t.textures, ', ')
  end
  if state then
    lines[#lines + 1] = ''
    lines[#lines + 1] = ('Current: time %ss'):format(numstr(state.seconds))
  end
  local params = t.params or {}
  lines[#lines + 1] = ''
  lines[#lines + 1] = ('Parameters (%d):'):format(#params)
  for _, p in ipairs(params) do
    local kind = p.kind and tostring(p.kind) or 'not settable by a native'
    local dflt = M.format_default(p)
    local range = ''
    if p.min ~= nil or p.max ~= nil then
      range = (' [%s..%s]'):format(p.min ~= nil and numstr(p.min) or '-',
        p.max ~= nil and numstr(p.max) or '-')
    end
    lines[#lines + 1] = ('  %s — %s, default %s%s'):format(p.name, kind,
      dflt ~= '' and dflt or '?', range)
    if p.description and p.description ~= '' then
      lines[#lines + 1] = '      ' .. p.description
    end
  end
  return lines
end

local function kept_file()
  return vim.fn.stdpath('state') .. '/neowar/transitions.json'
end

--- What was picked and set last (`{name, seconds, set}`; `set` maps a
--- transition's name to its parameters), as the extension's kept state.
function M.kept()
  local out = { seconds = 1, set = {} }
  local text = util.read_file(kept_file())
  if not text then return out end
  local ok, v = pcall(vim.json.decode, text)
  if not ok or type(v) ~= 'table' then return out end
  if type(v.name) == 'string' and v.name ~= '' then out.name = v.name end
  if type(v.seconds) == 'number' then out.seconds = v.seconds end
  if type(v.set) == 'table' then
    for name, params in pairs(v.set) do
      if type(params) == 'table' then out.set[name] = clean(params) end
    end
  end
  return out
end

local function save_kept(name, seconds, params)
  local k = M.kept()
  k.name = name
  k.seconds = seconds
  local set = {}
  for tname, ps in pairs(k.set or {}) do
    local copy = {}
    for pname, pv in pairs(ps) do copy[pname] = pv end
    if next(copy) ~= nil then set[tname] = copy end
  end
  local mine = {}
  for pname, pv in pairs(params or {}) do mine[pname] = pv end
  if next(mine) ~= nil then set[name] = mine end
  local doc = {
    name = k.name,
    seconds = k.seconds,
    set = next(set) ~= nil and set or vim.empty_dict(),
  }
  vim.fn.mkdir(util.dirname(kept_file()), 'p')
  util.write_file(kept_file(), vim.json.encode(doc))
end

--- `:Wc3TransitionsLast [jass|zinc]`: the transition used last, with its
--- kept time and parameters (opened in the menu: Enter inserts it).
function M.last(opts)
  opts = opts or {}
  local k = M.kept()
  if not k.name then
    return util.notify('WC3: no transition used yet (:Wc3Transitions).', vim.log.levels.WARN)
  end
  return M.open({ name = k.name, language = opts.language, buf = opts.buf })
end

local function menu(t, state, target, opts)
  local function back()
    menu(t, state, target, opts)
  end
  local items = {}
  local langs = state.lang == 'zinc' and { 'zinc', 'jass' } or { 'jass', 'zinc' }
  for _, lang in ipairs(langs) do
    items[#items + 1] = {
      key = 'insert', lang = lang,
      label = ('Insert script (%s)'):format(lang),
    }
  end
  items[#items + 1] = { key = 'time', label = ('Time — %ss (0 to 60)'):format(numstr(state.seconds)) }
  for _, p in ipairs(t.params or {}) do
    if p.kind ~= nil and p.kind ~= vim.NIL then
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
    preview = function() return M.preview(t, state) end,
    preview_title = 'Transition',
  }, function(choice)
    if not choice or choice.key == 'cancel' then return end
    if choice.key == 'insert' then
      local lang = choice.lang or state.lang
      state.lang = lang
      save_kept(t.name, state.seconds, state.params)
      local asked = {
        name = t.name, seconds = state.seconds, language = lang,
      }
      if next(state.params) ~= nil then asked.params = state.params end
      M.code(asked, function(text, err)
        if err then
          util.error('WC3 Transitions: ' .. err)
          return
        end
        local ok, ierr = M.insert_code(target.buf, target.row, target.col, text)
        if not ok then return util.error('WC3 Transitions: ' .. tostring(ierr)) end
        util.info(('WC3: inserted the %s transition (%s)'):format(t.name, lang))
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
            save_kept(t.name, state.seconds, state.params)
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
          else
            state.params[p.name] = value
            save_kept(t.name, state.seconds, state.params)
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
          save_kept(t.name, state.seconds, state.params)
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
  local kept = M.kept()
  local function state_for(t)
    local params = {}
    local saved = kept.set and kept.set[t.name]
    if type(saved) == 'table' then
      for k, v in pairs(saved) do params[k] = v end
    end
    local seconds = kept.name == t.name and kept.seconds or 1
    return { seconds = seconds, params = params, lang = language }
  end
  local function chosen(t)
    if not t then return end
    menu(t, state_for(t), target, opts)
  end
  local function preview_of(t)
    return M.preview(t, state_for(t))
  end
  local function pick_catalogue(list)
    if opts.name then
      for _, t in ipairs(list) do
        if t.name == opts.name or t.name:lower() == opts.name:lower() then return chosen(t) end
      end
      return util.error('WC3 Transitions: no transition "' .. opts.name .. '".')
    end
    local default_index = nil
    if kept.name then
      for i, t in ipairs(list) do
        if t.name == kept.name then default_index = i break end
      end
    end
    pick.select(list, {
      prompt = 'WC3 Screen Transitions',
      format_item = format_transition,
      preview = preview_of,
      preview_title = 'Transition',
      default_selection_index = default_index,
    }, chosen)
  end
  if opts.catalogue then
    return pick_catalogue(opts.catalogue)
  end
  M.fetch_catalogue(function(list, err)
    if not list then return util.error('WC3 Transitions: ' .. tostring(err)) end
    pick_catalogue(list)
  end)
end

return M
