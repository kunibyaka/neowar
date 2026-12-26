-- Placed things pickers: `:Wc3Units` and `:Wc3Doodads` list what a
-- map places (`doo_list`: units/buildings/items/start locations in
-- `war3mapUnits.doo`, doodads/destructables in `war3map.doo`), with
-- game names when the project's game files are available, filters,
-- a detail preview, and Enter opening the binary-as-text file at the
-- thing's section.

local util = require('neowar.util')
local agent = require('neowar.agent')
local pick = require('neowar.pick')
local maptarget = require('neowar.maptarget')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function lower(s)
  return tostring(s or ''):lower()
end

local function num(v)
  if type(v) ~= 'number' then return tostring(v or '?') end
  if v == math.floor(v) and math.abs(v) < 1e12 then return ('%d'):format(v) end
  return (('%.4f'):format(v):gsub('0+$', ''):gsub('%.$', ''))
end

local function split_commas(s)
  local out = {}
  for p in (tostring(s or '') .. ','):gmatch('([^,]*),') do
    p = trim(p)
    if p ~= '' then out[#out + 1] = p end
  end
  return out
end

local function parse_args(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local rest, map = maptarget.take_map_arg(args or {})
  local opts = { limit = 5000, offset = 0 }
  local qparts = {}
  for _, t in ipairs(rest) do
    local v
    v = t:match('^%-%-id=(.+)$')
    if v then
      opts.ids = split_commas(v)
    else
      v = t:match('^%-%-player=(%d+)$')
      if v then
        opts.player = tonumber(v)
      else
        v = t:match('^%-%-rect=(.+)$')
        if v then
          local parts = split_commas(v)
          if #parts == 4 then
            opts.rect = {
              left = tonumber(parts[1]), bottom = tonumber(parts[2]),
              right = tonumber(parts[3]), top = tonumber(parts[4]),
            }
          end
        else
          v = t:match('^%-%-limit=(%d+)$')
          if v then
            opts.limit = math.max(1, tonumber(v))
          else
            v = t:match('^%-%-offset=(%d+)$')
            if v then
              opts.offset = math.max(0, tonumber(v))
            elseif t ~= '' then
              qparts[#qparts + 1] = t
            end
          end
        end
      end
    end
  end
  return opts, trim(table.concat(qparts, ' ')), map
end
M._parse_args = parse_args

local function filter_items(items, query)
  local terms = {}
  for w in lower(query):gmatch('%S+') do terms[#terms + 1] = w end
  if #terms == 0 then return items end
  local out = {}
  for _, it in ipairs(items) do
    local hay = lower(table.concat({
      it.name or '', it.id or '', it.model or '',
      tostring(it.index or ''), tostring(it.number or ''),
      tostring(it.player or ''), tostring(it.kind or ''),
    }, '\n'))
    local ok = true
    for _, w in ipairs(terms) do
      if not hay:find(w, 1, true) then ok = false break end
    end
    if ok then out[#out + 1] = it end
  end
  return out
end
M._filter = filter_items

local function player_text(p)
  local n = tonumber(p)
  if not n then return '?' end
  if n >= 0 and n < 24 then return ('Player %d (index %d)'):format(n + 1, n) end
  return 'player ' .. tostring(n)
end
M._player_text = player_text

local function flags_text(flags)
  local n = tonumber(flags) or 0
  local low = n % 4
  local name = low == 0 and 'invisible'
    or low == 1 and 'visible non-solid'
    or low == 2 and 'normal'
    or 'normal (unknown low bits)'
  local height = math.floor(n / 4) % 2 == 1
  return ('0x%X (%s%s)'):format(n, name, height and ', z is height' or '')
end
M._flags_text = flags_text

local function scale_text(scale)
  if type(scale) == 'table' then
    local parts = {}
    for i = 1, #scale do parts[#parts + 1] = num(scale[i]) end
    if #parts > 0 then return table.concat(parts, ', ') end
  end
  return tostring(scale or '?')
end

local function item_label(it, is_unit)
  local name = (type(it.name) == 'string' and it.name ~= '') and it.name
    or ('(unnamed ' .. tostring(it.id or '?') .. ')')
  local s = ('#%d  %s [%s]'):format(tonumber(it.index) or 0, name, tostring(it.id or '?'))
  if is_unit then
    s = s .. '  ' .. player_text(it.player)
  end
  s = s .. ('  (%s, %s)'):format(num(it.x), num(it.y))
  return s
end
M._item_label = item_label

local function add_default_suffix(v)
  local n = tonumber(v)
  if v == 'default' then return 'default' end
  if n == -1 then return '-1 (default)' end
  return tostring(v)
end

local function preview(it, is_unit, member)
  local name = (type(it.name) == 'string' and it.name ~= '') and it.name or '(unnamed)'
  local lines = {
    ('#%d  %s'):format(tonumber(it.index) or 0, name),
    '',
    ('id:       %s'):format(tostring(it.id or '?')),
  }
  if type(it.model) == 'string' and it.model ~= '' then
    lines[#lines + 1] = 'model:    ' .. it.model
  end
  if is_unit then
    lines[#lines + 1] = 'owner:    ' .. player_text(it.player)
  end
  lines[#lines + 1] = ('position: x=%s, y=%s, z=%s'):format(num(it.x), num(it.y), num(it.z))
  lines[#lines + 1] = ('angle:    %s rad'):format(num(it.angle))
  lines[#lines + 1] = 'scale:    ' .. scale_text(it.scale)
  if is_unit then
    lines[#lines + 1] = ('hit pts:  %s'):format(add_default_suffix(it.hp))
    lines[#lines + 1] = ('mana:     %s'):format(add_default_suffix(it.mana))
    lines[#lines + 1] = ('level:    %s'):format(tostring(it.level or '?'))
    if type(it.abilities) == 'number' then
      lines[#lines + 1] = ('abilities: %d'):format(it.abilities)
    end
    if type(it.items) == 'table' and #it.items > 0 then
      local parts = {}
      for _, pair in ipairs(it.items) do
        if type(pair) == 'table' and #pair >= 2 then
          parts[#parts + 1] = ('slot %s: %s'):format(tostring(pair[1]), tostring(pair[2]))
        else
          parts[#parts + 1] = tostring(pair)
        end
      end
      lines[#lines + 1] = 'items:    ' .. table.concat(parts, ', ')
    end
    if type(it.random) == 'table' then
      local ok, encoded = pcall(vim.json.encode, it.random)
      lines[#lines + 1] = 'random:   ' .. (ok and encoded or tostring(it.random))
    end
  else
    lines[#lines + 1] = 'flags:    ' .. flags_text(it.flags)
    lines[#lines + 1] = ('life:     %s'):format(tostring(it.life or '?'))
  end
  lines[#lines + 1] = ('number:   %s'):format(tostring(it.number or '?'))
  lines[#lines + 1] = ''
  lines[#lines + 1] = ('Enter: open %s at this section'):format(member)
  return lines
end
M._preview = preview

function M._open(kind, args)
  local is_unit = kind == 'units'
  local member = is_unit and 'war3mapUnits.doo' or 'war3map.doo'
  local header = is_unit and 'unit' or 'doodad'
  local opts, query, map_arg = parse_args(args)
  local target = maptarget.resolve(member, map_arg)
  if not target then
    return util.notify(('WC3: no map found for %s (open a map or project, or pass --map=<map.w3x>).')
      :format(member), vim.log.levels.WARN)
  end
  local extra = { limit = opts.limit, offset = opts.offset }
  if opts.ids and #opts.ids > 0 then extra.id = opts.ids end
  if opts.player then extra.player = opts.player end
  if opts.rect then
    extra.left = opts.rect.left
    extra.bottom = opts.rect.bottom
    extra.right = opts.rect.right
    extra.top = opts.rect.top
  end
  local targs = maptarget.tool_args(target, true, extra)
  agent.call_tool('doo_list', targs, { cwd = maptarget.cwd(target) }, function(res, err)
    if err then
      return util.error(('WC3: %s: %s'):format(kind, tostring(err)))
    end
    if type(res) ~= 'table' or type(res.things) ~= 'table' then
      return util.error(('WC3: %s: the tool gave no item list.'):format(kind))
    end
    local things = res.things
    local total = tonumber(res.total) or #things
    local matched = tonumber(res.matched) or #things
    if #things == 0 then
      if total > 0 then
        return util.info(('WC3: no %s match the filters in the map.'):format(kind))
      end
      return util.info(('WC3: the map has no placed %s.'):format(kind))
    end
    local items = filter_items(things, query)
    if #items == 0 then
      return util.info(('WC3: no placed %s match %s.'):format(kind, vim.inspect(query)))
    end
    local label = target.archive and util.basename(target.archive)
      or util.basename(target.path or member)
    local more = matched > #things and ((' (showing %d of %d)'):format(#things, matched)) or ''
    pick.select(items, {
      prompt = ('WC3 %s in %s — %d%s%s'):format(kind, label, #items,
        query ~= '' and (' matching ' .. query) or '', more),
      format_item = function(it) return item_label(it, is_unit) end,
      preview = function(it) return preview(it, is_unit, member) end,
      preview_title = member,
    }, function(it)
      if not it then return end
      local ordinal = (tonumber(it.index) or 0) + 1
      maptarget.open_at(target, function(lines)
        return maptarget.find_section(lines, header, ordinal)
      end, ('%s #%d'):format(header, tonumber(it.index) or 0))
    end)
  end)
end

--- `:Wc3Units [--id=..] [--player=N] [--rect=l,b,r,t] [--limit=N] [--map=..] [query]`
function M.units(args) return M._open('units', args) end

--- `:Wc3Doodads [--id=..] [--rect=l,b,r,t] [--limit=N] [--map=..] [query]`
function M.doodads(args) return M._open('doodads', args) end

return M
