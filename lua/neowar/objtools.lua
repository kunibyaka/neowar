-- Object tools: `:Wc3ObjectDiff` (a custom/changed object against its
-- standard values via `wc3 tool obj_values`) and `:Wc3ObjectFind`
-- (search the game's standard objects and the map's own by name or a
-- field condition via `wc3 tool obj_find`).

local util = require('neowar.util')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')
local objbrowser = require('neowar.objbrowser')

local M = {}

local KINDS = { 'unit', 'item', 'destructable', 'doodad', 'ability', 'buff', 'upgrade' }
local KIND_SET = {}
for _, k in ipairs(KINDS) do KIND_SET[k] = true end

local OBJECT_KIND = {
  w3a = 'ability', w3b = 'buff', w3d = 'doodad', w3h = 'destructable',
  w3q = 'upgrade', w3t = 'item', w3u = 'unit',
}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function tokens_of(args)
  if args == nil then return {} end
  if type(args) == 'string' then
    local t = vim.split(trim(args), '%s+')
    if #t == 1 and t[1] == '' then return {} end
    return t
  end
  if type(args) == 'table' then return vim.deepcopy(args) end
  return { tostring(args) }
end

local function rawcode_under_cursor()
  local word = vim.fn.expand('<cword>')
  if type(word) == 'string' and word:match('^[%w][%w][%w][%w]$') then return word end
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local around = line:sub(math.max(1, col - 8), math.min(#line, col + 8))
  local q = around:match("'([%w][%w][%w][%w])'")
  if q then return q end
  local bare = line:match('%f[%w]([%w][%w][%w][%w])%f[%W]')
  return bare
end

local function manifest_for(cb)
  local mpath = project.manifest_of(nil) or util.manifest_of(vim.uv.cwd())
  if mpath then return cb(mpath) end
  project.pick_manifest(nil, 'Objects of which project?', cb)
end

local function format_field_label(f)
  local label = tostring(f.name or f.field or '?')
  if f.field and f.field ~= '' and tostring(f.name or '') ~= tostring(f.field) then
    label = label .. ' [' .. tostring(f.field) .. ']'
  end
  if f.type and f.type ~= '' then label = label .. ' (' .. tostring(f.type) .. ')' end
  local level = tonumber(f.level)
  if level and level > 0 then label = label .. '  L' .. tostring(level) end
  local column = tonumber(f.column)
  if column and column > 1 then label = label .. '  col ' .. tostring(column) end
  return label
end

--- `:Wc3ObjectDiff [rawcode] [kind]`: changed fields of an object as
--- the map sees it against the game's standard values.
function M.diff(args)
  local toks = tokens_of(args)
  local code, kind = nil, nil
  for _, t in ipairs(toks) do
    local k = t:lower()
    if not code and #t == 4 and not KIND_SET[k] then
      code = t
    elseif not kind and KIND_SET[k] then
      kind = k
    elseif not code then
      code = t
    end
  end
  if not code or code == '' then code = rawcode_under_cursor() end
  if not code or code == '' then
    return util.notify('WC3: Object diff: name a rawcode (or place cursor on one).', vim.log.levels.WARN)
  end
  local function proceed(mpath, k)
    local args = {
      kind = k,
      object = code,
      project = mpath,
      changed = true,
    }
    agent.call_tool('obj_values', args, { cwd = util.dirname(mpath) }, function(res, err)
      if err then return util.error('WC3: Object diff: ' .. tostring(err)) end
      if type(res) ~= 'table' then
        return util.error('WC3: Object diff: the tool gave no answer.')
      end
      local fields = type(res.fields) == 'table' and res.fields or {}
      local lines = {
        ('Object %s (%s)'):format(tostring(res.id or code), k),
        'name:   ' .. tostring(res.name or ''),
        'base:   ' .. tostring(res.base or '?'),
        ('levels: %s'):format(tostring(res.levels or 1)),
        '',
      }
      if #fields == 0 then
        lines[#lines + 1] = 'No changed fields (matches the standard object).'
      else
        lines[#lines + 1] = ('Changed fields (%d):'):format(#fields)
        lines[#lines + 1] = ''
        for _, f in ipairs(fields) do
          lines[#lines + 1] = '  ' .. format_field_label(f)
          lines[#lines + 1] = '    now:      ' .. tostring(f.value)
          lines[#lines + 1] = '    standard: ' .. (f.default == nil and '?' or tostring(f.default))
        end
      end
      lines[#lines + 1] = ''
      lines[#lines + 1] = 'source: wc3 tool obj_values (the map over the game), changed=true'
      util.float(lines, {
        title = ('WC3: Object diff %s (%s)'):format(code, k),
        enter = true,
        filetype = 'text',
      })
    end)
  end
  manifest_for(function(mpath)
    if not mpath then return end
    local k = kind
    if not k then
      local name = vim.api.nvim_buf_get_name(0)
      local _, path = util.id_and_path(name)
      if path ~= '' then k = OBJECT_KIND[util.ext_of(path)] end
    end
    if not k then
      local entry = objbrowser.find_project_entry(mpath, code)
      if entry and entry.kind then k = entry.kind end
    end
    if k then return proceed(mpath, k) end
    pick.select(KINDS, {
      prompt = 'Object kind for ' .. code .. ':',
    }, function(chosen)
      if chosen then proceed(mpath, chosen) end
    end)
  end)
end

local function parse_query(q)
  q = trim(q)
  if q == '' then return {} end
  -- Lua patterns have no alternation: find the first comparison operator
  -- by scanning the known spellings (longer wins on a tie).
  local ops = { '>=', '<=', '!=', '==', '=', '>', '<' }
  local best_pos, best_op = nil, nil
  for _, op in ipairs(ops) do
    local p = q:find(op, 1, true)
    if p and (not best_pos or p < best_pos or (p == best_pos and #op > #best_op)) then
      best_pos, best_op = p, op
    end
  end
  if best_pos then
    local field = trim(q:sub(1, best_pos - 1))
    local value = trim(q:sub(best_pos + #best_op))
    if field ~= '' and value ~= '' then
      if best_op == '==' then best_op = '=' end
      if field:lower() == 'name' then return { name = value } end
      return { field = field, op = best_op, value = value }
    end
  end
  local field, rest = q:match('^(%S+)%s+(.*)$')
  if field then
    local word, value = rest:match('^(%S+)%s+(.+)$')
    if word and (word:lower() == 'contains' or word == '=' or word == '!=' or word == '>'
      or word == '>=' or word == '<' or word == '<=') then
      field, value = trim(field), trim(value)
      word = word:lower()
      if field:lower() == 'name' then return { name = value } end
      return { field = field, op = word, value = value }
    end
  end
  return { name = q }
end

--- `:Wc3ObjectFind [kind] [name or field op value ...]`: Telescope
--- picker over the game's standard objects and the map's own.
function M.find(args)
  local toks = tokens_of(args)
  local kind = nil
  for i, t in ipairs(toks) do
    if KIND_SET[t:lower()] then
      kind = t:lower()
      table.remove(toks, i)
      break
    end
  end
  local query = trim(table.concat(toks, ' '))
  local function with_kind(k)
    local function run(q)
      manifest_for(function(mpath)
        if not mpath then return end
        local filter = parse_query(q)
        local targs = { kind = k, project = mpath, limit = 500 }
        for key, val in pairs(filter) do targs[key] = val end
        agent.call_tool('obj_find', targs, { cwd = util.dirname(mpath) }, function(res, err)
          if err then return util.error('WC3: Object find: ' .. tostring(err)) end
          if type(res) ~= 'table' or type(res.objects) ~= 'table' then
            return util.error('WC3: Object find: the tool gave no objects.')
          end
          local list = res.objects
          if #list == 0 then
            return util.info(('WC3: no %s objects match %s.'):format(k,
              q ~= '' and vim.inspect(q) or 'the filter'))
          end
          local total = tonumber(res.total) or #list
          pick.select(list, {
            prompt = ('WC3 %s objects — %d%s%s'):format(
              k, #list, total > #list and (' of ' .. total) or '',
              q ~= '' and (' matching ' .. q) or ''),
            format_item = function(o)
              local s = ('%s  %s'):format(tostring(o.id or '?'), tostring(o.name or ''))
              if o.base and o.base ~= o.id then s = s .. '  <' .. tostring(o.base) .. '>' end
              if o.value ~= nil then s = s .. '  [' .. tostring(o.value) .. ']' end
              return s
            end,
            preview = function(o)
              local lines = {
                'id:   ' .. tostring(o.id or ''),
                'name: ' .. tostring(o.name or ''),
                'kind: ' .. k,
              }
              if o.base and o.base ~= o.id then
                lines[#lines + 1] = 'base: ' .. tostring(o.base)
              end
              if o.value ~= nil then
                lines[#lines + 1] = 'value: ' .. tostring(o.value)
              end
              lines[#lines + 1] = ''
              lines[#lines + 1] = 'Enter: open its section in the map (if the map has one)'
              return lines
            end,
            preview_title = 'Object',
          }, function(o)
            if not o then return end
            local entry = objbrowser.find_project_entry(mpath, o.id)
            if entry then
              objbrowser.open_entry(entry)
            else
              util.notify(('WC3: %s is a standard game object with no section in this map'
                .. ' (:Wc3ObjectStandards can make a changed copy).'):format(tostring(o.id)),
                vim.log.levels.INFO)
            end
          end)
        end)
      end)
    end
    if query ~= '' then return run(query) end
    local word = vim.fn.expand('<cword>')
    vim.ui.input({
      prompt = ('Search %s objects (name, or field op value): '):format(k),
      default = type(word) == 'string' and word or '',
    }, function(v)
      if v ~= nil then run(trim(v)) end
    end)
  end
  if kind then return with_kind(kind) end
  pick.select(KINDS, {
    prompt = 'Objects of which kind:',
  }, function(chosen)
    if chosen then with_kind(chosen) end
  end)
end

M._parse_query = parse_query
M._KINDS = KINDS

return M
