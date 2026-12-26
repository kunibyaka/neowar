-- Agent tools with a TUI: jass_state, game_play (+ .scenario filetype),
-- takeout (wct_extract); the CLI is stubbed for argument/flow checks.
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
local notified_levels = {}
vim.notify = function(msg, level)
  notifications[#notifications + 1] = tostring(msg)
  notified_levels[#notified_levels + 1] = level
end
local function notified(pat)
  for _, m in ipairs(notifications) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end
local select_log, select_queue = {}, {}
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
    if label(it) == want or label(it):find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end
local opened_uris = {}
vim.ui.open = function(uri) opened_uris[#opened_uris + 1] = uri end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local project = require('neowar.project')
local agent = require('neowar.agent')
local takeout = require('neowar.takeout')

local function finish()
  if failures > 0 then
    io.write(('spec_agent: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_agent: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/build', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=*.j\n')
util.write_file(dir .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))

-- Stub the wc3 CLI: record calls and return queued answers.
local orig_run = project.run_wc3
local calls, responses = {}, {}
project.run_wc3 = function(args, opts, cb)
  calls[#calls + 1] = { args = vim.deepcopy(args), opts = vim.deepcopy(opts or {}) }
  local r = table.remove(responses, 1) or { code = 0, out = '{}', err = '' }
  cb(r)
end
local function respond(code, out, err)
  responses[#responses + 1] = { code = code, out = out or '', err = err or '' }
end
local function input_of(call)
  local ok, v = pcall(vim.json.decode, call.opts.input or '')
  return ok and v or nil
end

-- .scenario filetype + commentstring.
local scenario = dir .. '/test.scenario'
util.write_file(scenario, '// a scenario\n3s shot start\n4s click 0.5 0.5\n')
vim.cmd.edit(vim.fn.fnameescape(scenario))
check(vim.bo.filetype == 'wc3-scenario', '.scenario is wc3-scenario')
check(vim.bo.commentstring == '// %s', '.scenario has a commentstring')

-- :Wc3NewScenario creates a template and never overwrites an existing file.
local created_sc = dir .. '/created.scenario'
agent.new_scenario(created_sc)
local created_text = util.read_file(created_sc) or ''
check(created_text:find('shot start', 1, true) ~= nil and vim.bo.filetype == 'wc3-scenario',
  'new_scenario: writes a .scenario template and opens it')
util.write_file(created_sc, '// keep me\n')
agent.new_scenario(created_sc)
check(util.read_file(created_sc) == '// keep me\n', 'new_scenario: does not overwrite')
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))

-- :Wc3JassState: build then jass_state, JSON in a split buffer.
calls, responses, notifications = {}, {}, {}
respond(0, '{"out":"' .. dir .. '/build/map.w3x","script":"war3map.j","errors":[]}')
respond(0, '{"objects":{"total":1,"items":[{"name":"gg_unit_Hpal_0001","calls":["CreateUnit"]}]},'
  .. '"world":{"total":0,"items":[]},"globals":{"total":1,"items":[["x","1"]]},'
  .. '"problems":["no game"],"pending":0}')
agent.jass_state('5')
check(calls[1] and calls[1].args[1] == 'tool' and calls[1].args[2] == 'project_build',
  'jass_state: runs wc3 tool project_build')
local binput = input_of(calls[1])
check(binput and binput.path == dir .. '/wc3.bni', 'jass_state: build gets the manifest path')
check(calls[2] and calls[2].args[1] == 'tool' and calls[2].args[2] == 'jass_state',
  'jass_state: runs wc3 tool jass_state')
local sinput = input_of(calls[2])
check(sinput and sinput.path == 'war3map.j' and sinput.archive == dir .. '/build/map.w3x'
  and sinput.project == dir and sinput.seconds == 5 and sinput.limit == 1000,
  'jass_state: passes path, archive, project, seconds and limit')
local state_buf = vim.fn.bufnr('wc3state://' .. dir)
check(state_buf ~= -1, 'jass_state: opens wc3state:// buffer')
check(state_buf ~= -1 and vim.bo[state_buf].filetype == 'json', 'jass_state: buffer is json')
local state_text = state_buf ~= -1 and table.concat(vim.api.nvim_buf_get_lines(state_buf, 0, -1, false), '\n') or ''
check(state_text:find('gg_unit_Hpal_0001', 1, true) ~= nil and state_text:find('"problems"', 1, true) ~= nil,
  'jass_state: pretty JSON has the state')
check(notified('Jass State (seconds=5): 1 problem(s)'), 'jass_state: reports problems')

-- Build errors are reported, jass_state is not called.
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))
calls, responses, notifications = {}, {}, {}
respond(0, '{"errors":["bad script"]}')
agent.jass_state()
check(#calls == 1 and notified('build failed: bad script'), 'jass_state: build errors reported')

-- jass_state arguments: players / chat / spells parsing and passing.
do
  local po, ppos, perr = agent._parse_jass_args({
    '2', 'players=0,1:computer', 'chat=1.5@0:hello;2@1:bye',
    'spells=1@Hpal:A000:2:targetX',
  })
  check(not perr and #ppos == 0 and po.seconds == 2, 'jass args: seconds parsed')
  check(po.players and po.players[1].id == 0 and po.players[2].id == 1
    and po.players[2].computer == true, 'jass args: players parsed')
  check(po.chat and #po.chat == 2 and po.chat[1].at == 1.5 and po.chat[1].player == 0
    and po.chat[1].text == 'hello' and po.chat[2].text == 'bye', 'jass args: chat parsed')
  check(po.spells and #po.spells == 1 and po.spells[1].unit == 'Hpal'
    and po.spells[1].ability == 'A000' and po.spells[1].level == 2
    and po.spells[1].target == 'targetX', 'jass args: spells parsed')
  local pjson, _, je = agent._parse_jass_args({ 'players=[0,{"id":2,"name":"AI","computer":true}]' })
  check(not je and pjson.players and pjson.players[2].name == 'AI', 'jass args: inline JSON players')
  local _, _, bad = agent._parse_jass_args({ 'chat=nope' })
  check(bad and bad:find('chat:', 1, true) ~= nil, 'jass args: bad chat reported')
  calls, responses, notifications = {}, {}, {}
  util.write_file(dir .. '/build/map.w3x', 'MAP-BYTES-1')
  respond(0, '{"out":"' .. dir .. '/build/map.w3x","script":"war3map.j","errors":[]}')
  respond(0, '{"objects":{"total":0,"items":[]},"world":{"total":0,"items":[]},'
    .. '"globals":{"total":0,"items":[]},"problems":[],"pending":0}')
  agent.jass_state({ '3', 'players=0,1:computer', 'chat=1.5@0:hello', 'spells=1@Hpal:A000:2' })
  local sin = input_of(calls[2])
  check(sin and sin.seconds == 3 and type(sin.players) == 'table' and sin.players[2].computer == true
    and type(sin.chat) == 'table' and sin.chat[1].text == 'hello'
    and type(sin.spells) == 'table' and sin.spells[1].ability == 'A000',
    'jass_state: players/chat/spells passed to the tool')
  local saved_state = dir .. '/.wc3/jass-state.json'
  check(vim.uv.fs_stat(saved_state) ~= nil
    and (util.read_file(saved_state) or ''):find('"problems"', 1, true) ~= nil,
    'jass_state: saves .wc3/jass-state.json')
  local prev_map = dir .. '/.wc3/jass-prev.w3x'
  check(vim.uv.fs_stat(prev_map) ~= nil
    and (util.read_file(prev_map) or '') == 'MAP-BYTES-1',
    'jass_state: saves previous build map .wc3/jass-prev.w3x')
  local prev_meta = util.read_file(dir .. '/.wc3/jass-prev.json') or ''
  check(prev_meta:find('war3map.j', 1, true) ~= nil, 'jass_state: saves previous build metadata')
end

-- :Wc3JassStateDiff compares the current build with the saved previous map.
do
  calls, responses, notifications = {}, {}, {}
  util.write_file(dir .. '/build/map.w3x', 'MAP-BYTES-2')
  respond(0, '{"out":"' .. dir .. '/build/map.w3x","script":"war3map.j","errors":[]}')
  respond(0, '{"same":true,"objects":[0,0],"only_here":{"total":0,"items":[]},'
    .. '"only_there":{"total":0,"items":[]},"globals":{"total":0,"items":[]},'
    .. '"other_calls":{"total":0,"items":[]},"world":{"total":0,"items":[]},'
    .. '"instances":{"total":0,"items":[]},"renames":{"total":0,"items":[]}}')
  agent.jass_state_diff()
  local din = input_of(calls[2])
  check(calls[1].args[2] == 'project_build' and calls[2].args[2] == 'jass_state',
    'jass diff: builds then runs jass_state')
  check(din and din.with == 'war3map.j' and din.with_archive == dir .. '/.wc3/jass-prev.w3x'
    and din.with_recorded == nil, 'jass diff: passes previous map as with/with_archive')
  check(notified('Jass State diff: identical'), 'jass diff: identical reported')
  local dbuf = vim.fn.bufnr('wc3state://' .. dir .. '#diff')
  check(dbuf ~= -1 and table.concat(vim.api.nvim_buf_get_lines(dbuf, 0, -1, false), '\n')
    :find('"same": true', 1, true) ~= nil, 'jass diff: result in wc3state://#diff')
  check(vim.uv.fs_stat(dir .. '/.wc3/jass-state-diff.json') ~= nil,
    'jass diff: saves .wc3/jass-state-diff.json')
  check((util.read_file(dir .. '/.wc3/jass-prev.w3x') or '') == 'MAP-BYTES-2',
    'jass diff: updates previous build to current')
end

-- :Wc3JassStateCompare compares the VM state with game_play state.json.
do
  calls, responses, notifications = {}, {}, {}
  vim.fn.mkdir(dir .. '/.wc3/play', 'p')
  local recorded = dir .. '/.wc3/play/state.json'
  util.write_file(recorded, '{}')
  respond(0, '{"out":"' .. dir .. '/build/map.w3x","script":"war3map.j","errors":[]}')
  respond(0, '{"same":false,"objects":[1,1],"only_here":{"total":0,"items":[]},'
    .. '"only_there":{"total":0,"items":[]},"globals":{"total":1,"items":[]},'
    .. '"other_calls":{"total":0,"items":[]},"world":{"total":0,"items":[]},'
    .. '"instances":{"total":0,"items":[]},"renames":{"total":0,"items":[]}}')
  agent.jass_state_compare()
  local cin = input_of(calls[2])
  check(cin and cin.with_recorded == recorded and cin.with == nil,
    'jass compare: passes with_recorded and no with')
  check(notified('Jass State compare: different'), 'jass compare: difference reported')
  check(vim.fn.bufnr('wc3state://' .. dir .. '#compare') ~= -1,
    'jass compare: result in wc3state://#compare')
  check(vim.uv.fs_stat(dir .. '/.wc3/jass-state-compare.json') ~= nil,
    'jass compare: saves .wc3/jass-state-compare.json')
end

-- :Wc3GamePlay: uses the buffer's steps, saves result.md, lists result items.
calls, responses, notifications, select_log, select_queue = {}, {}, {}, {}, {}
vim.cmd.edit(vim.fn.fnameescape(scenario))
vim.api.nvim_buf_set_lines(0, -1, -1, false, { '5s state' })
local play_into = dir .. '/.wc3/play'
vim.fn.mkdir(play_into, 'p')
for _, f in ipairs({ 'start.png', 'state.json', 'game.log' }) do
  util.write_file(play_into .. '/' .. f, f == 'state.json' and '{}' or 'x')
end
respond(0, vim.json.encode({
  played = dir .. '/build/map.w3x',
  shots = { { step = '3s shot start', file = play_into .. '/start.png', width = 640, height = 480 } },
  log = play_into .. '/game.log',
  state = play_into .. '/state.json',
  problems = { 'WARN something bad' },
}))
select_queue = { { kind = 'image' } }
local chosen_image = false
vim.ui.select = function(items, opts, cb)
  select_log[#select_log + 1] = { items = items, opts = opts }
  for _, it in ipairs(items) do
    if type(it) == 'table' and it.kind == 'image' then
      chosen_image = true
      return cb(it)
    end
  end
  cb(nil)
end
agent.game_play(scenario)
check(calls[1] and calls[1].args[1] == 'tool' and calls[1].args[2] == 'game_play',
  'game_play: runs wc3 tool game_play')
local pinput = input_of(calls[1])
check(pinput and pinput.path == dir .. '/wc3.bni' and pinput.into == play_into,
  'game_play: passes project manifest and into .wc3/play')
check(pinput and pinput.steps:find('5s state', 1, true) ~= nil,
  'game_play: steps come from the (unsaved) scenario buffer')
local result_md = util.read_file(play_into .. '/result.md') or ''
check(result_md:find('test.scenario', 1, true) ~= nil
  and result_md:find('start.png', 1, true) ~= nil
  and result_md:find('state.json', 1, true) ~= nil
  and result_md:find('WARN something bad', 1, true) ~= nil
  and result_md:find('game.log', 1, true) ~= nil,
  'game_play: writes result.md with shots, state, problems and log')
local items = select_log[1] and select_log[1].items or {}
local saw_log, saw_state, saw_summary = false, false, false
for _, it in ipairs(items) do
  if it.kind == 'log' then saw_log = true end
  if it.kind == 'state' then saw_state = true end
  if it.kind == 'file' then saw_summary = true end
end
check(chosen_image and saw_log and saw_state and saw_summary,
  'game_play: result picker lists summary, shot, state and log')
check(#opened_uris == 1 and opened_uris[1]:find('start.png', 1, true) ~= nil,
  'game_play: choosing a shot opens it externally')
local hist = agent._last_play_history
check(type(hist) == 'string' and hist:sub(1, #play_into + 1) == play_into .. '/'
  and util.read_file(hist .. '/result.md') ~= nil
  and util.read_file(hist .. '/start.png') == 'x',
  'game_play: archives a timestamped result history (.wc3/play/<time>/)')
select_queue = {}

-- :Wc3GamePlayLast replays the last scenario.
calls, responses, notifications = {}, {}, {}
vim.ui.select = function(items, opts, cb) cb(nil) end
respond(0, vim.json.encode({
  played = dir .. '/build/map.w3x',
  shots = {},
  log = play_into .. '/game.log',
  state = play_into .. '/state.json',
  problems = {},
}))
agent.game_play_last()
local lp = input_of(calls[1])
check(calls[1] and calls[1].args[2] == 'game_play' and lp
  and lp.steps:find('5s state', 1, true) ~= nil,
  'game_play_last: replays the last scenario')
check(agent.last_scenario() == scenario, 'game_play_last: remembers the scenario path')

-- :Wc3GamePlay step parse errors go to quickfix and jump to the line.
notifications, calls, responses = {}, {}, {}
local bad_scenario = dir .. '/bad.scenario'
util.write_file(bad_scenario, '3s shot start\n4s click nope\n5s shot end\n6s bad step\n')
vim.cmd.edit(vim.fn.fnameescape(bad_scenario))
respond(1, '', 'error: nothing run:\nline 2: 4s click nope: click takes 2 numbers, not 1\nline 4: no \"bad\": shot, state, click, rclick, dclick, move, drag, wheel, key, chord, type\n')
agent.game_play(bad_scenario)
local errqf = vim.fn.getqflist()
check(#errqf == 2 and errqf[1].lnum == 2 and errqf[2].lnum == 4
  and vim.api.nvim_buf_get_name(errqf[1].bufnr) == bad_scenario
  and errqf[1].text:find('click takes 2 numbers', 1, true) ~= nil,
  'game_play: scenario step errors fill quickfix with scenario lines')
check(vim.api.nvim_buf_get_name(0) == bad_scenario
  and vim.api.nvim_win_get_cursor(0)[1] == 2,
  'game_play: jumps to the first bad scenario line')
check(notified('2 scenario step error(s)'), 'game_play: step error count reported')

-- :Wc3TakeCodeOut: plan, toggle an off trigger, extract; sources=src added.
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
    if label(it) == want or label(it):find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end
calls, responses, notifications, select_log = {}, {}, {}, {}
local map = dir .. '/build/map.w3x'
util.write_file(map, 'dummy')
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))
select_queue = { 'Old (off)', 'Extract selected' }
respond(0, vim.json.encode({
  dry_run = true, into = dir .. '/src', files = { '_custom.j', 'Spawn.j' },
  triggers = { 'Spawn' }, off = { 'Old' }, left = {}, notes = {},
}))
respond(0, vim.json.encode({
  into = dir .. '/src', files = { '_custom.j', 'Spawn.j', 'Old.j' },
  map_changed = true, backup = dir .. '/.backup/map.wx3', left = {}, notes = {},
}))
util.write_file(dir .. '/src/_custom.j', '// custom\n')
takeout.take(map)
check(calls[1] and calls[1].args[1] == 'tool' and calls[1].args[2] == 'wct_extract',
  'takeout: runs wc3 tool wct_extract')
local d1 = input_of(calls[1])
check(d1 and d1.archive == map and d1.into == dir .. '/src' and d1.dry_run == true,
  'takeout: first call is the dry-run plan')
check(#select_log >= 2, 'takeout: picker opens, toggle reopens it')
local first_labels = {}
for _, it in ipairs((select_log[1] and select_log[1].items) or {}) do
  local label = type(it) == 'table' and tostring(it.label) or tostring(it)
  if type(it) == 'table' and it.label == nil then label = tostring(it) end
  first_labels[#first_labels + 1] = label
end
local first_text = table.concat(first_labels, '\n')
check(first_text:find('[ ] Old (off)', 1, true) ~= nil,
  'takeout: off triggers start unchecked')
check(calls[2] and calls[2].args[2] == 'wct_extract', 'takeout: second call extracts')
local d2 = input_of(calls[2])
check(d2 and d2.archive == map and d2.into == dir .. '/src' and d2.custom == true
  and #d2.triggers == 2 and d2.triggers[1] == 'Spawn' and d2.triggers[2] == 'Old'
  and d2.dry_run == nil,
  'takeout: selected custom + on/off triggers passed to the extract')
local mtext = util.read_file(dir .. '/wc3.bni') or ''
check(mtext:find('sources=src', 1, true) ~= nil, 'takeout: sources=src added to wc3.bni')
check(notified('3 file(s) in src'), 'takeout: reports extracted files')

-- code_folder: an existing plain source folder is not added again.
local cf, add = takeout.code_folder(dir, dir .. '/wc3.bni')
check(cf == dir .. '/src' and add == false, 'takeout: finds the src source folder')

local function restore()
  project.run_wc3 = orig_run
end
restore()
vim.fn.delete(dir, 'rf')
finish()
