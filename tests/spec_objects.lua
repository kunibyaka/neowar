-- Object tools: :Wc3ObjectDiff (obj_values changed fields) and
-- :Wc3ObjectFind (obj_find query parsing, picker and opening).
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
  if want == nil then return cb(nil) end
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
local objbrowser = require('neowar.objbrowser')
local objtools = require('neowar.objtools')

local function finish()
  if failures > 0 then
    io.write(('spec_objects: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_objects: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n')
util.write_file(dir .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))

-- Query parsing.
local q1 = objtools._parse_query('HP > 1000')
check(q1.field == 'HP' and q1.op == '>' and q1.value == '1000', 'parse: HP > 1000')
local q2 = objtools._parse_query('uhpm>=500')
check(q2.field == 'uhpm' and q2.op == '>=' and q2.value == '500', 'parse: uhpm>=500')
local q3 = objtools._parse_query('Footman')
check(q3.name == 'Footman' and q3.field == nil, 'parse: plain name')
local q4 = objtools._parse_query('name contains Footman')
check(q4.name == 'Footman' and q4.field == nil, 'parse: name contains')
local q5 = objtools._parse_query('Cool contains Fire')
check(q5.field == 'Cool' and q5.op == 'contains' and q5.value == 'Fire',
  'parse: field contains value')

-- Stub obj_values / obj_find.
local orig_call = agent.call_tool
local calls, responses = {}, {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  if #responses > 0 then return cb(table.remove(responses, 1), nil) end
  cb({}, nil)
end
local function respond(v) responses[#responses + 1] = v end

-- :Wc3ObjectDiff shows only changed fields, current vs standard.
calls, responses = {}, {}
respond({
  id = 'h000', base = 'hfoo', name = 'My Footman', levels = 1,
  fields = {
    { field = 'uhpm', name = 'Hit Points', type = 'integer', category = 'Stats',
      value = '2000', default = '420', changed = true },
    { field = 'uabi', name = 'Abilities', type = 'string', category = 'Abilities',
      value = 'A000', default = '', changed = true },
  },
})
objtools.diff({ 'h000', 'unit' })
check(calls[1] and calls[1].name == 'obj_values' and calls[1].args.kind == 'unit'
  and calls[1].args.object == 'h000' and calls[1].args.project == manifest_path
  and calls[1].args.changed == true,
  'object diff: calls obj_values with changed=true and project')
local float_text = ''
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if vim.api.nvim_win_get_config(win).relative ~= '' then
    local b = vim.api.nvim_win_get_buf(win)
    float_text = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
  end
end
check(float_text:find('Object h000 (unit)', 1, true) ~= nil
  and float_text:find('base:   hfoo', 1, true) ~= nil
  and float_text:find('Hit Points [uhpm]', 1, true) ~= nil
  and float_text:find('now:      2000', 1, true) ~= nil
  and float_text:find('standard: 420', 1, true) ~= nil
  and float_text:find('Abilities', 1, true) ~= nil,
  'object diff: float shows base, changed fields, now and standard values')
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end
end

-- No changed fields.
calls, responses = {}, {}
respond({ id = 'hfoo', base = 'hfoo', name = 'Footman', levels = 1, fields = {} })
objtools.diff({ 'unit', 'hfoo' })
local float2 = ''
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if vim.api.nvim_win_get_config(win).relative ~= '' then
    local b = vim.api.nvim_win_get_buf(win)
    float2 = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
    pcall(vim.api.nvim_win_close, win, true)
  end
end
check(calls[1].args.kind == 'unit' and float2:find('No changed fields', 1, true) ~= nil,
  'object diff: standard object reports no changed fields')

-- Kind inferred from the current object file's extension.
local objfile = dir .. '/war3map.w3u'
util.write_file(objfile, '')
vim.cmd.edit(vim.fn.fnameescape(objfile))
calls, responses = {}, {}
respond({ id = 'h000', base = 'hfoo', name = 'X', fields = {} })
objtools.diff({ 'h000' })
check(calls[1] and calls[1].args.kind == 'unit',
  'object diff: infers kind from .w3u buffer')
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end
end
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))

-- :Wc3ObjectFind sends the parsed condition and opens a map object.
calls, responses, select_log, select_queue, notifications = {}, {}, {}, {}, {}
respond({
  total = 2,
  objects = {
    { id = 'h000', name = 'My Footman', base = 'hfoo', value = '2000' },
    { id = 'h001', name = 'Other' },
  },
})
local opened_entry = nil
local orig_find_entry = objbrowser.find_project_entry
local orig_open_entry = objbrowser.open_entry
objbrowser.find_project_entry = function(mp, id)
  _ = mp
  return { code = id, file = objfile, line = 1 }
end
objbrowser.open_entry = function(e) opened_entry = e end
select_queue = { 'h000' }
objtools.find({ 'unit', 'HP', '>', '1000' })
check(calls[1] and calls[1].name == 'obj_find'
  and calls[1].args.kind == 'unit' and calls[1].args.project == manifest_path
  and calls[1].args.field == 'HP' and calls[1].args.op == '>' and calls[1].args.value == '1000'
  and calls[1].args.limit == 500,
  'object find: sends kind, project, field/op/value')
local fitems = select_log[1] and select_log[1].items or {}
local fopts = select_log[1] and select_log[1].opts or {}
check(#fitems == 2 and fopts.format_item(fitems[1]):find('h000', 1, true) ~= nil
  and fopts.format_item(fitems[1]):find('My Footman', 1, true) ~= nil
  and fopts.format_item(fitems[1]):find('2000', 1, true) ~= nil,
  'object find: picker lists id, name and field value')
check(opened_entry and opened_entry.code == 'h000', 'object find: Enter opens the map object')

-- Name query and standard-only object notice.
calls, responses, select_log, select_queue, notifications = {}, {}, {}, {}, {}
respond({ total = 1, objects = { { id = 'hfoo', name = 'Footman' } } })
objbrowser.find_project_entry = function() return nil end
select_queue = { 'hfoo' }
objtools.find({ 'unit', 'Footman' })
check(calls[1] and calls[1].args.name == 'Footman' and calls[1].args.field == nil,
  'object find: plain query searches by name')
check(notified('standard game object'), 'object find: standard object has no map section notice')

-- No matches.
calls, responses, select_log, notifications = {}, {}, {}, {}
respond({ total = 0, objects = {} })
objtools.find({ 'unit', 'NoSuchThing' })
check(notified('no unit objects match'), 'object find: no matches reported')
check(#select_log == 0, 'object find: no picker when empty')

objbrowser.find_project_entry = orig_find_entry
objbrowser.open_entry = orig_open_entry
agent.call_tool = orig_call
vim.fn.delete(dir, 'rf')
finish()
