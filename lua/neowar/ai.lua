-- AI editor (`:Wc3AiEditor`) over a `.wai`'s text form, plus the
-- condition queries (`AI_CONDITION`, op VIEW/CHOICES/EDIT/CATALOG/
-- SCRIPT) shared with `:Wc3AiCondition`.
--
-- The text form is BNI (`[wai]`, then a section per condition, build,
-- harvest, target, attack group and test player; a condition's test is a
-- trigger's line). The view is the section tree; every edit goes into the
-- source buffer (the binary-as-text `.wai`), which saves back into the
-- binary file as usual. The server's `AiCondition` query is the trigger
-- editor's machinery over one test, with the AI editor's functions:
-- VIEW its phrase and problems, CHOICES a parameter's, EDIT an edit,
-- CATALOG the condition functions, SCRIPT the exported `.ai`.

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local sections = require('neowar.sections')

local pick = require('neowar.pick')

local M = {}

local Q = protocol.QUERY

local RACES = { [0] = 'Custom', 'Human', 'Orc', 'Undead', 'Night Elf' }

-- The trigger editor's edit codes (the server reads the same numbers).
local OP = { SET_PARAM = 6 }

local ns = vim.api.nvim_create_namespace('neowar-aiview')

local function km(group, name, default)
  return require('neowar.config').key(group, name, default)
end

local states = {} -- src_id -> state
local clipboard = nil

local function notify_ok(msg) util.info(msg) end

local function src_id_of(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  local id, path = util.id_and_path(name)
  return path ~= '' and path or id, path
end

local function ensure_server()
  if server.is_running() then return true end
  local ok, reason = server.ensure()
  if not ok then
    util.error('neowar: ' .. (reason or 'cannot start wc3 server'))
    return false
  end
  return true
end

-- ------------------------------------------------------------ condition

--- Flatten an AI condition's text segments to plain lines.
local function flatten_text(segments, out)
  out = out or {}
  for _, seg in ipairs(segments or {}) do
    if type(seg) == 'string' then
      out[#out + 1] = seg
    elseif type(seg) == 'table' and type(seg.s) == 'table' then
      flatten_text(seg.s, out)
    end
  end
  return out
end

--- Lines describing a VIEW answer (the node phrase, problems).
local function view_lines(decoded)
  local lines = {}
  local node = type(decoded.node) == 'table' and decoded.node or nil
  if node then
    lines[#lines + 1] = ('%s (kind %s, %s, %s)'):format(
      type(node.name) == 'string' and node.name or '?',
      tostring(node.kind),
      node.enabled == true and 'enabled' or 'disabled',
      node.known == true and 'known' or 'unknown')
    if type(node.hint) == 'string' and node.hint ~= '' then
      lines[#lines + 1] = node.hint
    end
    local phrase = table.concat(flatten_text(node.text), '')
    if phrase ~= '' then
      lines[#lines + 1] = ''
      lines[#lines + 1] = phrase
    end
    if type(node.blocks) == 'table' then
      for _, b in ipairs(node.blocks) do
        if type(b) == 'table' then
          local text = table.concat(flatten_text(b.text), '')
          if text ~= '' then lines[#lines + 1] = text end
        end
      end
    end
  end
  if type(decoded.errors) == 'table' and #decoded.errors > 0 then
    if #lines > 0 then lines[#lines + 1] = '' end
    lines[#lines + 1] = 'Errors:'
    for _, e in ipairs(decoded.errors) do
      if type(e) == 'table' then
        lines[#lines + 1] = ('  line %s: %s'):format(tostring(e[1]), tostring(e[2]))
      end
    end
  end
  if #lines == 0 then lines = { '(no condition)' } end
  return lines
end

--- Ask one AI condition op. `test` is the condition's line, `rest`
--- what the op reads after it (a path, an edit, ...). `cb(decoded)`.
local function ask(op, id, test, rest, cb)
  server.loaded(function()
    local text = test or ''
    if rest ~= nil and rest ~= '' then text = text .. '\n' .. rest end
    server.query(Q.AI_CONDITION, id, 0, op, text, 60000, function(answer)
      if not answer or not answer.text then
        util.error('WC3: the language server did not answer.')
        return cb(nil)
      end
      local ok, decoded = pcall(vim.json.decode, answer.text)
      if not ok then
        util.error('WC3: bad AI condition answer.')
        return cb(nil)
      end
      cb(decoded)
    end)
  end)
end

M._ask = ask

--- The `test=` line of the `[condition]` section at the cursor.
local function test_at_cursor()
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local start = nil
  for i = row, 1, -1 do
    if lines[i] == '[condition]' then start = i break end
    if lines[i]:match('^%[') then break end
  end
  if not start then return nil end
  for i = start, #lines do
    if i > start and lines[i]:match('^%[') then break end
    local t = lines[i]:match('^test=(.*)$')
    if t then return t end
  end
  return nil
end

--- `:Wc3AiCondition [expr]`: a condition's phrase and problems.
function M.condition_command(expr_arg)
  local expr = expr_arg
  if not expr or expr == '' then
    local _, path = src_id_of(vim.api.nvim_get_current_buf())
    if path == '' or not util.has_ext(path, 'wai') then
      return util.notify('WC3: open a .wai file first (or name a condition).',
        vim.log.levels.WARN)
    end
    expr = test_at_cursor()
    if not expr then
      return util.notify('WC3: no condition test at the cursor.', vim.log.levels.WARN)
    end
  end
  local id = src_id_of(vim.api.nvim_get_current_buf())
  ask(0, id, expr, nil, function(decoded)
    if decoded then
      util.float(view_lines(decoded), { title = 'WC3: AI Condition', enter = true })
    end
  end)
end

-- ------------------------------------------------------------ parsing

--- Sections by header, in file order, with a per-header index.
local function parse(lines)
  return sections.parse(lines)
end

local function kind_of(header)
  return (header:match('^([%w_]+)') or header):lower()
end

local function field(s, key)
  return sections.field(s, key)
end

local function short(s, n)
  s = tostring(s or '')
  n = n or 70
  if #s <= n then return s end
  return s:sub(1, n - 1) .. '…'
end

--- A one-line summary of a section.
local function summary(s)
  local h = kind_of(s.header)
  if h == 'wai' then
    local name = (field(s, 'name') or {}).value or '?'
    local race = tonumber((field(s, 'race') or {}).value or '') or 0
    return ('AI %s (%s)'):format(name, RACES[race] or ('race ' .. race))
  elseif h == 'condition' then
    local name = (field(s, 'name') or {}).value or ''
    return ('condition %d%s'):format(s.index, name ~= '' and (': ' .. name) or '')
  elseif h == 'build' then
    return ('build %d: %s  town %s  condition %s'):format(s.index,
      (field(s, 'id') or {}).value or '?',
      (field(s, 'town') or {}).value or '?',
      (field(s, 'condition') or {}).value or '?')
  elseif h == 'harvest' then
    local res = (field(s, 'resource') or {}).value
    return ('harvest %d: %s  town %s  workers %s  condition %s'):format(s.index,
      res == '1' and 'lumber' or res == '0' and 'gold' or tostring(res),
      (field(s, 'town') or {}).value or '?',
      (field(s, 'workers') or {}).value or '?',
      (field(s, 'condition') or {}).value or '?')
  elseif h == 'target' then
    return ('target %d: %s  condition %s'):format(s.index,
      (field(s, 'target') or {}).value or '?',
      (field(s, 'condition') or {}).value or '?')
  elseif h == 'group' then
    local name = (field(s, 'name') or {}).value or ''
    return ('group %d%s'):format(s.index, name ~= '' and (': ' .. name) or '')
  elseif h == 'player' then
    return ('player %d: team %s  race %s  color %s  ai %s  difficulty %s'):format(
      s.index,
      (field(s, 'team') or {}).value or '?',
      (field(s, 'race') or {}).value or '?',
      (field(s, 'color') or {}).value or '?',
      (field(s, 'ai') or {}).value or '?',
      (field(s, 'difficulty') or {}).value or '?')
  end
  return ('%s %d'):format(s.header, s.index)
end

--- What a section's extra lines say (test, units, ...).
local function details(s)
  local out = {}
  local h = kind_of(s.header)
  if h == 'condition' or h == 'target' then
    local t = field(s, 'test')
    if t then out[#out + 1] = short(t.value, 110) end
  elseif h == 'group' then
    for _, f in ipairs(s.fields) do
      if f.key == 'unit' then out[#out + 1] = 'unit ' .. f.value end
    end
  elseif h == 'wai' then
    for _, key in ipairs({ 'options', 'workers', 'heroes', 'wave', 'repeat_waves', 'minimum_forces', 'initial_delay', 'game_options', 'game_speed', 'map' }) do
      local f = field(s, key)
      if f then out[#out + 1] = key .. ' ' .. f.value end
    end
  end
  return out
end

-- ------------------------------------------------------------ state

local function state_for(id)
  return states[id]
end

local function schedule_refresh(st, ms)
  if not st.refresh then
    st.refresh = util.debounce(ms or 300, function()
      if vim.api.nvim_buf_is_valid(st.view_buf or -1) then M.refresh(st) end
    end)
  end
  st.refresh()
end

local function source_lines(st)
  return vim.api.nvim_buf_get_lines(st.src_buf, 0, -1, false)
end

local function set_source_lines(st, first, last, replacement)
  vim.api.nvim_buf_set_lines(st.src_buf, first, last, false, replacement)
  -- The source window may not be the current one (the view is): the
  -- TextChanged autocmd alone would miss these edits.
  schedule_refresh(st, 30)
end

-- ------------------------------------------------------------ render

--- Render the source into the view buffer; rows map view lines to
--- `{ section =, field = }` for the actions.
function M.refresh(st)
  if not vim.api.nvim_buf_is_valid(st.src_buf) or not vim.api.nvim_buf_is_valid(st.view_buf) then
    return
  end
  local lines = source_lines(st)
  local list = parse(lines)
  local out, rows = {}, {}
  local function add(text, row)
    local n = #out + 1
    out[n] = text
    rows[n] = row
  end
  add('WC3 AI editor: ' .. util.basename(st.src_path), { header = true })
  add('', { blank = true })
  for _, s in ipairs(list) do
    add(summary(s), { section = s, summary = true })
    for _, d in ipairs(details(s)) do
      add('    ' .. d, { section = s, detail = true })
    end
    add('', { blank = true })
  end
  add('a add  d delete  J/K move  y/p copy/paste  e field  c condition  s script  ? help  q close',
    { footer = true })
  st.sections = list
  st.rows = rows
  vim.bo[st.view_buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.view_buf, 0, -1, false, out)
  vim.bo[st.view_buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(st.view_buf, ns, 0, -1)
  for i, row in ipairs(rows) do
    if row.summary then
      pcall(vim.api.nvim_buf_add_highlight, st.view_buf, ns, 'Title', i - 1, 0, -1)
    elseif row.footer then
      pcall(vim.api.nvim_buf_add_highlight, st.view_buf, ns, 'Comment', i - 1, 0, -1)
    end
  end
end

local function row_at(st, line)
  return st.rows[line or vim.api.nvim_win_get_cursor(0)[1]]
end

local function section_at(st)
  local row = row_at(st)
  return row and row.section or nil
end

-- ------------------------------------------------------------ field edit

local function edit_field(st, s, f)
  vim.ui.input({ prompt = f.key .. ' = ', default = f.value }, function(value)
    if value == nil or value == f.value then return end
    if not vim.api.nvim_buf_is_valid(st.src_buf) then return end
    set_source_lines(st, f.line - 1, f.line, { f.key .. '=' .. value })
    notify_ok('WC3: ' .. f.key .. ' set')
  end)
end

local function delete_field(st, s, f)
  if not vim.api.nvim_buf_is_valid(st.src_buf) then return end
  set_source_lines(st, f.line - 1, f.line, {})
  notify_ok('WC3: ' .. f.key .. ' removed')
end

local function field_picker(st, s)
  local items, actions = {}, {}
  for _, f in ipairs(s.fields) do
    items[#items + 1] = f.key .. ' = ' .. short(f.value, 80)
    actions[#actions + 1] = function() edit_field(st, s, f) end
  end
  items[#items + 1] = '+ add a field'
  actions[#actions + 1] = function()
    vim.ui.input({ prompt = 'Field key: ' }, function(key)
      if not key or key == '' then return end
      vim.ui.input({ prompt = key .. ' = ' }, function(value)
        if value == nil then return end
        local at = s.finish
        set_source_lines(st, at, at, { key .. '=' .. value })
      end)
    end)
  end
  if #s.fields > 0 then
    items[#items + 1] = '- delete a field'
    actions[#actions + 1] = function()
      pick.select(vim.tbl_map(function(f) return f.key .. ' = ' .. short(f.value, 60) end, s.fields),
        { prompt = 'Delete field:' }, function(picked)
          if not picked then return end
          for _, f in ipairs(s.fields) do
            if picked == f.key .. ' = ' .. short(f.value, 60) then
              return delete_field(st, s, f)
            end
          end
        end)
    end
  end
  pick.select(items, { prompt = ('%s %d fields:'):format(s.header, s.index) }, function(picked)
    for i, item in ipairs(items) do
      if item == picked then return actions[i]() end
    end
  end)
end

-- ------------------------------------------------------------ conditions

local function current_test(st, s)
  local f = field(s, 'test')
  return f and f.value or ''
end

local function replace_test(st, s, test)
  local f = field(s, 'test')
  if not vim.api.nvim_buf_is_valid(st.src_buf) then return end
  if f then
    set_source_lines(st, f.line - 1, f.line, { 'test=' .. test })
  else
    set_source_lines(st, s.finish, s.finish, { 'test=' .. test })
  end
  notify_ok('WC3: condition test changed')
end

--- Apply an EDIT answer: its new test into the section.
local function apply_edit(st, s, decoded)
  if decoded and decoded.test then
    replace_test(st, s, decoded.test)
  elseif decoded and decoded.error then
    util.notify('WC3: ' .. decoded.error, vim.log.levels.WARN)
  end
end

local function choices_flow(st, s, test, path)
  ask(1, st.src_id, test, path, function(c)
    if not c then return end
    if c.error then
      return util.notify('WC3: ' .. c.error, vim.log.levels.WARN)
    end
    local options = {}
    local function set_param(kind, value)
      local rest = ('%d\n%s\n%s\n%s'):format(OP.SET_PARAM, path, kind, value)
      ask(2, st.src_id, test, rest, function(decoded) apply_edit(st, s, decoded) end)
    end
    if c.presets and #c.presets > 0 then
      options[#options + 1] = { label = 'Preset', run = function()
        local items = {}
        for _, p in ipairs(c.presets) do items[#items + 1] = { label = p[2], value = p[1] } end
        pick.select(items, { prompt = 'Preset:', format_item = function(it) return it.label end },
          function(picked) if picked then set_param('preset', picked.value) end end)
      end }
    end
    if c.variables and #c.variables > 0 then
      options[#options + 1] = { label = 'Variable', run = function()
        local items = {}
        for _, v in ipairs(c.variables) do
          items[#items + 1] = { label = v[1] .. (v[3] and '[]' or '') .. ' : ' .. (v[2] or ''), value = v[1] }
        end
        pick.select(items, { prompt = 'Variable:', format_item = function(it) return it.label end },
          function(picked) if picked then set_param('variable', picked.value) end end)
      end }
    end
    if c.calls and #c.calls > 0 then
      options[#options + 1] = { label = 'Function', run = function()
        local items = {}
        for _, call in ipairs(c.calls) do
          items[#items + 1] = { label = call[3] and call[3] ~= '' and (call[3] .. ' - ' .. call[2]) or call[2], value = call[1] }
        end
        pick.select(items, { prompt = 'Function:', format_item = function(it) return it.label end },
          function(picked) if picked then set_param('call', picked.value) end end)
      end }
    end
    if c.value then
      options[#options + 1] = { label = 'Value', run = function()
        local default = (c.current and c.current.kind == 'value') and c.current.value or ''
        vim.ui.input({ prompt = 'Value: ', default = default }, function(v)
          if v ~= nil then set_param('value', v) end
        end)
      end }
    end
    if #options == 0 then
      return util.notify(('WC3: nothing of type %s to pick: edit the text.'):format(
        c.type_name or c.type or '?'), vim.log.levels.WARN)
    end
    pick.select(vim.tbl_map(function(o) return o.label end, options),
      { prompt = ('Parameter (%s):'):format(c.type_name or c.type or '?') }, function(picked)
        for _, o in ipairs(options) do
          if o.label == picked then o.run() end
        end
      end)
  end)
end

local function catalog_flow(st, s, replace)
  local test = s and current_test(st, s) or ''
  ask(3, st.src_id, test, '', function(items)
    if not items then return end
    if items.error then return util.notify('WC3: ' .. items.error, vim.log.levels.WARN) end
    local choices = {}
    for _, item in ipairs(items) do
      local name, title, cat, hint, show = item[1], item[2], item[3], item[4], item[5]
      local label = title or name
      if show and cat and cat ~= '' then label = cat .. ' - ' .. label end
      if hint and hint ~= '' then label = label .. '  — ' .. hint end
      choices[#choices + 1] = { label = label, name = name }
    end
    pick.select(choices, { prompt = replace and 'Replace the condition with:' or 'Insert a condition:',
      format_item = function(it) return it.label end }, function(picked)
      if not picked then return end
      local call = picked.name .. '()'
      if replace and s then
        replace_test(st, s, call)
      else
        M.add_condition(st, call)
      end
    end)
  end)
end

local function condition_menu(st, s)
  local test = current_test(st, s)
  local items = {
    'View (phrase and problems)',
    'Choices (a parameter)',
    'Edit (raw op)',
    'Catalog (condition functions)',
    'Replace from catalog',
    'Copy test',
  }
  pick.select(items, { prompt = ('condition %d: %s'):format(s.index, short(test, 40)) },
    function(picked)
      if picked == items[1] then
        ask(0, st.src_id, test, '', function(decoded)
          if decoded then
            util.float(view_lines(decoded), { title = 'WC3: AI Condition', enter = true })
          end
        end)
      elseif picked == items[2] then
        vim.ui.input({ prompt = 'Parameter path (e.g. 0 or 1/0): ', default = '0' }, function(path)
          if path and path ~= '' then choices_flow(st, s, test, path) end
        end)
      elseif picked == items[3] then
        vim.ui.input({ prompt = 'Edit op: ', default = tostring(OP.SET_PARAM) }, function(op)
          if not op or op == '' then return end
          vim.ui.input({ prompt = 'Edit argument: ' }, function(arg)
            if arg == nil then return end
            ask(2, st.src_id, test, op .. '\n' .. arg, function(decoded) apply_edit(st, s, decoded) end)
          end)
        end)
      elseif picked == items[4] then
        catalog_flow(st, s, false)
      elseif picked == items[5] then
        catalog_flow(st, s, true)
      elseif picked == items[6] then
        clipboard = { text = test, condition = true }
        notify_ok('WC3: condition test copied')
      end
    end)
end

-- ------------------------------------------------------------ scripts

--- `:Wc3AiScript`: the AI exported as its `.ai` script, in a buffer.
function M.script(st)
  if not st then
    local here = vim.api.nvim_get_current_buf()
    local id, path = src_id_of(here)
    st = states[id]
    if not st then
      -- Called from the view buffer: its source's state.
      for _, s in pairs(states) do
        if s.view_buf == here then st = s break end
      end
    end
    if not st and path ~= '' and util.has_ext(path, 'wai') then
      -- Never opened in the editor: the buffer is enough.
      st = { src_buf = here, src_id = id, src_path = path }
    end
  end
  if not st then return util.notify('WC3: open a .wai first.', vim.log.levels.WARN) end
  local text = table.concat(source_lines(st), '\n')
  local date = os.date('%Y-%m-%d %H:%M:%S')
  server.loaded(function()
    server.query(Q.AI_CONDITION, st.src_id, 0, 4, date .. '\n' .. text, 60000, function(answer)
      if not answer or not answer.text then
        return util.error('WC3: the language server did not answer.')
      end
      local ok, decoded = pcall(vim.json.decode, answer.text)
      if not ok then return util.error('WC3: bad AI script answer.') end
      if decoded.error then
        return util.notify('WC3: ' .. decoded.error, vim.log.levels.WARN)
      end
      local buf = vim.fn.bufadd('wc3ai-script://' .. st.src_path .. '.ai')
      vim.fn.bufload(buf)
      vim.bo[buf].buftype = 'nofile'
      vim.bo[buf].bufhidden = 'hide'
      vim.bo[buf].swapfile = false
      -- Highlighting only: the wc3 server has no document for this
      -- generated script's virtual URI (the .ai is an export).
      vim.bo[buf].filetype = 'text'
      vim.bo[buf].syntax = 'jass'
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(decoded.script or '', '\n', { plain = true }))
      vim.bo[buf].modified = false
      vim.api.nvim_win_set_buf(0, buf)
      notify_ok('WC3: AI script exported')
    end)
  end)
end

-- ------------------------------------------------------------ section edits

local TEMPLATES = {
  ['condition'] = function(n)
    return { '[condition]', 'index=' .. n, 'name=""', 'test=' }
  end,
  ['build'] = function()
    return { '[build]', 'id=', 'town=-1', 'condition=-1' }
  end,
  ['harvest'] = function()
    return { '[harvest]', 'resource=0', 'town=-1', 'workers=1', 'condition=-1' }
  end,
  ['target'] = function()
    return { '[target]', 'target=0', 'condition=-1' }
  end,
  ['group'] = function(n)
    return { '[group]', 'index=' .. n, 'name=""', 'unit=' }
  end,
  ['player'] = function(n)
    return { '[player]', 'index=' .. n, 'team=0', 'race=0', 'color=0',
      'handicap=100', 'ai=0', 'difficulty=1', 'script=""' }
  end,
}

local function count_kind(list, kind)
  local n = 0
  for _, s in ipairs(list) do
    if kind_of(s.header) == kind then n = n + 1 end
  end
  return n
end

--- Insert lines at 0-based `at`, returning the 1-based first line.
local function insert_at(st, at, lines)
  set_source_lines(st, at, at, lines)
  return at + 1
end

function M.add_condition(st, test)
  local lines = source_lines(st)
  local list = parse(lines)
  local t = TEMPLATES['condition'](count_kind(list, 'condition'))
  if test then t[#t] = 'test=' .. test end
  local at = #lines
  while at > 0 and lines[at] == '' do at = at - 1 end
  insert_at(st, at, t)
  notify_ok('WC3: condition added')
end

local function add_section(st)
  local kinds = vim.tbl_keys(TEMPLATES)
  table.sort(kinds)
  pick.select(kinds, { prompt = 'Add a section:' }, function(kind)
    if not kind then return end
    local lines = source_lines(st)
    local list = parse(lines)
    local n = count_kind(list, kind)
    local at = #lines
    while at > 0 and lines[at] == '' do at = at - 1 end
    insert_at(st, at, TEMPLATES[kind](n))
    notify_ok('WC3: ' .. kind .. ' section added')
  end)
end

local function delete_section(st)
  local s = section_at(st)
  if not s then return end
  local kind = kind_of(s.header)
  local deleted_index = tonumber((field(s, 'index') or {}).value or '') or s.index
  pick.select({ 'Delete', 'Cancel' }, { prompt = ('Delete %s?'):format(summary(s)) }, function(picked)
    if picked ~= 'Delete' then return end
    set_source_lines(st, s.start - 1, s.finish, {})
    if kind == 'condition' then
      -- Conditions are referred to by index: renumber, and follow
      -- references (a reference to the deleted one lets go).
      local after = parse(source_lines(st))
      local pos = 0
      for _, x in ipairs(after) do
        if kind_of(x.header) == 'condition' then
          local f = field(x, 'index')
          if f then set_source_lines(st, f.line - 1, f.line, { 'index=' .. pos }) end
          pos = pos + 1
        end
      end
      for _, x in ipairs(parse(source_lines(st))) do
        for _, f in ipairs(x.fields) do
          if f.key == 'condition' then
            local n = tonumber(f.value)
            if n and n >= 0 then
              local new = n == deleted_index and -1 or (n > deleted_index and n - 1 or n)
              if new ~= n then
                set_source_lines(st, f.line - 1, f.line, { 'condition=' .. new })
              end
            end
          end
        end
      end
    end
    notify_ok('WC3: ' .. kind .. ' deleted')
  end)
end

local function move_section(st, dir)
  local s = section_at(st)
  if not s then return end
  local list = parse(source_lines(st))
  local kind = kind_of(s.header)
  local other = nil
  if dir == 'up' then
    for i = #list, 1, -1 do
      local x = list[i]
      if kind_of(x.header) == kind and x.start < s.start then other = x break end
    end
  else
    for _, x in ipairs(list) do
      if kind_of(x.header) == kind and x.start > s.start then other = x break end
    end
  end
  if not other then return end
  local lines = source_lines(st)
  local a, b = s, other
  if b.start < a.start then a, b = b, a end
  local atext = {}
  for i = a.start, a.finish do atext[#atext + 1] = lines[i] end
  local btext = {}
  for i = b.start, b.finish do btext[#btext + 1] = lines[i] end
  -- Replace the later block first so the earlier lines stay put.
  set_source_lines(st, b.start - 1, b.finish, atext)
  set_source_lines(st, a.start - 1, a.finish, btext)
  notify_ok('WC3: ' .. kind .. ' moved ' .. dir)
end

local function copy_section(st, cut)
  local s = section_at(st)
  if not s then return end
  clipboard = { text = sections.text(source_lines(st), s), cut = cut and s or nil }
  notify_ok('WC3: ' .. kind_of(s.header) .. (cut and ' cut' or ' copied'))
end

local function paste_section(st)
  if not clipboard or not clipboard.text or clipboard.condition then
    return util.notify('WC3: nothing to paste.', vim.log.levels.WARN)
  end
  local s = section_at(st)
  local at = s and s.finish or #source_lines(st)
  insert_at(st, at, vim.split(clipboard.text, '\n', { plain = true }))
  if clipboard.cut then
    -- Remove the original after the paste (lines below it shifted).
    local old = clipboard.cut
    local delta = #vim.split(clipboard.text, '\n', { plain = true })
    local first = old.start - 1
    if old.start > at then first = first + delta end
    set_source_lines(st, first, first + (old.finish - old.start + 1), {})
    clipboard.cut = nil
  end
  notify_ok('WC3: pasted')
end

-- ------------------------------------------------------------ binds

local function help_float()
  util.float({
    'WC3 AI editor',
    '',
    '<CR>  the section\'s action (condition menu / fields)',
    'e     edit a field',
    'c     condition menu',
    'a     add a section',
    'd     delete the section',
    'J/K   move it among its kind',
    'y/x   copy / cut it',
    'p     paste after the section',
    's     export the AI script (.ai)',
    'r     refresh',
    'q     close this view',
  }, { title = 'WC3: AI Editor', enter = true })
end

local function bind_keys(st)
  local buf = st.view_buf
  if vim.b[buf].neowar_ai_bound then return end
  vim.b[buf].neowar_ai_bound = true
  local function map(lhs, fn)
    if not lhs then return end
    vim.keymap.set({ 'n', 'x' }, lhs, function()
      if vim.api.nvim_buf_is_valid(buf) then fn() end
    end, { buffer = buf, nowait = true, silent = true })
  end
  map(km('ai', 'context', '<CR>'), function()
    local s = section_at(st)
    if not s then return end
    if kind_of(s.header) == 'condition' then return condition_menu(st, s) end
    field_picker(st, s)
  end)
  map(km('ai', 'edit', 'e'), function()
    local s = section_at(st)
    if s then field_picker(st, s) end
  end)
  map(km('ai', 'condition', 'c'), function()
    local s = section_at(st)
    if s and kind_of(s.header) == 'condition' then return condition_menu(st, s) end
    for _, x in ipairs(st.sections) do
      if kind_of(x.header) == 'condition' then return condition_menu(st, x) end
    end
    util.notify('WC3: no condition in this AI.', vim.log.levels.WARN)
  end)
  map(km('ai', 'add', 'a'), function() add_section(st) end)
  map(km('ai', 'delete', 'd'), function() delete_section(st) end)
  map(km('ai', 'move_down', 'J'), function() move_section(st, 'down') end)
  map(km('ai', 'move_up', 'K'), function() move_section(st, 'up') end)
  map(km('ai', 'copy', 'y'), function() copy_section(st, false) end)
  map(km('ai', 'cut', 'x'), function() copy_section(st, true) end)
  map(km('ai', 'paste', 'p'), function() paste_section(st) end)
  map(km('ai', 'script', 's'), function() M.script(st) end)
  map(km('ai', 'refresh', 'r'), function() M.refresh(st) end)
  map(km('ai', 'help', '?'), function() help_float() end)
  local close = km('ai', 'close', 'q')
  if close then
    vim.keymap.set('n', close, function()
      for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        pcall(vim.api.nvim_win_close, win, true)
      end
    end, { buffer = buf, nowait = true, silent = true })
  end
end

local function ensure_buffer_named(name, ft)
  local buf = vim.fn.bufnr(name)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, name)
  end
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = ft
  return buf
end

local function resolve_source(arg_path)
  if arg_path and arg_path ~= '' then
    vim.cmd.edit(vim.fn.fnameescape(arg_path))
    return vim.api.nvim_get_current_buf()
  end
  local buf = vim.api.nvim_get_current_buf()
  local _, path = src_id_of(buf)
  if path ~= '' and util.has_ext(path, 'wai') then return buf end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local _, p = src_id_of(b)
    if p ~= '' and util.has_ext(p, 'wai') and vim.api.nvim_buf_is_loaded(b) then return b end
  end
  return nil
end

--- `:Wc3AiEditor [file.wai]`: the AI editor view beside the `.wai`.
function M.open(arg)
  if not ensure_server() then return end
  local src_buf = resolve_source(arg and arg.path or nil)
  if not src_buf then
    return util.notify('WC3: open a .wai file first.', vim.log.levels.WARN)
  end
  local src_id, src_path = src_id_of(src_buf)
  local st = states[src_id]
  if not st then
    st = { src_buf = src_buf, src_id = src_id, src_path = src_path }
    states[src_id] = st
    vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
      buffer = src_buf,
      callback = function() schedule_refresh(st, 300) end,
    })
    vim.api.nvim_create_autocmd('BufWipeout', {
      buffer = src_buf,
      callback = function()
        states[src_id] = nil
        if st.view_buf and vim.api.nvim_buf_is_valid(st.view_buf) then
          pcall(vim.api.nvim_buf_delete, st.view_buf, { force = true })
        end
      end,
    })
  else
    st.src_buf = src_buf
  end
  st.view_buf = ensure_buffer_named('wc3ai://' .. src_path, 'text')
  bind_keys(st)
  local win = vim.fn.bufwinid(st.view_buf)
  if win == -1 then
    vim.cmd('vsplit')
    vim.api.nvim_win_set_buf(0, st.view_buf)
  else
    vim.api.nvim_set_current_win(win)
  end
  M.refresh(st)
  return st
end

return M
