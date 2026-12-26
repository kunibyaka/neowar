-- :Wc3Units and :Wc3Doodads: placed things pickers (doo_list) and
-- opening war3mapUnits.doo / war3map.doo at the picked section.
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

local bin = assert(os.getenv('NEOWAR_TEST_BIN'), 'NEOWAR_TEST_BIN not set')
local notifications = {}
local select_log, select_queue = {}, {}
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end
local function notified(pat)
  for _, m in ipairs(notifications) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end
vim.ui.select = function(items, opts, cb)
  select_log[#select_log + 1] = { items = items, opts = opts }
  local want = table.remove(select_queue, 1)
  if want == nil or want == false then return cb(nil) end
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or it.id or '') end
    return tostring(it)
  end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local agent = require('neowar.agent')
local placement = require('neowar.placement')
local maptarget = require('neowar.maptarget')

local function finish()
  if failures > 0 then
    io.write(('spec_placement: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_placement: OK\n')
  io.flush()
  os.exit(0)
end

local function call_tool(name, args)
  local res, err = nil, nil
  agent.call_tool(name, args, {}, function(r, e)
    res, err = r, e
  end)
  vim.wait(15000, function() return res ~= nil or err ~= nil end, 10, false)
  assert(not err, 'tool ' .. name .. ': ' .. tostring(err))
  return res
end

-- Fixture project with a new map and two units/two doodads.
local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n\n[map]\nroot=root\n')
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\nendfunction\n')
call_tool('map_new', { project = dir })
local units_path = dir .. '/root/war3mapUnits.doo'
local doo_path = dir .. '/root/war3map.doo'
call_tool('doo_new', {
  path = units_path,
  text = '[unit]\nid=hfoo\nx=10\ny=20\nplayer=0\nhp=500\nnumber=7\n',
})
call_tool('doo_new', {
  path = doo_path,
  text = '[doodad]\nid=LTlt\nx=5\ny=6\nflags=2\nlife=100\nnumber=3\n',
})
call_tool('doo_new', {
  path = doo_path,
  text = '[doodad]\nid=LTlt\nx=55\ny=66\nflags=5\nlife=250\nnumber=4\n',
})
vim.cmd.edit(vim.fn.fnameescape(main_path))

-- Record tool calls while delegating to the real CLI.
local orig_call = agent.call_tool
local calls = {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  return orig_call(name, args, opts, cb)
end
local function wait_select(n)
  return vim.wait(15000, function() return #select_log >= (n or 1) end, 10, false)
end

-- Units list: target path, project, labels, preview and filters.
select_log, select_queue, notifications, calls = {}, { false }, {}, {}
placement.units({})
check(wait_select(1), 'units: tool answered and picker opened')
check(calls[1] and calls[1].name == 'doo_list'
  and calls[1].args.path == units_path
  and calls[1].args.project == manifest_path
  and calls[1].args.limit == 5000 and calls[1].args.offset == 0,
  'units: calls doo_list with map root path, project and paging')
local items = select_log[1] and select_log[1].items or {}
local opts = select_log[1] and select_log[1].opts or {}
check(#items == 2, 'units: lists the start location and the placed footman (' .. #items .. ')')
local foo = nil
for _, it in ipairs(items) do
  if it.id == 'hfoo' then foo = it end
end
local label = foo and opts.format_item(foo) or ''
check(foo and foo.index == 1 and label:find('#1', 1, true) ~= nil
  and label:find('hfoo', 1, true) ~= nil and label:find('Player 1', 1, true) ~= nil,
  'units: label has index, id and owner: ' .. label)
local pv = foo and table.concat(opts.preview(foo), '\n') or ''
check(pv:find('hit pts:  500', 1, true) ~= nil
  and pv:find('number:   7', 1, true) ~= nil
  and pv:find('Enter: open war3mapUnits.doo', 1, true) ~= nil,
  'units: preview shows hp, number and jump hint')

-- Tool filters (--id, --player, --rect) are forwarded.
select_log, select_queue, calls = {}, { false }, {}
placement.units({ '--id=hfoo', '--player=0', '--rect=-100,-100,100,100', '--limit=20', '--offset=0' })
check(wait_select(1), 'units: filtered picker opened')
check(calls[1] and calls[1].args.id and calls[1].args.id[1] == 'hfoo'
  and calls[1].args.player == 0 and calls[1].args.left == -100
  and calls[1].args.top == 100 and calls[1].args.limit == 20,
  'units: options map to doo_list args')
local fitems = select_log[1] and select_log[1].items or {}
check(#fitems == 1 and fitems[1].id == 'hfoo', 'units: --id filter narrows picker')

-- Local query filters by name/id/number.
select_log, select_queue, calls = {}, { false }, {}
placement.units({ 'hfoo' })
check(wait_select(1), 'units: query picker opened')
local qitems = select_log[1] and select_log[1].items or {}
check(#qitems == 1 and qitems[1].id == 'hfoo', 'units: query filters locally')

-- Enter jumps to the unit's section in the decoded war3mapUnits.doo.
select_log, select_queue, notifications = {}, { '#1' }, {}
placement.units({})
check(wait_select(1), 'units: jump picker opened')
local uname = vim.api.nvim_buf_get_name(0)
local ulines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local upos = vim.api.nvim_win_get_cursor(0)
local unit_sections = 0
for i = 1, upos[1] do
  if ulines[i] and ulines[i]:match('^%s*%[unit%]%s*$') then unit_sections = unit_sections + 1 end
end
check(uname:sub(1, 9) == 'wc3obj://' and uname:find('war3mapUnits.doo', 1, true) ~= nil
  and vim.bo.filetype == 'wc3-units',
  'units: Enter opens war3mapUnits.doo text buffer (got ' .. uname .. ', ft ' .. vim.bo.filetype .. ')')
check(ulines[upos[1]] == '[unit]' and unit_sections == 2,
  ('units: cursor lands on the second [unit] section (line %d, sections %d): %s')
    :format(upos[1], unit_sections, tostring(ulines[upos[1]])))

-- Doodads list, preview flags and jump to the second [doodad].
select_log, select_queue, notifications, calls = {}, { false }, {}, {}
placement.doodads({})
check(wait_select(1), 'doodads: picker opened')
check(calls[1] and calls[1].name == 'doo_list' and calls[1].args.path == doo_path
  and calls[1].args.project == manifest_path,
  'doodads: calls doo_list on war3map.doo with project')
local ditems = select_log[1] and select_log[1].items or {}
local dopts = select_log[1] and select_log[1].opts or {}
local second = ditems[2]
local dl = second and dopts.format_item(second) or ''
check(#ditems == 2 and second and second.index == 1 and dl:find('#1', 1, true) ~= nil
  and dl:find('LTlt', 1, true) ~= nil,
  'doodads: lists both with index/id labels: ' .. dl)
local dpv = second and table.concat(dopts.preview(second), '\n') or ''
check(dpv:find('life:     250', 1, true) ~= nil
  and dpv:find('visible non-solid, z is height', 1, true) ~= nil
  and dpv:find('Enter: open war3map.doo', 1, true) ~= nil,
  'doodads: preview shows flags and life')

select_log, select_queue, notifications = {}, { '#1' }, {}
placement.doodads({})
check(wait_select(1), 'doodads: jump picker opened')
local dname = vim.api.nvim_buf_get_name(0)
local dlines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local dpos = vim.api.nvim_win_get_cursor(0)
local doodad_sections = 0
for i = 1, dpos[1] do
  if dlines[i] and dlines[i]:match('^%s*%[doodad%]%s*$') then doodad_sections = doodad_sections + 1 end
end
check(dname:sub(1, 9) == 'wc3obj://' and dname:find('war3map.doo', 1, true) ~= nil
  and vim.bo.filetype == 'doo',
  'doodads: Enter opens war3map.doo text buffer (got ' .. dname .. ', ft ' .. vim.bo.filetype .. ')')
check(dlines[dpos[1]] == '[doodad]' and doodad_sections == 2,
  ('doodads: cursor lands on the second [doodad] section (line %d, sections %d)')
    :format(dpos[1], doodad_sections))

-- No matches / missing target notices.
select_log, select_queue, notifications = {}, { false }, {}
placement.units({ '--id=zzzz' })
check(vim.wait(10000, function() return notified('no units match the filters') end, 10, false)
  and #select_log == 0,
  'units: empty tool answer reports no matches without opening a picker')

-- Explicit archive target resolution (pure).
local fake_map = dir .. '/map.w3x'
util.write_file(fake_map, '')
local at = maptarget.resolve('war3map.w3r', fake_map)
check(at and at.archive == fake_map and at.member == 'war3map.w3r',
  'maptarget: explicit .w3x resolves to archive target')
check(maptarget.find_section({ '[w3r]', '[A]', 'index=0', '[A]', 'index=1' }, 'A', 2) == 4
  and maptarget.find_section_named({ '[w3r]', ' [Spawn] ', 'index=0' }, 'Spawn') == 2,
  'maptarget: section lookups by ordinal and exact name')

agent.call_tool = orig_call
vim.fn.delete(dir, 'rf')
finish()
