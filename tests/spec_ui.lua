-- Project Settings editor, trigger search and the :Wc3Pick command palette.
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
local input_queue = {}
local last_input_opts = nil
local select_log = {}
local select_queue = {}
local function install_select()
  vim.ui.select = function(items, opts, cb)
    select_log[#select_log + 1] = { items = items, opts = opts }
    local want = table.remove(select_queue, 1)
    if want == nil then return cb(nil) end
    local function label(it)
      if opts and opts.format_item then return tostring(opts.format_item(it)) end
      if type(it) == 'table' then return tostring(it.label or '') end
      return tostring(it)
    end
    for _, it in ipairs(items) do
      local s = label(it)
      if s == want or s:find(want, 1, true) then return cb(it) end
    end
    cb(nil)
  end
end
install_select()
vim.ui.input = function(opts, cb)
  last_input_opts = opts
  local v = table.remove(input_queue, 1)
  if v == nil then v = opts.default end
  cb(v)
end
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end
local function notified(pat)
  for _, m in ipairs(notifications) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local settings = require('neowar.settings')
local agent = require('neowar.agent')
local trigger_search = require('neowar.trigger_search')
local picker = require('neowar.picker')

local function finish()
  if failures > 0 then
    io.write(('spec_ui: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_ui: OK\n')
  io.flush()
  os.exit(0)
end

-- manifest.in_force: a local section replaces the main one whole.
local main = '[project]\ngame=/old\n\n[code]\nsources=src\n'
local local_text = '[project]\ngame=/new\ngame=ujapi\n'
local forced = manifest.in_force(main, local_text)
check(forced:find('game=/old', 1, true) == nil and forced:find('game=/new', 1, true) ~= nil
  and forced:find('sources=src', 1, true) ~= nil,
  'in_force: local section replaces the main one, other sections stay')

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src/sub', 'p')
local manifest_path = dir .. '/wc3.bni'
local manifest_text = '[code]\nsources=src\n\n[build]\nscript=as\ncompatible=0\n\n'
  .. '[test]\nujapi=0\nspeed=1\nplayer1=user,human\n'
util.write_file(manifest_path, manifest_text)
util.write_file(dir .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(manifest_path))

local schema = {
  { name = 'project', many = false, title = 'Game', help = 'game', keys = {
    { name = 'game', kind = 'folder', many = true, default = '', help = 'game folder' },
  } },
  { name = 'code', many = false, title = 'Code', help = 'code files', keys = {
    { name = 'sources', kind = 'mask', many = true, default = '', help = 'sources' },
  } },
  { name = 'build', many = true, title = 'Build', help = 'builds', keys = {
    { name = 'script', kind = 'choice', choices = { 'j', 'lua', 'as', 'jvm' }, many = false, default = 'j', help = 'script' },
    { name = 'out', kind = 'file', many = false, default = '', help = 'output map' },
    { name = 'compatible', kind = 'flag', many = false, default = '0', help = 'compatible' },
  } },
  { name = 'test', many = false, title = 'Test Map', help = 'test', keys = {
    { name = 'ujapi', kind = 'flag', many = false, default = '0', help = 'ujapi' },
    { name = 'speed', kind = 'number', many = false, default = '1', help = 'speed' },
    { name = 'player', kind = 'player', many = true, default = '', help = 'players' },
  } },
}

-- Pure rows/set_rows.
local rows = settings.rows(schema, manifest_text)
local function find_row(section, key)
  for _, r in ipairs(rows) do
    if r.section == section and r.key.name == key then return r end
  end
end
local speed_row = find_row('test', 'speed')
local player_row = find_row('test', 'player')
local sources_row = find_row('code', 'sources')
check(speed_row and speed_row.display[1] == '1' and speed_row.label:find('speed', 1, true) ~= nil,
  'settings.rows: reads speed=1')
check(player_row and player_row.raws[1] == 'player1=user,human',
  'settings.rows: player lines kept as playerN=...')
check(sources_row and sources_row.display[1] == 'src', 'settings.rows: reads sources')
local after_players = settings.set_rows(manifest_text, 'test', player_row.key,
  { 'player1=computer,orc', 'player2=user,human' }, 0)
local pv = manifest.get(after_players, 'test', 'player1')
local p2 = manifest.get(after_players, 'test', 'player2')
check(#pv == 1 and pv[1] == 'computer,orc' and #p2 == 1 and p2[1] == 'user,human',
  'set_rows: player lines replace the slots')
check(#manifest.get(after_players, 'test', 'speed') == 1,
  'set_rows: other test settings stay')

-- A second [build] section is addressed by its index.
local two_builds = '[build]\nscript=j\n\n[build]\nname=release\nscript=as\n'
local b_rows = settings.rows(schema, two_builds)
local b2 = nil
for _, r in ipairs(b_rows) do
  if r.section == 'build' and r.key.name == 'script' and r.index == 1 then b2 = r end
end
check(b2 and b2.place_label == '[build] #2' and b2.display[1] == 'as',
  'settings.rows: second [build] has index 1 and #2 label')
local after_b = settings.set_rows(two_builds, 'build', b2.key, { 'j' }, b2.index)
check(manifest.get(after_b, 'build', 'script', 0)[1] == 'j'
  and manifest.get(after_b, 'build', 'script', 1)[1] == 'j'
  and manifest.get(after_b, 'build', 'name', 1)[1] == 'release',
  'set_rows: writes the indexed [build] only')

-- Interactive editor with a stubbed wc3 settings + project_write.
local orig_settings_of = project.settings_of
local orig_call_tool = agent.call_tool
project.settings_of = function(root, text, cb)
  _ = root; _ = text
  cb({ sections = schema, test = { game = '/g', runner = 'wc3-run' } }, nil)
end
local tool_calls = {}
agent.call_tool = function(name, args, opts, cb)
  _ = opts
  tool_calls[#tool_calls + 1] = { name = name, args = vim.deepcopy(args) }
  if args.text and args.text:find('speed=bad', 1, true) then
    return cb(nil, '1: not a number')
  end
  if args.text and args.text:find('speed=5', 1, true) then
    return cb({ written = args.path, problems = {
      { file = 'wc3.bni', line = 3, level = 'warning', message = 'speed warning probe' },
    } }, nil)
  end
  cb({ written = args.path }, nil)
end

-- Toggle [test] ujapi from 0 to 1.
notifications, select_log = {}, {}
select_queue = { 'ujapi', '1' }
settings.open_manifest(manifest_path)
local mt = util.read_file(manifest_path) or ''
check(manifest.get(mt, 'test', 'ujapi')[1] == '1', 'settings editor: flag toggled to 1')
check(tool_calls[#tool_calls] and tool_calls[#tool_calls].name == 'project_write'
  and tool_calls[#tool_calls].args.path == manifest_path
  and tool_calls[#tool_calls].args.text:find('ujapi=1', 1, true) ~= nil,
  'settings editor: validated with project_write')

-- Invalid number: validation error reported and the file unchanged.
tool_calls, notifications = {}, {}
select_queue = { 'speed' }
input_queue = { 'bad' }
settings.open_manifest(manifest_path)
check(notified('not a number'), 'settings editor: validation error is reported')
check(manifest.get(util.read_file(manifest_path) or '', 'test', 'speed')[1] == '1',
  'settings editor: rejected value leaves the file alone')

-- Valid number: written.
tool_calls, select_queue = {}, { 'speed' }
input_queue = { '4' }
settings.open_manifest(manifest_path)
check(manifest.get(util.read_file(manifest_path) or '', 'test', 'speed')[1] == '4',
  'settings editor: number setting written')

-- Player slots edited as lines.
tool_calls, select_queue = {}, { 'player' }
input_queue = { 'player1=computer,orc; player2=user,human' }
settings.open_manifest(manifest_path)
mt = util.read_file(manifest_path) or ''
check(manifest.get(mt, 'test', 'player1')[1] == 'computer,orc'
  and manifest.get(mt, 'test', 'player2')[1] == 'user,human',
  'settings editor: player slots replaced')

-- Choice field: [build] script = lua.
tool_calls, select_queue = {}, { 'script', 'lua' }
settings.open_manifest(manifest_path)
check(manifest.get(util.read_file(manifest_path) or '', 'build', 'script')[1] == 'lua',
  'settings editor: choice field written')

-- Path fields receive input completion (dir for folder, file for file/mask).
tool_calls, notifications = {}, {}
select_queue = { 'project] game' }
input_queue = { '/games/wc3' }
settings.open_manifest(manifest_path)
check(last_input_opts and last_input_opts.completion == 'dir',
  'settings editor: folder field uses dir completion')
check(manifest.get(util.read_file(manifest_path) or '', 'project', 'game')[1] == '/games/wc3',
  'settings editor: folder field written')
select_queue = { ' out ' }
input_queue = { 'build/debug.w3x' }
settings.open_manifest(manifest_path)
check(last_input_opts and last_input_opts.completion == 'file',
  'settings editor: file field uses file completion')
check(manifest.get(util.read_file(manifest_path) or '', 'build', 'out')[1] == 'build/debug.w3x',
  'settings editor: file field written')

-- project_write warnings are shown after save.
notifications, select_queue = {}, { ' speed ' }
input_queue = { '5' }
settings.open_manifest(manifest_path)
check(notified('speed warning probe'), 'settings editor: project_write warning shown')
check(manifest.get(util.read_file(manifest_path) or '', 'test', 'speed')[1] == '5',
  'settings editor: value with warning still saved')

-- Add build, choose test build, clear test build, remove build.
notifications, select_queue = {}, { 'Add build…' }
input_queue = { 'debug' }
settings.open_manifest(manifest_path)
mt = util.read_file(manifest_path) or ''
local found_debug_build = false
for _, b in ipairs(manifest.builds_of(mt)) do if b.name == 'debug' then found_debug_build = true end end
check(found_debug_build, 'settings editor: Add build adds a named [build]')
select_queue = { 'Choose test build…', 'debug' }
settings.open_manifest(manifest_path)
check(manifest.get(util.read_file(manifest_path) or '', 'test', 'build')[1] == 'debug',
  'settings editor: Choose test build sets [test] build=')
select_queue = { 'Choose test build…', '(default build)' }
settings.open_manifest(manifest_path)
check(#manifest.get(util.read_file(manifest_path) or '', 'test', 'build') == 0,
  'settings editor: default test build clears [test] build=')
notifications, select_queue = {}, { 'Remove build…', 'debug' }
settings.open_manifest(manifest_path)
mt = util.read_file(manifest_path) or ''
local still_debug = false
for _, b in ipairs(manifest.builds_of(mt)) do if b.name == 'debug' then still_debug = true end end
check(not still_debug and notified('remove build debug'),
  'settings editor: Remove build removes the named [build]')

-- A section in wc3.local.bni is edited there, not in wc3.bni.
local local_path = dir .. '/wc3.local.bni'
util.write_file(local_path, '[test]\nspeed=9\n')
check(project.settings_text(manifest_path):find('speed=9', 1, true) ~= nil
  and project.settings_text(manifest_path):find('speed=4', 1, true) == nil,
  'settings_text: local section replaces the main [test]')
check(project.file_for(manifest_path, 'test') == local_path
  and project.file_for(manifest_path, 'build') == manifest_path,
  'file_for: [test] writes local, [build] writes wc3.bni')
tool_calls, select_queue = {}, { 'speed' }
input_queue = { '8' }
settings.open_manifest(manifest_path)
check(manifest.get(util.read_file(local_path) or '', 'test', 'speed')[1] == '8',
  'settings editor: local section edited in wc3.local.bni')
check(manifest.get(util.read_file(manifest_path) or '', 'test', 'speed')[1] == '5',
  'settings editor: wc3.bni [test] untouched when local has it')
vim.fn.delete(local_path)

-- Trigger search: parse, filter, picker and opening.
util.write_file(dir .. '/src/a.trg',
  '[trigger]\nname="Spawn Hero"\nevent=MapInitializationEvent()\naction=CreateUnit(Player(0), \'Hpal\', 0, 0, 270)\n')
util.write_file(dir .. '/src/sub/b.trg',
  '[trigger]\nname="Timer Tick"\nevent=TimerEvent()\n>action:0=DisplayTextToPlayer(Player(0), 0, 0, "tick")\n\n'
  .. '[variable]\nname="myVar"\ntype="integer"\ninitial="0"\n')
util.write_file(dir .. '/build/hidden.trg', '[trigger]\nname="Build Trigger"\n')
local t_entries, t_candidates = trigger_search.collect_sources(dir)
check(#t_candidates == 0, 'trigger search: no wtg tool candidates')
local names = {}
for _, e in ipairs(t_entries) do names[#names + 1] = e.kind .. ':' .. e.name end
table.sort(names)
check(#t_entries == 3, 'trigger search: found 3 entries (got ' .. #t_entries .. ')')
check(table.concat(names, '|') == 'trigger:Spawn Hero|trigger:Timer Tick|variable:myVar',
  'trigger search: triggers and variable parsed')
local spawn = trigger_search.filter(t_entries, 'spawn')
check(#spawn == 1 and spawn[1].name == 'Spawn Hero'
  and #spawn[1].events == 1 and spawn[1].events[1]:find('MapInitialization', 1, true) ~= nil,
  'trigger search: filter by name')
local by_action = trigger_search.filter(t_entries, 'displaytext')
check(#by_action == 1 and by_action[1].name == 'Timer Tick'
  and by_action[1].actions[1]:find('DisplayTextToPlayer', 1, true) ~= nil,
  'trigger search: filter by action')
local var_hit = trigger_search.filter(t_entries, 'myvar integer')
check(#var_hit == 1 and var_hit[1].kind == 'variable',
  'trigger search: filter by variable and type')
local pv_lines = trigger_search._preview_of(spawn[1])
check(table.concat(pv_lines, '\n'):find('Spawn Hero', 1, true) ~= nil
  and table.concat(pv_lines, '\n'):find('MapInitializationEvent', 1, true) ~= nil,
  'trigger search: preview shows the trigger lines')

-- Search picker selects and opens the trigger in the trigger view (stub).
local triggers = require('neowar.triggers')
local orig_triggers_open = triggers.open
local opened_triggers = {}
triggers.open = function(arg) opened_triggers[#opened_triggers + 1] = arg end
select_log = {}
select_queue = { 'Spawn Hero' }
trigger_search.search('spawn')
local last = select_log[#select_log]
local picked_label = last and last.opts and last.opts.format_item(last.items[1]) or ''
check(picked_label:find('Spawn Hero', 1, true) ~= nil, 'trigger search: picker shows matching trigger')
check(opened_triggers[1] and opened_triggers[1].path == dir .. '/src/a.trg'
  and opened_triggers[1].pick == 1, 'trigger search: opens the trigger view at its index')

-- A variable opens its .trg file at its line.
local var_entry = var_hit[1]
trigger_search._open_entry(var_entry)
local cur_name = vim.api.nvim_buf_get_name(0)
local cur_pos = vim.api.nvim_win_get_cursor(0)
check(cur_name == dir .. '/src/sub/b.trg' and cur_pos[1] == var_entry.line,
  'trigger search: variable opens its line in the .trg file')
triggers.open = orig_triggers_open

-- :Wc3Pick is a palette over all :Wc3* commands with descriptions.
local probe_ran = false
vim.api.nvim_create_user_command('Wc3PaletteProbe', function()
  probe_ran = true
end, { desc = 'probe command' })
local cmds = picker.commands()
local has_probe, has_pick, sorted = false, false, true
for i, it in ipairs(cmds) do
  if it.cmd == 'Wc3PaletteProbe' then has_probe = true end
  if it.cmd == 'Wc3Pick' then has_pick = true end
  if i > 1 and cmds[i - 1].cmd > it.cmd then sorted = false end
end
check(has_probe and not has_pick and sorted, 'Wc3Pick: lists all Wc3 commands but itself, sorted')
check(vim.fn.exists(':Wc3JassState') == 2 and vim.fn.exists(':Wc3GamePlay') == 2
  and vim.fn.exists(':Wc3TakeCodeOut') == 2 and vim.fn.exists(':Wc3TriggerSearch') == 2
  and vim.fn.exists(':Wc3TestLog') == 2 and vim.fn.exists(':Wc3ProjectSettings') == 2,
  'new commands are registered')
select_log = {}
select_queue = { 'Wc3PaletteProbe' }
picker.pick()
local plog = select_log[#select_log]
local pdesc = plog and plog.opts.format_item(plog.items[1]) or ''
check(plog ~= nil and plog.opts.format_item ~= nil, 'Wc3Pick: opens the picker')
local found_desc = false
for _, it in ipairs(plog and plog.items or {}) do
  if it.cmd == 'Wc3PaletteProbe' and plog.opts.format_item(it):find('probe command', 1, true) then
    found_desc = true
  end
end
check(found_desc, 'Wc3Pick: shows command descriptions')
check(probe_ran, 'Wc3Pick: Enter runs the picked command')
_ = pdesc
vim.api.nvim_del_user_command('Wc3PaletteProbe')

project.settings_of = orig_settings_of
agent.call_tool = orig_call_tool
vim.fn.delete(dir, 'rf')
finish()
