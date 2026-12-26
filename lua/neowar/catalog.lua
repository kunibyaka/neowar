-- Editor catalogs: World Editor trigger functions/types (`trg_functions`,
-- `trg_types`) and the game's JASS declarations (`jass_natives`), as
-- pickers with detail previews and insertion at the cursor.

local util = require('neowar.util')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function lower(s)
  return tostring(s or ''):lower()
end

--- Pull `--name=value` out of an argument list. Returns rest, value.
local function take_flag(args, name)
  local rest, value = {}, nil
  local prefix = '--' .. name .. '='
  for _, t in ipairs(args or {}) do
    if type(t) == 'string' and t:sub(1, #prefix) == prefix then
      value = t:sub(#prefix + 1)
    else
      rest[#rest + 1] = t
    end
  end
  return rest, value
end
M._take_flag = take_flag

local function manifest_for(opt)
  if opt and opt ~= '' then
    local found = project.manifest_of(opt)
    if found then return found end
    local p = vim.fn.expand(opt)
    if vim.uv.fs_stat(p) then return vim.fn.fnamemodify(p, ':p') end
    return nil
  end
  return project.manifest_of(nil) or util.manifest_of(vim.uv.cwd())
end

local function cwd_for(manifest)
  return manifest and util.dirname(manifest) or vim.uv.cwd()
end

local function current_real_path()
  local name = vim.api.nvim_buf_get_name(0)
  local _, path = util.id_and_path(name)
  if path ~= '' and vim.uv.fs_stat(path) then return path end
  return nil
end

--- Insert text at the cursor (or as a new line after the cursor when
--- `opts.newline`), keeping the buffer modified. When the buffer can't
--- be edited, copy the text to the unnamed register instead.
function M.insert_text(text, opts)
  opts = opts or {}
  text = tostring(text or '')
  local buf = vim.api.nvim_get_current_buf()
  if not vim.bo[buf].modifiable then
    vim.fn.setreg('"', text)
    util.notify('WC3: buffer is not modifiable; copied to the unnamed register.', vim.log.levels.WARN)
    return false
  end
  if opts.newline then
    local row = vim.api.nvim_win_get_cursor(0)[1]
    local cur = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ''
    if cur:match('^%s*$') then
      vim.api.nvim_buf_set_lines(buf, row - 1, row, false, { text })
      vim.api.nvim_win_set_cursor(0, { row, #text })
    else
      vim.api.nvim_buf_set_lines(buf, row, row, false, { text })
      vim.api.nvim_win_set_cursor(0, { row + 1, #text })
    end
  else
    local pos = vim.api.nvim_win_get_cursor(0)
    local row, col = pos[1] - 1, pos[2]
    local cur = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
    -- On a space/tab insert after it (continuing a line); on a word
    -- character insert before it.
    local under = cur:sub(col + 1, col + 1)
    if under == ' ' or under == '\t' then col = col + 1 end
    local lines = vim.split(text, '\n', { plain = true })
    vim.api.nvim_buf_set_text(buf, row, col, row, col, lines)
    if #lines == 1 then
      vim.api.nvim_win_set_cursor(0, { row + 1, math.max(0, col + #text - 1) })
    else
      vim.api.nvim_win_set_cursor(0, { row + #lines, math.max(0, #lines[#lines] - 1) })
    end
  end
  vim.fn.setreg('"', text)
  util.info(opts.message or ('WC3: inserted ' .. text))
  return true
end
M._insert_text = insert_text

-- ------------------------------------------------------------ trigger functions

local KIND_TAG = { event = 'evt', condition = 'cond', action = 'act', call = 'call' }

local function function_label(it)
  local tag = KIND_TAG[it.kind] or tostring(it.kind or '?')
  local s = ('%-5s %s'):format(tag, tostring(it.name or '?'))
  if it.title and it.title ~= '' then s = s .. '  —  ' .. it.title end
  if it.category and it.category ~= '' then s = s .. ' (' .. it.category .. ')' end
  if it.returns then s = s .. '  → ' .. tostring(it.returns) end
  return s
end

local function function_preview(it)
  local lines = {
    tostring(it.name or '?') .. '  —  ' .. tostring(it.kind or '?'),
    '',
    'name:     ' .. tostring(it.name or '?'),
    'kind:     ' .. tostring(it.kind or '?'),
    'title:    ' .. tostring(it.title or ''),
    'category: ' .. tostring(it.category or ''),
  }
  if it.returns then lines[#lines + 1] = 'returns:  ' .. tostring(it.returns) end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: fetch full details and insert the ready line below the cursor'
  return lines
end

local function one_detail(res, name, kind)
  if type(res) == 'table' then
    if res.name and res.kind then res = { res } end
    for _, d in ipairs(res) do
      if type(d) == 'table' and lower(d.name) == lower(name)
        and (not kind or d.kind == kind) then
        return d
      end
    end
    for _, d in ipairs(res) do
      if type(d) == 'table' and d.line then return d end
    end
  end
  return nil
end
M._one_detail = one_detail

--- `:Wc3TriggerFunctions [--kind=event|condition|action|call] [--project=..] [query]`
function M.trigger_functions(args)
  args = args or {}
  local rest, kind = take_flag(args, 'kind')
  local project_opt
  rest, project_opt = take_flag(rest, 'project')
  local query = trim(table.concat(rest, ' '))
  local manifest = manifest_for(project_opt)
  if not manifest then
    return util.error('WC3: trigger functions need a project (wc3.bni with game=) or --project=<path>.')
  end
  local cwd = cwd_for(manifest)
  local targs = { query = query, limit = 500, project = manifest }
  if kind and kind ~= '' then targs.kind = kind end
  agent.call_tool('trg_functions', targs, { cwd = cwd }, function(res, err)
    if err then return util.error('WC3: trigger functions: ' .. tostring(err)) end
    if type(res) ~= 'table' or type(res.functions) ~= 'table' then
      return util.error('WC3: trigger functions: the tool gave no function list.')
    end
    local items = res.functions
    if #items == 0 then
      return util.info(('WC3: no trigger functions%s%s.'):format(
        kind and kind ~= '' and (' of kind ' .. kind) or '',
        query ~= '' and (' matching ' .. vim.inspect(query)) or ''))
    end
    local total = tonumber(res.total) or #items
    local more = total > #items and ((' (showing %d of %d)'):format(#items, total)) or ''
    pick.select(items, {
      prompt = ('WC3 trigger functions%s%s — %d%s'):format(
        kind and kind ~= '' and (' [' .. kind .. ']') or '',
        query ~= '' and (' matching ' .. query) or '', #items, more),
      format_item = function(it) return function_label(it) end,
      preview = function(it) return function_preview(it) end,
      preview_title = 'Trigger function',
    }, function(it)
      if not it then return end
      local dargs = { name = it.name, kind = it.kind, project = manifest }
      agent.call_tool('trg_functions', dargs, { cwd = cwd }, function(detail, derr)
        if derr then return util.error('WC3: trigger function ' .. tostring(it.name) .. ': ' .. tostring(derr)) end
        local d = one_detail(detail, it.name, it.kind)
        local line = d and d.line
        if type(line) ~= 'string' or line == '' then
          return util.error('WC3: trigger function ' .. tostring(it.name) .. ': no ready line in the tool answer.')
        end
        local msg = 'WC3: inserted ' .. line
        if type(d.hint) == 'string' and d.hint ~= '' then msg = msg .. ' — ' .. d.hint end
        M.insert_text(line, { newline = true, message = msg })
      end)
    end)
  end)
end

-- ------------------------------------------------------------ trigger types

local function type_label(it)
  local base = it.base and it.base ~= '' and (' : ' .. tostring(it.base)) or ''
  local s = ('%s%s%s'):format(tostring(it.type or '?'), it.name and it.name ~= '' and ('  (' .. it.name .. ')') or '', base)
  if it.presets then s = s .. ('  [%s presets]'):format(tostring(it.presets)) end
  if it.variable then s = s .. '  [variable]' end
  return s
end

local function type_preview(it)
  local lines = {
    tostring(it.type or '?') .. (it.name and it.name ~= '' and ('  —  ' .. it.name) or ''),
    '',
    'type:     ' .. tostring(it.type or '?'),
    'name:     ' .. tostring(it.name or ''),
    'base:     ' .. tostring(it.base or ''),
    'value:    ' .. tostring(it.value),
    'variable: ' .. tostring(it.variable),
    'presets:  ' .. tostring(it.presets or '?'),
    '',
    'Enter: pick a preset of this type (insert its code at the cursor)',
  }
  return lines
end

local function preset_label(it)
  local s = tostring(it.preset or '?')
  if it.display and it.display ~= '' then s = s .. '  —  ' .. it.display end
  return s
end

local function preset_preview(it, type_info)
  local lines = {
    tostring(it.preset or '?') .. (it.display and it.display ~= '' and ('  —  ' .. it.display) or ''),
    '',
  }
  if type_info then
    lines[#lines + 1] = ('type:    %s%s'):format(tostring(type_info.type or '?'),
      type_info.name and type_info.name ~= '' and (' (' .. type_info.name .. ')') or '')
    lines[#lines + 1] = ''
  end
  lines[#lines + 1] = 'preset:  ' .. tostring(it.preset or '?')
  lines[#lines + 1] = 'display: ' .. tostring(it.display or '')
  if it.script and it.script ~= '' then
    lines[#lines + 1] = 'script:  ' .. tostring(it.script)
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: insert the preset code at the cursor'
  return lines
end

local function open_presets(typ, query, manifest, type_info)
  local cwd = cwd_for(manifest)
  local args = { type = typ, query = query or '', limit = 500, project = manifest }
  agent.call_tool('trg_types', args, { cwd = cwd }, function(res, err)
    if err then return util.error('WC3: trigger types: ' .. tostring(err)) end
    if type(res) ~= 'table' or type(res.presets) ~= 'table' then
      return util.error('WC3: trigger types: the tool gave no preset list.')
    end
    local info = type_info or res
    local items = res.presets
    if #items == 0 then
      return util.info(('WC3: no presets for type %s%s.'):format(tostring(typ),
        query and query ~= '' and (' matching ' .. vim.inspect(query)) or ''))
    end
    local total = tonumber(res.total) or #items
    local more = total > #items and ((' (showing %d of %d)'):format(#items, total)) or ''
    pick.select(items, {
      prompt = ('WC3 trigger type %s — %d preset(s)%s%s'):format(tostring(typ), #items, more,
        query and query ~= '' and (' matching ' .. query) or ''),
      format_item = preset_label,
      preview = function(it) return preset_preview(it, info) end,
      preview_title = 'Trigger preset',
    }, function(it)
      if not it then return end
      local display = it.display and it.display ~= '' and (' (' .. it.display .. ')') or ''
      M.insert_text(it.preset, {
        message = 'WC3: inserted preset ' .. tostring(it.preset) .. display,
      })
    end)
  end)
end

local function open_types(types, query, manifest)
  local terms = {}
  for w in lower(query):gmatch('%S+') do terms[#terms + 1] = w end
  local items = {}
  for _, t in ipairs(types) do
    local hay = lower(table.concat({ t.type or '', t.name or '', t.base or '' }, '\n'))
    local ok = true
    for _, w in ipairs(terms) do
      if not hay:find(w, 1, true) then ok = false break end
    end
    if ok then items[#items + 1] = t end
  end
  if #items == 0 then
    return util.info(('WC3: no trigger types match %s.'):format(vim.inspect(query)))
  end
  pick.select(items, {
    prompt = ('WC3 trigger types — %d%s'):format(#items,
      query ~= '' and (' matching ' .. query) or ''),
    format_item = type_label,
    preview = type_preview,
    preview_title = 'Trigger type',
  }, function(it)
    if not it then return end
    open_presets(it.type, '', manifest, it)
  end)
end

--- `:Wc3TriggerTypes [--type=..] [--project=..] [type] [query]`
function M.trigger_types(args)
  args = args or {}
  local rest, opt_type = take_flag(args, 'type')
  local project_opt
  rest, project_opt = take_flag(rest, 'project')
  local manifest = manifest_for(project_opt)
  if not manifest then
    return util.error('WC3: trigger types need a project (wc3.bni with game=) or --project=<path>.')
  end
  if opt_type and opt_type ~= '' then
    return open_presets(opt_type, trim(table.concat(rest, ' ')), manifest)
  end
  local cwd = cwd_for(manifest)
  agent.call_tool('trg_types', { project = manifest }, { cwd = cwd }, function(types, err)
    if err then return util.error('WC3: trigger types: ' .. tostring(err)) end
    if type(types) ~= 'table' then
      return util.error('WC3: trigger types: the tool gave no type list.')
    end
    -- A first exact type name + query selects its presets directly.
    if #rest > 0 then
      local first = lower(rest[1])
      for _, t in ipairs(types) do
        if lower(t.type) == first or (t.name and lower(t.name) == first) then
          local qparts = {}
          for i = 2, #rest do qparts[#qparts + 1] = rest[i] end
          return open_presets(t.type, trim(table.concat(qparts, ' ')), manifest, t)
        end
      end
    end
    open_types(types, trim(table.concat(rest, ' ')), manifest)
  end)
end

-- ------------------------------------------------------------ natives

local NATIVE_TAG = { native = 'native', ['function'] = 'func', global = 'global' }

local function native_label(it, as_mode)
  local tag = NATIVE_TAG[it.kind] or tostring(it.kind or '?')
  local name = tostring(it.name or '?')
  if as_mode then name = 'Jass::' .. name end
  return ('%-6s %s  (%s:%d)'):format(tag, name,
    tostring(it.script or '?'), tonumber(it.line) or 0)
end

local function native_preview(it, as_mode)
  local name = tostring(it.name or '?')
  local lines = {
    name .. '  —  ' .. tostring(it.kind or '?'),
    '',
    'name:        ' .. name,
    'kind:        ' .. tostring(it.kind or '?'),
    'script:      ' .. tostring(it.script or '?') .. ':' .. tostring(it.line or '?'),
  }
  if as_mode then
    lines[#lines + 1] = 'as name:     Jass::' .. name
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'declaration:'
  lines[#lines + 1] = '  ' .. tostring(it.declaration or '')
  if type(it.comment) == 'string' and it.comment ~= '' then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'comment:'
    for _, l in ipairs(vim.split(it.comment, '\n', { plain = true })) do
      lines[#lines + 1] = '  ' .. l
    end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = as_mode
    and ('Enter: insert Jass::' .. name .. ' at the cursor')
    or 'Enter: insert the name at the cursor'
  return lines
end

--- `:Wc3Natives [--kind=native|function|global|all] [--script=common.j|Blizzard.j|common.ai|jvm.j] [--as] [query]`
function M.natives(args)
  args = args or {}
  local rest, kind = take_flag(args, 'kind')
  local script, limit, path_opt, as_flag
  rest, script = take_flag(rest, 'script')
  rest, limit = take_flag(rest, 'limit')
  rest, path_opt = take_flag(rest, 'path')
  local cleaned = {}
  for _, t in ipairs(rest) do
    if t == '--as' then as_flag = true else cleaned[#cleaned + 1] = t end
  end
  rest = cleaned
  local as_mode = as_flag == true
  if not as_mode then
    local cur = vim.api.nvim_buf_get_name(0)
    local _, cp = util.id_and_path(cur)
    if vim.bo.filetype == 'angelscript' or (cp ~= '' and (util.ext_of(cp) == 'as' or util.ext_of(cp) == 'angelscript')) then
      as_mode = true
    end
  end
  local query = trim(table.concat(rest, ' '))
  local manifest = manifest_for(path_opt)
  local path = current_real_path()
  if path_opt and path_opt ~= '' then path = vim.fn.fnamemodify(vim.fn.expand(path_opt), ':p') end
  if not path then path = manifest and util.dirname(manifest) or vim.fn.getcwd() end
  local targs = { path = path, limit = tonumber(limit) or 500 }
  if query ~= '' then targs.name = query end
  if kind and kind ~= '' then targs.kind = kind end
  if script and script ~= '' then targs.script = script end
  local cwd = manifest and util.dirname(manifest) or vim.uv.cwd()
  agent.call_tool('jass_natives', targs, { cwd = cwd }, function(res, err)
    if err then return util.error('WC3: natives: ' .. tostring(err)) end
    if type(res) ~= 'table' or type(res.items) ~= 'table' then
      return util.error('WC3: natives: the tool gave no item list.')
    end
    local items = res.items
    if #items == 0 then
      return util.info(('WC3: no JASS declarations%s%s.'):format(
        query ~= '' and (' matching ' .. vim.inspect(query)) or '',
        kind and kind ~= '' and (' of kind ' .. kind) or ''))
    end
    local total = tonumber(res.total) or #items
    local more = total > #items and ((' (showing %d of %d)'):format(#items, total)) or ''
    pick.select(items, {
      prompt = ('WC3 JASS declarations%s — %d%s'):format(
        query ~= '' and (' matching ' .. query) or '', #items, more),
      format_item = function(it) return native_label(it, as_mode) end,
      preview = function(it) return native_preview(it, as_mode) end,
      preview_title = 'JASS declaration',
    }, function(it)
      if not it then return end
      local insert = as_mode and ('Jass::' .. tostring(it.name)) or tostring(it.name)
      M.insert_text(insert, {
        message = ('WC3: inserted %s (%s %s:%s)'):format(insert,
          tostring(it.kind or '?'), tostring(it.script or '?'), tostring(it.line or '?')),
      })
    end)
  end)
end

return M
