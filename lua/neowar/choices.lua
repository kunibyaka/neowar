-- Parameter choices of the trigger and AI editors (`TRIGGER_CHOICES` /
-- AI condition CHOICES): preset, variable, function, object and typed
-- value pickers, shared by `triggers.lua` and `ai.lua`. Object lists mix
-- the map's own with the game's and get a "Custom only" switch with its
-- count; lists have previews.

local pick = require('neowar.pick')
local util = require('neowar.util')

local M = {}

--- The "Custom only" switch for object items (`item.custom`).
M.only_custom = {
  {
    id = 'custom',
    label = 'Custom only',
    more = "The map's own objects, not the game's",
    test = function(it) return it.custom == true end,
  },
}

local function preset_items(c)
  local items = {}
  for _, p in ipairs(c.presets or {}) do
    items[#items + 1] = { label = p[2], value = p[1] }
  end
  return items
end

local function variable_items(c)
  local items = {}
  for _, v in ipairs(c.variables or {}) do
    local label = v[1] .. (v[3] and '[]' or '') .. ' : ' .. (v[2] or '')
      .. (v[4] and v[4] ~= '' and (' (' .. v[4] .. ')') or '')
    items[#items + 1] = {
      label = label, value = v[1], is_array = v[3], var = v,
    }
  end
  return items
end

local function call_items(c)
  local items = {}
  for _, call in ipairs(c.calls or {}) do
    local label = call[3] and call[3] ~= '' and (call[3] .. ' - ' .. call[2]) or call[2]
    items[#items + 1] = { label = label, value = call[1], call = call }
  end
  return items
end

local function object_items(c)
  local items = {}
  for _, o in ipairs(c.objects or {}) do
    items[#items + 1] = {
      label = o[2] .. ' [' .. o[1] .. ']',
      value = o[1],
      name = o[2],
      id = o[1],
      custom = o[3] == true,
    }
  end
  items[#items + 1] = {
    label = '(type an id)', custom = false, __type_id = true,
  }
  return items
end

local function preview_preset(it)
  return { it.label or '?', 'value: ' .. tostring(it.value or '?'), '', 'A preset of the game.' }
end

local function preview_variable(it)
  local v = it.var or {}
  local lines = {
    tostring(v[1] or it.value or '?'),
    'type:  ' .. tostring(v[2] or '?'),
    'array: ' .. (v[3] and 'yes' or 'no'),
  }
  if v[4] and v[4] ~= '' then lines[#lines + 1] = 'scope: ' .. tostring(v[4]) end
  return lines
end

local function preview_call(it)
  local call = it.call or {}
  local lines = {
    tostring(call[2] or it.value or '?'),
    'name:     ' .. tostring(call[1] or it.value or '?'),
  }
  if call[3] and call[3] ~= '' then lines[#lines + 1] = 'category: ' .. call[3] end
  return lines
end

local function preview_object(it)
  if it.__type_id then
    return { '(type an id)', '', 'An object id not in the list: typed by hand.' }
  end
  local lines = {
    tostring(it.name or '?'),
    'rawcode: ' .. tostring(it.id or it.value or '?'),
  }
  lines[#lines + 1] = 'source:  ' .. (it.custom and "the map's own (custom)" or "the game's")
  return lines
end

--- Pick a parameter value for `c` (the server's choices JSON). `set_param(kind,
--- value)` is called with the chosen `preset`/`variable`/`array`/`call`/`value`;
--- `opts.nothing` overrides the "nothing to pick" note.
function M.pick_parameter(c, set_param, opts)
  opts = opts or {}
  local options = {}
  local function add(label, more, run)
    options[#options + 1] = { label = label, more = more, run = run }
  end
  if c.presets and #c.presets > 0 then
    add('Preset', "A preset value of the game's", function()
      pick.select(preset_items(c), {
        prompt = 'Preset:',
        format_item = function(it) return it.label end,
        preview = preview_preset,
        preview_title = 'Preset',
      }, function(picked)
        if picked then set_param('preset', picked.value) end
      end)
    end)
  end
  if c.variables and #c.variables > 0 then
    add('Variable', "The map's variables of this type", function()
      pick.select(variable_items(c), {
        prompt = 'Variable:',
        format_item = function(it) return it.label end,
        preview = preview_variable,
        preview_title = 'Variable',
      }, function(picked)
        if picked then set_param(picked.is_array and 'array' or 'variable', picked.value) end
      end)
    end)
  end
  if c.calls and #c.calls > 0 then
    add('Function', "A function that returns this type", function()
      pick.select(call_items(c), {
        prompt = 'Function:',
        format_item = function(it) return it.label end,
        preview = preview_call,
        preview_title = 'Function',
      }, function(picked)
        if picked then set_param('call', picked.value) end
      end)
    end)
  end
  if c.value and c.objects and #c.objects > 0 then
    add('Value (object)', "Pick an object by name (the map's own or the game's), or type an id",
      function()
        pick.select(object_items(c), {
          prompt = 'Object by name:',
          format_item = function(it) return it.label end,
          only = M.only_custom,
          preview = preview_object,
          preview_title = 'Object',
        }, function(picked)
          if not picked then return end
          if picked.__type_id or picked.value == nil then
            return vim.ui.input({ prompt = 'Object id: ' }, function(v)
              if v ~= nil and v ~= '' then set_param('value', v) end
            end)
          end
          set_param('value', picked.value)
        end)
      end)
  elseif c.value then
    add('Value', "Type this parameter's value", function()
      local default = (c.current and c.current.kind == 'value') and c.current.value or ''
      vim.ui.input({ prompt = 'Value: ', default = default }, function(v)
        if v ~= nil then set_param('value', v) end
      end)
    end)
  end
  if #options == 0 then
    return util.notify(opts.nothing or
      ('WC3: nothing of type %s to pick: edit the text.'):format(c.type_name or c.type or '?'),
      vim.log.levels.WARN)
  end
  pick.select(options, {
    prompt = ('Parameter (%s):'):format(c.type_name or c.type or '?'),
    format_item = function(it) return it.label end,
    preview = function(it)
      local lines = { it.label }
      if it.more and it.more ~= '' then lines[#lines + 1] = it.more end
      return lines
    end,
    preview_title = 'Parameter',
  }, function(picked)
    if picked and picked.run then picked.run() end
  end)
end

--- A catalog of functions to pick from (trigger actions/events/conditions
--- or AI conditions): each with its category and hint as a preview.
function M.catalog_items(items)
  local out = {}
  for _, item in ipairs(items or {}) do
    local name, ttl, cat, hint, show = item[1], item[2], item[3], item[4], item[5]
    local label = ttl or name
    if show and cat and cat ~= '' then label = cat .. ' - ' .. label end
    if hint and hint ~= '' then label = label .. '  — ' .. hint end
    out[#out + 1] = {
      label = label, name = name, title = ttl, category = cat,
      hint = hint, show = show,
    }
  end
  return out
end

function M.catalog_preview(it)
  local lines = {
    tostring(it.title or it.name or '?'),
    'name: ' .. tostring(it.name or '?'),
  }
  if it.category and it.category ~= '' then lines[#lines + 1] = 'category: ' .. it.category end
  if it.hint and it.hint ~= '' then
    lines[#lines + 1] = ''
    lines[#lines + 1] = it.hint
  end
  return lines
end

--- Pick one of `M.catalog_items`'s entries; `cb(name)`.
function M.pick_catalog(items, title, cb)
  local choices = M.catalog_items(items)
  pick.select(choices, {
    prompt = title,
    format_item = function(it) return it.label end,
    preview = M.catalog_preview,
    preview_title = 'Function',
  }, function(picked)
    if picked then cb(picked.name) end
  end)
end

return M
