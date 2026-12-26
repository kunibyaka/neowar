-- Custom only / Changed only switches in pickers, parameter choices and
-- previews. Env: NEOWAR_TEST_BIN, NEOWAR_FIXTURE (from run.sh).
local failures = 0
local function check(cond, msg)
  if not cond then
    failures = failures + 1
    io.write('FAIL: ' .. msg .. '\n')
  else
    io.write('ok: ' .. msg .. '\n')
  end
  io.flush()
end

local fixture = assert(os.getenv('NEOWAR_FIXTURE'), 'NEOWAR_FIXTURE not set')
local bin = assert(os.getenv('NEOWAR_TEST_BIN'), 'NEOWAR_TEST_BIN not set')
require('neowar').setup({ bin = bin, lazy = false, warraft_url = false })
local pick = require('neowar.pick')
local choices = require('neowar.choices')

local function finish()
  if failures > 0 then
    io.write(('spec_filters: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_filters: OK\n')
  io.flush()
  os.exit(0)
end

-- Stubbed vim.ui.select: records each call and returns the queued match.
local queue = nil
local calls = nil
local orig_select = vim.ui.select
vim.ui.select = function(items, opts, cb)
  calls = calls or {}
  calls[#calls + 1] = { items = items, opts = opts }
  local want = table.remove(queue, 1)
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or '') end
    return tostring(it)
  end
  if want == nil then return cb(nil) end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end

local function labels(items, opts)
  local out = {}
  for i, it in ipairs(items) do
    out[i] = opts and opts.format_item and opts.format_item(it) or it.label or tostring(it)
  end
  return out
end

-- 1. Custom only: toggle row with count; after toggling only customs show.
local items = {
  { label = 'Custom one', custom = true },
  { label = 'Custom two', custom = true },
  { label = 'Changed one', changed = true },
  { label = 'Standard one' },
}
local only_custom = {
  { id = 'custom', label = 'Custom only', more = "The map's own",
    test = function(it) return it.custom == true end },
}
local chosen = 'unset'
queue = { 'Custom only', 'Custom two' }
calls = {}
pick.select(items, {
  prompt = 'Filter test',
  format_item = function(it) return it.label end,
  only = only_custom,
  preview = function(it) return { 'item ' .. it.label } end,
}, function(v) chosen = v end)
check(type(chosen) == 'table' and chosen.label == 'Custom two',
  'only: picked item after toggling Custom only')
check(#calls == 2, 'only: picker reopened after the toggle')
local first_labels = labels(calls[1].items, calls[1].opts)
check(first_labels[1] == '[ ] Custom only (2)', 'only: off switch shows its count')
check(#calls[1].items == 5, 'only: off switch shows all four items')
local second_labels = labels(calls[2].items, calls[2].opts)
check(second_labels[1] == '[x] Custom only (2)', 'only: on switch shows checked')
check(#calls[2].items == 3 and second_labels[2] == 'Custom one'
  and second_labels[3] == 'Custom two', 'only: on switch shows only custom items')
local toggle_preview = calls[1].opts.preview(calls[1].items[1])
check(type(toggle_preview) == 'table'
  and tostring(toggle_preview[1]):find('Custom only', 1, true) ~= nil,
  'only: switch preview explains the filter')

-- 2. Custom only + Changed only: on together they show either.
local both_only = {
  { id = 'custom', label = 'Custom only', more = "The map's own",
    test = function(it) return it.custom == true end },
  { id = 'changed', label = 'Changed only', more = "The game's changed",
    test = function(it) return it.changed == true end },
}
local both_items = {
  { label = 'A custom', custom = true },
  { label = 'B changed', changed = true },
  { label = 'C standard' },
}
queue = { 'Custom only', 'Changed only', 'B changed' }
calls = {}
chosen = 'unset'
pick.select(both_items, {
  prompt = 'Both test', only = both_only,
  format_item = function(it) return it.label end,
}, function(v) chosen = v end)
check(type(chosen) == 'table' and chosen.label == 'B changed', 'only: either state picked')
local third = labels(calls[3].items, calls[3].opts)
check(#calls[3].items == 4, 'only: both switches show two toggles plus two items')
check(third[3] == 'A custom' and third[4] == 'B changed',
  'only: both on shows custom and changed, not standard')

-- 3. No item passes the switch: no toggle row at all.
queue = { 'Plain' }
calls = {}
local plain = { { label = 'Plain' }, { label = 'Other' } }
chosen = 'unset'
pick.select(plain, {
  prompt = 'No custom', only = only_custom,
  format_item = function(it) return it.label end,
}, function(v) chosen = v end)
check(type(chosen) == 'table' and chosen.label == 'Plain',
  'only: without matching items the switch is not added')
check(#calls == 1 and #calls[1].items == 2, 'only: no toggle row when count is zero')

-- 4. Parameter choice of an object: objects get Custom only; previews on.
local set_kind, set_value = nil, nil
local c = {
  type = 'unitcode', type_name = 'Unit Code',
  current = { kind = 'value', value = '' },
  presets = {}, variables = {}, calls = {},
  value = true,
  objects = { { 'h000', 'Mine', true }, { 'hfoo', 'Footman' } },
}
queue = { 'Value (object)', 'Custom only', 'Mine [h000]' }
calls = {}
choices.pick_parameter(c, function(kind, value)
  set_kind, set_value = kind, value
end)
check(set_kind == 'value' and set_value == 'h000',
  'choices: object picked through Custom only')
check(#calls == 3, 'choices: category -> objects -> toggled objects')
local obj_rows = labels(calls[2].items, calls[2].opts)
check(obj_rows[1] == '[ ] Custom only (1)', 'choices: custom count in switch')
check(obj_rows[2] == 'Mine [h000]' and obj_rows[3] == 'Footman [hfoo]',
  'choices: map and game objects listed')
local obj_preview = calls[2].opts.preview(calls[2].items[2])
check(table.concat(obj_preview, '\n'):find("the map's own", 1, true) ~= nil,
  'choices: object preview says custom')
local game_preview = calls[2].opts.preview(calls[2].items[3])
check(table.concat(game_preview, '\n'):find("the game's", 1, true) ~= nil,
  'choices: object preview says game')

-- 5. Catalog previews (trigger / AI function lists).
local cat_items = choices.catalog_items({
  { 'TriggerRegisterTimerEvent', 'Timer Event', 'Events', 'Every X seconds', 1 },
  { 'SetHeroLevel', 'Set Hero Level', '', 'Sets a hero level', 1 },
})
check(#cat_items == 2 and cat_items[1].label == 'Events - Timer Event  — Every X seconds',
  'catalog: label with category and hint')
local pv = table.concat(choices.catalog_preview(cat_items[1]), '\n')
check(pv:find('Timer Event', 1, true) ~= nil
  and pv:find('TriggerRegisterTimerEvent', 1, true) ~= nil
  and pv:find('Events', 1, true) ~= nil
  and pv:find('Every X seconds', 1, true) ~= nil,
  'catalog: preview has title, name, category and hint')

vim.ui.select = orig_select
finish()
