-- :Wc3TriggerFunctions, :Wc3TriggerTypes and :Wc3Natives: catalog pickers,
-- previews, tool arguments and insertion at the cursor.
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
    if type(it) == 'table' then return tostring(it.label or it.name or '') end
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
local catalog = require('neowar.catalog')

local function finish()
  if failures > 0 then
    io.write(('spec_catalog: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_catalog: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n\n[map]\nroot=root\n')
local a_path = dir .. '/src/a.j'
util.write_file(a_path, 'function x takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(a_path))

local calls = {}
local function respond(fn)
  agent.call_tool = function(name, args, opts, cb)
    calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
    local res, err = fn(name, args)
    cb(res, err)
  end
end

-- Trigger functions: summary -> details -> insert ready line as new line.
calls, select_log, select_queue, notifications = {}, {}, { 'DisplayTextToForce' }, {}
respond(function(name, args)
  if name ~= 'trg_functions' then return nil, 'unexpected ' .. name end
  if args.name then
    return { {
      name = 'DisplayTextToForce', kind = 'action', title = 'Display Text to Force',
      category = 'Game - Text', hint = 'Shows text to players.',
      line = 'action=DisplayTextToForce(GetPlayersAll(), "text")',
    } }
  end
  return {
    total = 3,
    functions = {
      { name = 'DisplayTextToForce', kind = 'action', title = 'Display Text to Force', category = 'Game - Text' },
      { name = 'DisplayTextToPlayer', kind = 'action', title = 'Display Text to Player', category = 'Game - Text' },
    },
  }
end)
vim.api.nvim_buf_set_lines(0, 0, -1, false, {
  'function x takes nothing returns nothing', 'endfunction',
})
vim.api.nvim_win_set_cursor(0, { 1, 0 })
select_queue = { 'DisplayTextToForce' }
catalog.trigger_functions({ '--kind=action', 'display', 'text' })
check(#calls == 2 and calls[1].name == 'trg_functions'
  and calls[1].args.kind == 'action' and calls[1].args.query == 'display text'
  and calls[1].args.limit == 500 and calls[1].args.project == manifest_path,
  'trigger functions: calls trg_functions with kind, query, limit and project')
local flog = select_log[1]
local fitems = flog and flog.items or {}
local fopts = flog and flog.opts or {}
check(#fitems == 2 and fopts.format_item(fitems[1]):find('act', 1, true) ~= nil
  and fopts.format_item(fitems[1]):find('DisplayTextToForce', 1, true) ~= nil
  and fopts.format_item(fitems[1]):find('Game - Text', 1, true) ~= nil,
  'trigger functions: label shows kind, name, title and category')
local fpv = table.concat(fopts.preview(fitems[1]), '\n')
check(fpv:find('Display Text to Force', 1, true) ~= nil
  and fpv:find('insert the ready line', 1, true) ~= nil,
  'trigger functions: preview describes the function and insertion')
check(calls[2].args.name == 'DisplayTextToForce' and calls[2].args.kind == 'action'
  and calls[2].args.project == manifest_path,
  'trigger functions: Enter asks trg_functions for the full detail by name')
local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local pos = vim.api.nvim_win_get_cursor(0)
check(lines[2] == 'action=DisplayTextToForce(GetPlayersAll(), "text")' and pos[1] == 2,
  'trigger functions: ready line inserted below the cursor')
check(notified('Shows text to players.'), 'trigger functions: inserted message includes the hint')

-- Trigger types: exact type argument opens presets with the remaining query.
local function type_responses(name, args)
  if name ~= 'trg_types' then return nil, 'unexpected ' .. name end
  if args.type == nil then
    return {
      { type = 'player', name = 'Player', base = '', value = false, variable = true, presets = 2 },
      { type = 'unitcode', name = 'Unit Code', base = '', value = true, variable = false, presets = 1 },
    }
  elseif args.type == 'player' then
    return {
      type = 'player', name = 'Player', base = '', value = false, total = 2,
      presets = {
        { preset = 'Player00', display = 'Player 1 (Red)', script = 'Player(0)' },
        { preset = 'Player01', display = 'Player 2 (Blue)', script = 'Player(1)' },
      },
    }
  else
    return {
      type = args.type, name = 'Unit Code', base = '', value = true, total = 1,
      presets = { { preset = 'hfoo', display = 'Footman', script = "'hfoo'" } },
    }
  end
end
calls, select_log, select_queue, notifications = {}, {}, { 'Player01' }, {}
respond(type_responses)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'call SetPlayer(x, ' })
vim.api.nvim_win_set_cursor(0, { 1, 18 })
catalog.trigger_types({ 'player', 'Player 2' })
check(#calls == 2 and calls[1].args.project == manifest_path
  and calls[2].args.type == 'player' and calls[2].args.query == 'Player 2'
  and calls[2].args.limit == 500 and calls[2].args.project == manifest_path,
  'trigger types: exact first token selects type and forwards preset query')
local plog = select_log[1]
local pitems = plog and plog.items or {}
local popts = plog and plog.opts or {}
check(#pitems == 2 and popts.format_item(pitems[2]):find('Player01', 1, true) ~= nil
  and popts.format_item(pitems[2]):find('Player 2 (Blue)', 1, true) ~= nil,
  'trigger types: preset label shows code and display')
local ppv = table.concat(popts.preview(pitems[2]), '\n')
check(ppv:find('Player(1)', 1, true) ~= nil and ppv:find('type:    player', 1, true) ~= nil
  and ppv:find('insert the preset code', 1, true) ~= nil,
  'trigger types: preset preview shows generated script')
check(table.concat(vim.api.nvim_buf_get_lines(0, 0, 1, false)):find('Player01', 1, true) ~= nil,
  'trigger types: Enter inserts the preset code at the cursor')

-- Type picker fallback and filtering; selecting a type opens its presets.
calls, select_log, select_queue = {}, {}, { 'unitcode' }
respond(type_responses)
catalog.trigger_types({ 'unit' })
check(#calls == 2 and calls[1].args.project == manifest_path and calls[2].args.type == 'unitcode'
  and calls[2].args.query == '',
  'trigger types: type query filters types; choosing one opens its presets')
local tlog = select_log[1]
local titems = tlog and tlog.items or {}
local topts = tlog and tlog.opts or {}
check(#titems == 1 and titems[1].type == 'unitcode'
  and topts.format_item(titems[1]):find('1 presets', 1, true) ~= nil
  and table.concat(topts.preview(titems[1]), '\n'):find('pick a preset', 1, true) ~= nil,
  'trigger types: type picker label and preview')
-- And a type selection with no further choose must not fail.
select_queue = { false }
catalog.trigger_types({ '--type=player', 'zz' })
check(calls[#calls].args.type == 'player' and calls[#calls].args.query == 'zz',
  'trigger types: --type= opens presets with query')

-- Natives: list, preview, insertion and flags.
calls, select_log, select_queue, notifications = {}, {}, { 'KillUnit' }, {}
respond(function(name, args)
  if name ~= 'jass_natives' then return nil, 'unexpected ' .. name end
  return {
    total = 2,
    items = {
      { name = 'KillUnit', kind = 'native', script = 'common.j', line = 123,
        declaration = 'native KillUnit takes unit whichUnit returns nothing',
        comment = 'Kills a unit at once.' },
      { name = 'CreateUnit', kind = 'native', script = 'common.j', line = 45,
        declaration = 'native CreateUnit takes player id, integer unitid, real x, real y, real face returns unit' },
    },
  }
end)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'call ' })
vim.api.nvim_win_set_cursor(0, { 1, 5 })
catalog.natives({ 'kill' })
check(#calls == 1 and calls[1].name == 'jass_natives' and calls[1].args.path == a_path
  and calls[1].args.name == 'kill' and calls[1].args.limit == 500,
  'natives: calls jass_natives with current project path, name and limit')
local nlog = select_log[1]
local nitems = nlog and nlog.items or {}
local nopts = nlog and nlog.opts or {}
check(#nitems == 2 and nopts.format_item(nitems[1]):find('native', 1, true) ~= nil
  and nopts.format_item(nitems[1]):find('KillUnit', 1, true) ~= nil
  and nopts.format_item(nitems[1]):find('common.j:123', 1, true) ~= nil,
  'natives: label shows kind, name, script and line')
local npv = table.concat(nopts.preview(nitems[1]), '\n')
check(npv:find('native KillUnit takes unit whichUnit returns nothing', 1, true) ~= nil
  and npv:find('Kills a unit at once.', 1, true) ~= nil
  and npv:find('insert the name', 1, true) ~= nil,
  'natives: preview shows declaration and comment')
local nline = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
check(nline == 'call KillUnit', 'natives: Enter inserts the name at the cursor (got ' .. vim.inspect(nline) .. ')')

calls, select_log, select_queue = {}, {}, { false }
respond(function(name, args)
  if name ~= 'jass_natives' then return nil, 'unexpected ' .. name end
  return { total = 0, items = {} }
end)
catalog.natives({ '--kind=function', '--script=Blizzard.j', '--limit=10', 'foo' })
check(calls[1].args.kind == 'function' and calls[1].args.script == 'Blizzard.j'
  and calls[1].args.limit == 10 and calls[1].args.name == 'foo',
  'natives: kind, script and limit flags forwarded')
check(notified('no JASS declarations'), 'natives: empty result reported')

vim.fn.delete(dir, 'rf')
finish()
