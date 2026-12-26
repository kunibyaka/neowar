-- Map metadata pickers: `:Wc3Regions`, `:Wc3Cameras`, `:Wc3Sounds`,
-- `:Wc3Imports` and `:Wc3MinimapIcons`. Each lists one of the map's
-- data files through its tool (`w3r_list`, `w3c_list`, `w3s_list`,
-- `imp_list`, `mmp_list`), previews an entry and opens the decoded
-- binary-as-text file at its section/line.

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
M._num = num

local function list_text(v)
  if type(v) == 'table' then
    local parts = {}
    for _, x in ipairs(v) do parts[#parts + 1] = tostring(x) end
    return table.concat(parts, ', ')
  end
  return tostring(v or '')
end

local function hex_color(r, g, b)
  return ('#%02X%02X%02X'):format(
    math.max(0, math.min(255, tonumber(r) or 0)),
    math.max(0, math.min(255, tonumber(g) or 0)),
    math.max(0, math.min(255, tonumber(b) or 0)))
end

local function filter_items(items, query)
  local terms = {}
  for w in lower(query):gmatch('%S+') do terms[#terms + 1] = w end
  if #terms == 0 then return items end
  local out = {}
  for _, it in ipairs(items) do
    local parts = {}
    for k, v in pairs(it) do
      if type(v) ~= 'table' and not tostring(k):match('^__') then
        parts[#parts + 1] = tostring(v)
      end
    end
    local hay = lower(table.concat(parts, '\n'))
    local ok = true
    for _, w in ipairs(terms) do
      if not hay:find(w, 1, true) then ok = false break end
    end
    if ok then out[#out + 1] = it end
  end
  return out
end
M._filter = filter_items

local function append_extras(lines, it, shown)
  local extra = {}
  for k, v in pairs(it) do
    local key = tostring(k)
    if not shown[key] and type(v) ~= 'table' and not key:match('^__') then
      extra[#extra + 1] = key
    end
  end
  table.sort(extra)
  for _, key in ipairs(extra) do
    lines[#lines + 1] = ('%-12s %s'):format(key .. ':', tostring(it[key]))
  end
end

local function mark(shown, ...)
  for _, k in ipairs({ ... }) do shown[k] = true end
end

-- ------------------------------------------------------------ regions

local function weather_id(it)
  local w = tostring(it.weather or '')
  if w == '' or w == '0x00000000' or w == '0' then return '' end
  return w
end

local function region_label(it)
  local wh = weather_id(it)
  local wname = type(it.weather_name) == 'string' and it.weather_name ~= ''
    and (' (' .. it.weather_name .. ')') or ''
  return ('[%s] #%s  %s%s  (%s, %s)-(%s, %s)'):format(
    tostring(it.name or '?'), tostring(it.index or '0'), tostring(it.variable or ''),
    wh ~= '' and ('  ' .. wh .. wname) or '',
    num(it.left), num(it.bottom), num(it.right), num(it.top))
end

local function region_preview(it)
  local lines = {
    tostring(it.name or '?') .. '  —  region',
    '',
    ('variable:  %s'):format(tostring(it.variable or '')),
    ('index:     %s'):format(tostring(it.index or '?')),
    ('left:      %s'):format(num(it.left)),
    ('bottom:    %s'):format(num(it.bottom)),
    ('right:     %s'):format(num(it.right)),
    ('top:       %s'):format(num(it.top)),
    ('size:      %s × %s'):format(
      num((tonumber(it.right) or 0) - (tonumber(it.left) or 0)),
      num((tonumber(it.top) or 0) - (tonumber(it.bottom) or 0))),
  }
  local wh = weather_id(it)
  if wh ~= '' then
    lines[#lines + 1] = ('weather:   %s%s'):format(wh,
      type(it.weather_name) == 'string' and it.weather_name ~= ''
        and (' (' .. it.weather_name .. ')') or '')
  else
    lines[#lines + 1] = 'weather:   (none)'
  end
  lines[#lines + 1] = ('sound:     %s'):format(
    tostring(it.sound or '') ~= '' and tostring(it.sound) or '(none)')
  if it.red ~= nil then
    lines[#lines + 1] = ('color:     %s,%s,%s,%s  %s'):format(
      tostring(it.red), tostring(it.green), tostring(it.blue), tostring(it.alpha),
      hex_color(it.red, it.green, it.blue))
  end
  local shown = {}
  mark(shown, 'name', 'variable', 'index', 'left', 'bottom', 'right', 'top',
    'weather', 'weather_name', 'sound', 'red', 'green', 'blue', 'alpha',
    'block_camera', 'minimap_color')
  for _, k in ipairs({ 'block_camera', 'minimap_color' }) do
    if it[k] ~= nil then
      lines[#lines + 1] = ('%-12s %s'):format(k .. ':', tostring(it[k]))
    end
  end
  append_extras(lines, it, shown)
  return lines
end

-- ------------------------------------------------------------ cameras

local CAMERA_FIELDS = {
  'target_x', 'target_y', 'z_offset', 'rotation', 'angle_of_attack',
  'distance', 'roll', 'field_of_view', 'far_z', 'near_z', 'local_pitch',
  'local_yaw', 'local_roll', 'depth_of_field', 'depth_of_field_scale',
  'absolute_z',
}

local function camera_label(it)
  return ('[%s] #%s  %s  (%s, %s)'):format(
    tostring(it.name or '?'), tostring(it.index or '0'),
    tostring(it.variable or ''), num(it.target_x), num(it.target_y))
end

local function camera_preview(it)
  local lines = {
    tostring(it.name or '?') .. '  —  camera',
    '',
    ('variable:  %s'):format(tostring(it.variable or '')),
    ('index:     %s'):format(tostring(it.index or '?')),
  }
  local shown = { name = true, variable = true, index = true }
  for _, k in ipairs(CAMERA_FIELDS) do
    shown[k] = true
    if it[k] ~= nil then
      lines[#lines + 1] = ('%-12s %s'):format(k .. ':', num(it[k]))
    end
  end
  if it.free ~= nil then
    shown.free = true
    lines[#lines + 1] = ('%-12s %s'):format('free:', tostring(it.free))
  end
  append_extras(lines, it, shown)
  return lines
end

-- ------------------------------------------------------------ sounds

local SOUND_FIELDS = {
  'file', 'eax', 'eax_name', 'flags', 'flag_names', 'channel', 'channel_name',
  'fade_in', 'fade_out', 'volume', 'pitch', 'min_distance', 'max_distance',
  'distance_cutoff', 'cone_inside', 'cone_outside', 'cone_outside_volume',
  'cone_x', 'cone_y', 'cone_z',
}

local function sound_label(it)
  local flags = type(it.flag_names) == 'table' and #it.flag_names > 0
    and ('  [%s]'):format(list_text(it.flag_names)) or ''
  local file = tostring(it.file or '')
  return ('%s  %s%s'):format(tostring(it.name or '?'), file, flags)
end

local function sound_preview(it)
  local lines = {
    tostring(it.name or '?') .. '  —  sound',
    '',
    ('variable:  %s'):format(tostring(it.name or '')),
    ('index:     %s'):format(tostring(it.index or '?')),
  }
  local shown = { name = true, index = true }
  for _, k in ipairs(SOUND_FIELDS) do
    local v = it[k]
    if v ~= nil then
      if k == 'flags' and type(v) == 'number' then
        local names = type(it.flag_names) == 'table' and #it.flag_names > 0
          and (' (' .. list_text(it.flag_names) .. ')') or ''
        lines[#lines + 1] = ('%-12s 0x%X%s'):format('flags:', v, names)
      elseif k == 'eax' then
        lines[#lines + 1] = ('%-12s %s'):format('eax:', tostring(v))
      elseif k == 'eax_name' then
        if type(v) == 'string' and v ~= '' then
          lines[#lines + 1] = ('%-12s %s'):format('eax name:', v)
        end
      elseif k == 'channel' then
        lines[#lines + 1] = ('%-12s %s%s'):format('channel:', tostring(v),
          type(it.channel_name) == 'string' and it.channel_name ~= ''
            and (' (' .. it.channel_name .. ')') or '')
      elseif k == 'channel_name' then
        -- shown with channel
      elseif k == 'flag_names' then
        -- shown with flags
      else
        lines[#lines + 1] = ('%-12s %s'):format(k .. ':', tostring(v))
      end
      shown[k] = true
    end
  end
  append_extras(lines, it, shown)
  return lines
end

-- ------------------------------------------------------------ imports

local function import_label(it)
  local s = tostring(it.path or '?')
  if type(it.in_map) == 'string' and it.in_map ~= '' and it.in_map ~= it.path then
    s = s .. '  →  ' .. it.in_map
  end
  if type(it.flag_names) == 'table' and #it.flag_names > 0 then
    s = s .. ('  [%s]'):format(list_text(it.flag_names))
  end
  return s
end

local function import_preview(it)
  local lines = {
    tostring(it.path or '?') .. '  —  import',
    '',
    ('path:      %s'):format(tostring(it.path or '')),
    ('in map:    %s'):format(tostring(it.in_map or '')),
  }
  local flags = tonumber(it.flags) or 0
  local names = type(it.flag_names) == 'table' and list_text(it.flag_names) or ''
  lines[#lines + 1] = ('flags:     0x%02X%s'):format(flags,
    names ~= '' and (' (' .. names .. ')') or '')
  return lines
end

-- ------------------------------------------------------------ minimap icons

local function icon_label(it)
  local index = tonumber(it.__order) or 0
  return ('#%d  %s  (%s, %s)'):format(index,
    tostring(it.kind_name or ('kind ' .. tostring(it.kind or '?'))),
    num(it.x), num(it.y))
end

local function icon_preview(it)
  local index = tonumber(it.__order) or 0
  local lines = {
    ('Minimap icon #%d'):format(index),
    '',
    ('kind:      %s (%s)'):format(tostring(it.kind_name or '?'), tostring(it.kind or '?')),
    ('position:  x=%s, y=%s  (0-255 minimap coordinates)'):format(num(it.x), num(it.y)),
  }
  if it.red ~= nil then
    lines[#lines + 1] = ('color:     %s,%s,%s,%s  %s'):format(
      tostring(it.red), tostring(it.green), tostring(it.blue), tostring(it.alpha),
      hex_color(it.red, it.green, it.blue))
  end
  return lines
end

-- ------------------------------------------------------------ generic run

local function run(spec, args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local rest, map_arg = maptarget.take_map_arg(args or {})
  local query = trim(table.concat(rest, ' '))
  local target = maptarget.resolve(spec.member, map_arg)
  if not target then
    return util.notify(('WC3: no map found for %s (open a map or project, or pass --map=<map.w3x>).')
      :format(spec.member), vim.log.levels.WARN)
  end
  local targs = maptarget.tool_args(target, spec.project, {})
  agent.call_tool(spec.tool, targs, { cwd = maptarget.cwd(target) }, function(res, err)
    if err then
      return util.error(('WC3: %s: %s'):format(spec.label, tostring(err)))
    end
    if type(res) ~= 'table' then
      return util.error(('WC3: %s: the tool gave no answer.'):format(spec.label))
    end
    local list = spec.collection(res)
    if type(list) ~= 'table' then list = {} end
    if #list == 0 then
      return util.info(('WC3: the map has no %s.'):format(spec.label))
    end
    for i, it in ipairs(list) do
      if type(it) == 'table' then it.__order = i - 1 end
    end
    local items = filter_items(list, query)
    if #items == 0 then
      return util.info(('WC3: no %s match %s.'):format(spec.label, vim.inspect(query)))
    end
    local label = target.archive and util.basename(target.archive)
      or util.basename(target.path or spec.member)
    pick.select(items, {
      prompt = ('WC3 %s in %s — %d%s'):format(spec.label, label, #items,
        query ~= '' and (' matching ' .. query) or ''),
      format_item = spec.label_item,
      preview = function(it)
        local lines = spec.preview(it)
        lines[#lines + 1] = ''
        lines[#lines + 1] = ('Enter: open %s at this entry'):format(spec.member)
        return lines
      end,
      preview_title = spec.member,
    }, function(it)
      if not it then return end
      maptarget.open_at(target, function(lines)
        return spec.locate(it, lines)
      end, spec.entry_label(it))
    end)
  end)
end
M._run = run


local regions_spec = {
  label = 'regions',
  member = 'war3map.w3r',
  tool = 'w3r_list',
  project = true,
  collection = function(res) return res.regions end,
  label_item = region_label,
  preview = region_preview,
  locate = function(it, lines) return maptarget.find_section_named(lines, it.name) end,
  entry_label = function(it) return ('region %q'):format(tostring(it.name or '?')) end,
}

local cameras_spec = {
  label = 'cameras',
  member = 'war3map.w3c',
  tool = 'w3c_list',
  project = false,
  collection = function(res) return res.cameras end,
  label_item = camera_label,
  preview = camera_preview,
  locate = function(it, lines) return maptarget.find_section_named(lines, it.name) end,
  entry_label = function(it) return ('camera %q'):format(tostring(it.name or '?')) end,
}

local sounds_spec = {
  label = 'sounds',
  member = 'war3map.w3s',
  tool = 'w3s_list',
  project = true,
  collection = function(res) return res.sounds end,
  label_item = sound_label,
  preview = sound_preview,
  locate = function(it, lines) return maptarget.find_section_named(lines, it.name) end,
  entry_label = function(it) return ('sound %q'):format(tostring(it.name or '?')) end,
}

-- The editor's text of war3map.imp is one in-map path per line (its
-- `path_in_map`, e.g. `war3mapImported\Icon.blp`), not the BNI that
-- imp_text gives; match by that path and fall back to file order.
local function import_locator(it)
  return function(lines)
    local want_in = trim(it.in_map)
    local want_path = trim(it.path)
    for i, line in ipairs(lines) do
      local t = trim(line)
      if (want_in ~= '' and t == want_in) or (want_path ~= '' and t == want_path) then
        return i
      end
    end
    local order = tonumber(it.__order) or 0
    local n = 0
    for i, line in ipairs(lines) do
      if trim(line) ~= '' then
        if n == order then return i end
        n = n + 1
      end
    end
    return nil
  end
end

local imports_spec = {
  label = 'imports',
  member = 'war3map.imp',
  tool = 'imp_list',
  project = false,
  collection = function(res) return res.files end,
  label_item = import_label,
  preview = import_preview,
  locate = function(it, lines) return import_locator(it)(lines) end,
  entry_label = function(it) return ('import %q'):format(tostring(it.path or '?')) end,
}

local icons_spec = {
  label = 'minimap icons',
  member = 'war3map.mmp',
  tool = 'mmp_list',
  project = false,
  collection = function(res) return res.icons end,
  label_item = icon_label,
  preview = icon_preview,
  locate = function(it, lines)
    return maptarget.find_section(lines, 'icon', (tonumber(it.__order) or 0) + 1)
  end,
  entry_label = function(it)
    return ('minimap icon #%d'):format(tonumber(it.__order) or 0)
  end,
}

--- `:Wc3Regions [--map=..] [query]`
function M.regions(args) return run(regions_spec, args) end
--- `:Wc3Cameras [--map=..] [query]`
function M.cameras(args) return run(cameras_spec, args) end
--- `:Wc3Sounds [--map=..] [query]`
function M.sounds(args) return run(sounds_spec, args) end
--- `:Wc3Imports [--map=..] [query]`
function M.imports(args) return run(imports_spec, args) end
--- `:Wc3MinimapIcons [--map=..] [query]`
function M.minimap_icons(args) return run(icons_spec, args) end


return M
