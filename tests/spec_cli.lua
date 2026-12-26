-- CLI-only commands (cli.lua): game, angelscript, check-we, assets,
-- asset-add, install and tool. Dialog stubs; `project.run_wc3` is
-- stubbed for the argument-shape checks, then restored for real
-- `game`/`angelscript` checks. Env: NEOWAR_TEST_BIN, NEOWAR_FIXTURE.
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

local input_queue = {}
local select_queue = {}
local notifications = {}
local select_log = {}
vim.ui.input = function(opts, cb)
  local v = table.remove(input_queue, 1)
  if v == nil then v = opts.default end
  cb(v)
end
vim.ui.select = function(items, opts, cb)
  select_log[#select_log + 1] = { items = items, opts = opts }
  local want = table.remove(select_queue, 1)
  if want == nil then return cb(items[1]) end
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
vim.notify = function(msg)
  notifications[#notifications + 1] = tostring(msg)
end

require('neowar').setup({
  bin = bin,
  lazy = false,
  warraft_url = false,
  rename_warn_in_maps = false,
})
local util = require('neowar.util')
local project = require('neowar.project')
local commands = require('neowar.commands')
local pick = require('neowar.pick')

local function finish()
  if failures > 0 then
    io.write(('spec_cli: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_cli: OK\n')
  io.flush()
  os.exit(0)
end

local function notified(pat)
  for _, n in ipairs(notifications) do
    if n:find(pat, 1, true) then return true end
  end
  return false
end
local function buf_text_of(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end
local function float_bufs()
  local out = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      out[#out + 1] = vim.api.nvim_win_get_buf(win)
    end
  end
  return out
end
local function floats_text()
  local parts = {}
  for _, b in ipairs(float_bufs()) do parts[#parts + 1] = buf_text_of(b) end
  return table.concat(parts, '\n')
end
local function str_of(x)
  if type(x) == 'string' then return x end
  if type(x) == 'table' then
    local parts = {}
    for _, v in ipairs(x) do parts[#parts + 1] = str_of(v) end
    return table.concat(parts)
  end
  return tostring(x)
end
local function float_titles()
  local out = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local cfg = vim.api.nvim_win_get_config(win)
    if cfg.relative ~= '' then out[#out + 1] = str_of(cfg.title or '') end
  end
  return table.concat(out, ' ')
end

local base_win = vim.api.nvim_get_current_win()
local function close_floats()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  if vim.api.nvim_win_is_valid(base_win) then
    vim.api.nvim_set_current_win(base_win)
  end
end
local function wait_until(fn, timeout)
  return vim.wait(timeout or 10000, fn, 25, false)
end

-- Open a fixture file so the current project is the fixture.
local main_j = fixture .. '/src/main.j'
if not util.read_file(main_j) then
  util.write_file(main_j, 'function main takes nothing returns nothing\nendfunction\n')
end
vim.cmd.edit(vim.fn.fnameescape(main_j))

check(vim.fn.exists(':Wc3Transitions') == 2, ':Wc3Transitions registered')
check(vim.fn.exists(':Wc3TransitionsLast') == 2, ':Wc3TransitionsLast registered')
check(vim.fn.exists(':Wc3GameCheck') == 2, ':Wc3GameCheck registered')
check(vim.fn.exists(':Wc3AngelScript') == 2, ':Wc3AngelScript registered')
check(vim.fn.exists(':Wc3CheckWE') == 2, ':Wc3CheckWE registered')
check(vim.fn.exists(':Wc3Assets') == 2, ':Wc3Assets registered')
check(vim.fn.exists(':Wc3AssetAdd') == 2, ':Wc3AssetAdd registered')
check(vim.fn.exists(':Wc3McpInstall') == 2, ':Wc3McpInstall registered')
check(vim.fn.exists(':Wc3Tool') == 2, ':Wc3Tool registered')
check(pick.using_telescope() == false, 'picker falls back when Telescope is not on rtp')

-- Stub `wc3` CLI runs and record them.
local orig_run = project.run_wc3
local calls, responses = {}, {}
project.run_wc3 = function(args, opts, cb)
  calls[#calls + 1] = { args = vim.deepcopy(args), opts = vim.deepcopy(opts or {}) }
  local r = table.remove(responses, 1) or { code = 0, out = '', err = '' }
  cb(r)
end
local function respond(code, out, err)
  responses[#responses + 1] = { code = code, out = out or '', err = err or '' }
end

-- :Wc3GameCheck with folders given, and with one asked for.
calls, responses = {}, {}
respond(0, '[{"folder":"/g/one","game":true,"kind":"classic","version":"1.26.0.6401","error":null,"runs":null},'
  .. '{"folder":"/g/two","game":false,"kind":null,"version":null,"error":"/g/two is not a game","runs":null}]')
commands.game_check({ '/g/one', '/g/two' })
check(calls[1] and calls[1].args[1] == 'game' and calls[1].args[2] == '/g/one'
  and calls[1].args[3] == '/g/two', ':Wc3GameCheck runs wc3 game on the folders')
local ftxt = floats_text()
check(ftxt:find('✓ /g/one', 1, true) ~= nil and ftxt:find('1.26.0.6401', 1, true) ~= nil
  and ftxt:find('Test Map: ok', 1, true) ~= nil, 'game check: a good classic folder')
check(ftxt:find('✗ /g/two', 1, true) ~= nil and ftxt:find('/g/two is not a game', 1, true) ~= nil,
  'game check: a bad folder')
close_floats()

calls, responses = {}, {}
input_queue = { '/g/asked' }
respond(0, '[{"folder":"/g/asked","game":true,"kind":"reforged","version":"3.0.1.24371",'
  .. '"error":null,"runs":"nothing in it this system runs"}]')
commands.game_check({})
check(calls[1] and calls[1].args[2] == '/g/asked', 'game check: asks for a folder without one')
ftxt = floats_text()
check(ftxt:find('Reforged 3.0.1.24371', 1, true) ~= nil
  and ftxt:find('Test Map: nothing in it this system runs', 1, true) ~= nil,
  'game check: Reforged version and runs')
close_floats()

-- :Wc3AngelScript explicit and defaulting to the project's map root.
calls, responses, notifications = {}, {}, {}
respond(0, '"war3map.as"')
commands.angelscript('/maps/a.w3x')
check(calls[1] and calls[1].args[1] == 'angelscript' and calls[1].args[2] == '/maps/a.w3x',
  ':Wc3AngelScript runs wc3 angelscript')
check(notified("the map's own AngelScript is war3map.as"), 'angelscript: name reported')
notifications = {}
respond(0, 'null')
commands.angelscript('/maps/b.w3x')
check(notified('no map script of its own'), 'angelscript: none reported')
calls = {}
respond(0, 'null')
commands.angelscript(nil)
check(calls[1] and calls[1].args[2] == fixture .. '/root',
  'angelscript: defaults to the project map root')

-- :Wc3CheckWE: flags + paths, JSON and text output, exit code 2 is a difference.
calls, responses, notifications = {}, {}, {}
respond(2, '{"maps":2,"same":1,"checked":[{"map":"/map/a.w3x","same":false}]}')
commands.check_we({ '--json', '--shadows', '--game', '/g', '/map/a.w3x' })
local ca = calls[1] and calls[1].args or {}
check(ca[1] == 'check-we' and ca[2] == '--json' and ca[3] == '--shadows'
  and ca[4] == '--game' and ca[5] == '/g' and ca[6] == '/map/a.w3x',
  ':Wc3CheckWE passes flags and maps')
check(calls[1] and calls[1].opts.cwd == fixture, 'check-we runs in the project root')
ftxt = floats_text()
check(ftxt:find('"maps": 2', 1, true) ~= nil and ftxt:find('"same": 1', 1, true) ~= nil,
  'check-we --json: pretty JSON in the float')
check(float_titles():find('(differences)', 1, true) ~= nil, 'check-we --json: differences title')
close_floats()

calls, responses = {}, {}
respond(0, '1 of 1 maps the same')
commands.check_we({})
check(calls[1] and calls[1].args[2] == fixture .. '/root', 'check-we: defaults to the map root')
check(floats_text():find('1 of 1 maps the same', 1, true) ~= nil, 'check-we: text report shown')
close_floats()

notifications = {}
respond(1, '', 'wc3: wc3-we isn\'t found')
commands.check_we({ '/map/a.w3x' })
check(notified("wc3-we isn't found"), 'check-we: failure reported')

-- :Wc3Assets
calls, responses, notifications = {}, {}, {}
respond(0, '{"downloaded":4}')
commands.assets(fixture .. '/src/main.j')
check(calls[1] and calls[1].args[1] == 'assets' and calls[1].args[2] == '--project'
  and calls[1].args[3] == fixture .. '/wc3.bni', ':Wc3Assets runs wc3 assets on the project')
check(notified('assets downloaded: 4'), 'assets: count reported')

-- :Wc3AssetAdd (address + --at, prompted address)
calls, responses, notifications = {}, {}, {}
respond(0, '{"assets":[{"kind":"model","name":"Foo","reference":"assets/foo.mdx"}],'
  .. '"written":"' .. fixture .. '/assets.bni","downloaded":3}')
commands.asset_add({ 'https://warraft.org/post/abcdef', '--at', 'Units/foo.mdx' })
ca = calls[1] and calls[1].args or {}
check(ca[1] == 'asset-add' and ca[2] == 'https://warraft.org/post/abcdef'
  and ca[3] == '--project' and ca[4] == fixture .. '/wc3.bni'
  and ca[5] == '--at' and ca[6] == 'Units/foo.mdx', ':Wc3AssetAdd passes address, project and --at')
ftxt = floats_text()
check(ftxt:find('model Foo: assets/foo.mdx', 1, true) ~= nil
  and ftxt:find('3 files downloaded', 1, true) ~= nil, 'asset-add: report shown')
close_floats()

calls, responses = {}, {}
input_queue = { 'https://warraft.org/post/abc' }
respond(0, '{"assets":[],"written":"' .. fixture .. '/assets.bni","downloaded":0}')
commands.asset_add({})
check(calls[1] and calls[1].args[2] == 'https://warraft.org/post/abc',
  'asset-add: asks for the address')
close_floats()

-- :Wc3McpInstall (--user, project, by hand)
calls, responses, notifications = {}, {}, {}
respond(0, '{"installed":"/home/u/.wc3/bin/wc3","projects":{},"next":"restart the agent",'
  .. '"user":"made"}')
commands.mcp_install({ '--user' })
ca = calls[1] and calls[1].args or {}
check(ca[1] == 'install' and ca[2] == '--user', ':Wc3McpInstall --user runs wc3 install --user')
ftxt = floats_text()
check(ftxt:find('installed: /home/u/.wc3/bin/wc3', 1, true) ~= nil
  and ftxt:find('Claude Code has the server wc3 in every folder now', 1, true) ~= nil
  and ftxt:find('restart the agent', 1, true) ~= nil, 'mcp install: user report shown')
close_floats()

calls, responses = {}, {}
respond(0, '{"installed":"/home/u/.wc3/bin/wc3","projects":{"' .. fixture .. '":"made"},'
  .. '"next":"restart"}')
commands.mcp_install({})
ca = calls[1] and calls[1].args or {}
check(ca[1] == 'install' and ca[2] == fixture, 'mcp install: current project passed')
check(floats_text():find('project ' .. fixture .. ': made', 1, true) ~= nil,
  'mcp install: project result shown')
close_floats()

calls, responses = {}, {}
respond(0, '{"installed":"/x/wc3","projects":{},"user":'
  .. '"by hand: claude mcp add --scope user wc3 -- /x/wc3 mcp"}')
commands.mcp_install({ '--user' })
check(floats_text():find('run this command once in a terminal', 1, true) ~= nil
  and floats_text():find('claude mcp add --scope user wc3 -- /x/wc3 mcp', 1, true) ~= nil,
  'mcp install: by-hand command shown')
check(not floats_text():find('\nby hand:', 1, true), 'mcp install: by-hand prefix stripped')
close_floats()

notifications = {}
respond(2, '', 'wc3 install: cannot copy')
commands.mcp_install({ '--user' })
check(notified('cannot copy'), 'mcp install: failure reported')

-- :Wc3Tool: arguments and pretty answer, prompts, bad JSON, CLI error.
calls, responses, notifications = {}, {}, {}
respond(0, '{"name":"Foo","files":["a","b"]}')
commands.tool({ 'map_info', '{"path":"x.w3x"}' })
check(calls[1] and calls[1].args[1] == 'tool' and calls[1].args[2] == 'map_info'
  and calls[1].opts.input == '{"path":"x.w3x"}', ':Wc3Tool runs wc3 tool with JSON stdin')
ftxt = floats_text()
check(ftxt:find('"name": "Foo"', 1, true) ~= nil and ftxt:find('"files": [', 1, true) ~= nil,
  'tool: pretty JSON answer')
check(float_titles():find('WC3: tool map_info', 1, true) ~= nil, 'tool: float names the tool')
close_floats()

-- Without a name: the tool list from `wc3 mcp` `tools/list` (picked via
-- the shared picker), its preview, then the arguments prompt.
local cli = require('neowar.cli')
cli._tools = nil
calls, responses = {}, {}
local mcp_out = vim.json.encode({
  jsonrpc = '2.0', id = 1, result = { protocolVersion = '2025-06-18' },
}) .. '\n' .. vim.json.encode({
  jsonrpc = '2.0', id = 2,
  result = {
    tools = {
      {
        name = 'project_info',
        description = 'A project\'s settings and Test Map state\nMore text.',
        inputSchema = {
          type = 'object',
          properties = {
            path = { type = 'string', description = 'the wc3.bni or a file in it' },
            dry = { type = 'boolean', default = false },
          },
          required = { 'path' },
        },
      },
    },
  },
}) .. '\n'
respond(0, mcp_out)
respond(0, '{}')
input_queue = { '{"path":"p"}' }
select_queue = { 'project_info' }
commands.tool({})
select_queue = {}
check(calls[1] and calls[1].args[1] == 'mcp'
  and type(calls[1].opts.input) == 'string'
  and calls[1].opts.input:find('"tools/list"', 1, true) ~= nil,
  'tool: lists wc3 mcp tools when no name is given')
check(calls[2] and calls[2].args[2] == 'project_info'
  and calls[2].opts.input == '{"path":"p"}',
  'tool: picked tool runs with the typed arguments')
close_floats()
local preview = cli.tool_preview(cli._tools[1])
local preview_text = table.concat(preview, '\n')
check(preview_text:find('A project\'s settings', 1, true) ~= nil,
  'tool preview: description')
check(preview_text:find('* path — string; the wc3.bni', 1, true) ~= nil,
  'tool preview: required argument with its type and description')
check(preview_text:find('dry — boolean; default false', 1, true) ~= nil,
  'tool preview: optional argument and default')

notifications = {}
calls = {}
commands.tool({ 'map_info', '{bad' })
check(#calls == 0 and notified("aren't JSON"), "tool: bad JSON refused")
respond(1, '', 'error: no tool nope')
commands.tool({ 'nope', '{}' })
check(notified('WC3: no tool nope'), 'tool: CLI error reported without its "error: "')

-- Game folder picker (`neowar.game`): known folders shown with their
-- versions (from `wc3 game`) and a preview of the check.
local game = require('neowar.game')
check(game.version_of({ kind = 'classic', version = '1.26.0.6401' }) == '1.26.0.6401',
  'game: classic version')
check(game.version_of({ kind = 'reforged', version = '3.0.1.24371' }) == 'Reforged 3.0.1.24371',
  'game: Reforged version')
check(game.version_of({ kind = 'classic' }) == 'version not known', 'game: unknown version')
local result_lines = table.concat(game.format_result({
  folder = '/g/one', game = true, kind = 'classic', version = '1.26.0.6401',
  error = nil, runs = nil,
}), '\n')
check(result_lines:find('✓ /g/one', 1, true) ~= nil and result_lines:find('1.26.0.6401', 1, true) ~= nil
  and result_lines:find('Test Map: ok', 1, true) ~= nil, 'game: good folder formatting')

local g1 = fixture .. '/game1'
vim.fn.mkdir(g1, 'p')
util.write_file(g1 .. '/war3.mpq', '')
game.remember(g1)
check(game.remembered()[1] == g1, 'game: remembered folders')
local g1_checked = '[{"folder":' .. vim.json.encode(g1)
  .. ',"game":true,"kind":"classic","version":"1.26.0.6401","error":null,"runs":null}]'
local chosen_game, cancelled_game
select_queue = { '1.26.0.6401' }
select_log = {}
calls, responses = {}, {}
respond(0, g1_checked)
respond(0, g1_checked)
game.pick({ prompt = 'Pick game' }, function(g, cancelled)
  chosen_game, cancelled_game = g, cancelled
end)
check(calls[1] and calls[1].args[1] == 'game' and calls[1].args[2] == g1,
  'game pick: known folders checked with wc3 game')
local saw_version = false
for _, item in ipairs(select_log[1] and select_log[1].items or {}) do
  if tostring(item.label or ''):find('1.26.0.6401', 1, true) then saw_version = true end
end
check(saw_version, 'game pick: version shown in the row')
check(chosen_game == g1 and cancelled_game == false, 'game pick: selected the folder')
check(calls[2] and calls[2].args[1] == 'game' and calls[2].args[2] == g1,
  'game pick: selection re-checked')
os.remove(vim.fn.stdpath('state') .. '/neowar/games.json')

-- New project from an AngelScript map: `wc3 angelscript` names its
-- script, so wc3.bni gets script=as and [test] ujapi=1 (and out=build/map.w3x).
local asdir = fixture .. '/asproj'
vim.fn.mkdir(asdir, 'p')
local asmap = asdir .. '/source.w3x'
util.write_file(asmap, 'fake map bytes')
calls, responses = {}, {}
respond(0, '"war3map.as"')
select_queue = { 'Files in a Folder', 'Later' }
commands.new_project_from_map({ path = asmap })
select_queue = {}
local as_bni = util.read_file(asdir .. '/wc3.bni') or ''
check(as_bni:find('script=as', 1, true) ~= nil, 'new project from map: script=as for AngelScript')
check(as_bni:find('ujapi=1', 1, true) ~= nil, 'new project from map: [test] ujapi=1')
check(as_bni:find('out=build/map.w3x', 1, true) ~= nil, 'new project from map: out=build/map.w3x')
check(calls[1] and calls[1].args[1] == 'angelscript'
  and calls[1].args[2] == asdir .. '/map.w3x',
  'new project from map: wc3 angelscript run on the copied map')

-- Keep the Map as It Is: the map stays where it is; src/ is the code,
-- the build writes build/<map name>.
local keepdir = fixture .. '/keepproj'
vim.fn.mkdir(keepdir, 'p')
local kmap = keepdir .. '/my_map.w3x'
util.write_file(kmap, 'keep map bytes')
calls, responses = {}, {}
respond(0, 'null')
select_queue = { 'Keep the Map as It Is', 'Later' }
commands.new_project_from_map({ path = kmap })
select_queue = {}
local kbni = util.read_file(keepdir .. '/wc3.bni') or ''
check(util.read_file(kmap) == 'keep map bytes'
  and vim.uv.fs_stat(keepdir .. '/map.w3x') == nil,
  'new project keep: map stays at its name')
check(kbni:find('root=my_map.w3x', 1, true) ~= nil, 'new project keep: root is the map')
check(kbni:find('sources=src', 1, true) ~= nil and vim.uv.fs_stat(keepdir .. '/src') ~= nil,
  'new project keep: code in src/')
check(kbni:find('out=build/my_map.w3x', 1, true) ~= nil,
  'new project keep: build writes build/my_map.w3x')
check(#vim.fn.glob(keepdir .. '/.backup/*my_map.w3x', false, true) > 0,
  'new project keep: original backed up')
check((util.read_file(keepdir .. '/.gitignore') or ''):find('wc3.local.bni', 1, true) ~= nil,
  'new project keep: wc3.local.bni ignored')

-- A game folder outside the project goes into wc3.local.bni, not wc3.bni.
local manifest_mod = require('neowar.manifest')
local gd = fixture .. '/outside_game'
local lproj = fixture .. '/localproj'
vim.fn.mkdir(gd, 'p')
vim.fn.mkdir(lproj, 'p')
calls, responses = {}, {}
respond(0, '[{"folder":' .. vim.json.encode(gd)
  .. ',"game":true,"kind":"classic","version":"1.26.0.6401","error":null,"runs":null}]')
select_queue = { "Choose the Game's Folder…" }
input_queue = { gd }
commands.new_project({ path = lproj })
select_queue = {}
local lbni = util.read_file(lproj .. '/wc3.bni') or ''
local llocal = util.read_file(lproj .. '/wc3.local.bni') or ''
check(#manifest_mod.get(lbni, 'project', 'game') == 0,
  'new project: external game not in wc3.bni')
local lgame = manifest_mod.get(llocal, 'project', 'game')[1]
check(lgame ~= nil and manifest_mod.unvalue(lgame) == gd,
  'new project: external game written to wc3.local.bni')
check((util.read_file(lproj .. '/.gitignore') or ''):find('wc3.local.bni', 1, true) ~= nil,
  'new project: wc3.local.bni ignored')
os.remove(vim.fn.stdpath('state') .. '/neowar/games.json')

-- :Wc3Run plan and :Wc3Tool completion.
check(vim.fn.exists(':Wc3Run') == 2, ':Wc3Run registered')
local cli_mod = require('neowar.cli')
local game_dir = fixture .. '/cli_real/game'
vim.fn.mkdir(game_dir, 'p')
local rp = cli_mod.run_plan({ game_dir, '-window' }, nil)
check(rp and rp.folder == game_dir and rp.args[1] == '-window',
  'run_plan: folder and game arguments')
rp = cli_mod.run_plan({ '-window' }, '/g/projectgame')
check(rp and rp.folder == '/g/projectgame' and rp.args[1] == '-window',
  'run_plan: the project game folder with arguments')
local rp2, rex = cli_mod.run_plan({ '-window' }, nil)
check(rp2 == nil and rex[1] == '-window', 'run_plan: asks for a folder when none')
cli_mod._tools = {
  { name = 'project_info' }, { name = 'map_info' }, { name = 'code_check' },
}
local names = cli_mod.complete_tool('ma', 'Wc3Tool ma', 10)
check(#names == 1 and names[1] == 'map_info', 'complete_tool: matching names')
check(cli_mod.complete_tool('', 'Wc3Tool ', 9)[1] == 'code_check',
  'complete_tool: sorted names')
check(#cli_mod.complete_tool('{}', 'Wc3Tool map_info {}', 20) == 0,
  'complete_tool: nothing after the tool name')
cli_mod._tools = nil

-- Real CLI checks (no network, no home changes): a dummy game folder and
-- a map folder with war3map.as.
project.run_wc3 = orig_run
vim.api.nvim_set_current_win(base_win)
local tmp = fixture .. '/cli_real'
vim.fn.mkdir(tmp .. '/game', 'p')
vim.fn.mkdir(tmp .. '/map', 'p')
util.write_file(tmp .. '/game/war3.mpq', '')
util.write_file(tmp .. '/map/war3map.as', 'void main() {}\n')
notifications = {}
commands.game_check({ tmp .. '/game', tmp .. '/nope' })
check(wait_until(function() return floats_text():find('✓ ' .. tmp .. '/game', 1, true) ~= nil end, 15000),
  'game check against the real binary: good folder')
ftxt = floats_text()
check(ftxt:find('✗ ' .. tmp .. '/nope', 1, true) ~= nil, 'game check real: bad folder')
close_floats()
commands.angelscript(tmp .. '/map')
check(wait_until(function() return notified("the map's own AngelScript is war3map.as") end, 15000),
  'angelscript against the real binary')

finish()
