-- :Wc3NewAngelScriptProject and :Wc3SwitchToAngelScript.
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
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end
local function notified(pat)
  for _, m in ipairs(notifications) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local commands = require('neowar.commands')

local function finish()
  if failures > 0 then
    io.write(('spec_asproject: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_asproject: OK\n')
  io.flush()
  os.exit(0)
end

-- Avoid the game picker in headless tests (choose "later": no game).
local game = require('neowar.game')
local orig_pick = game.pick
game.pick = function(opts, cb)
  _ = opts
  cb(nil, false)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, 'p')
notifications = {}
commands.new_angel_script_project({ path = dir })
local bni = dir .. '/wc3.bni'
local text = util.read_file(bni) or ''
check(text:find('script=as', 1, true) ~= nil, 'new AS project: wc3.bni gets script=as')
check(text:find('ujapi=1', 1, true) ~= nil, 'new AS project: wc3.bni gets [test] ujapi=1')
check(text:find('sources=src', 1, true) ~= nil and text:find('root=root', 1, true) ~= nil,
  'new AS project: code sources=src and map root=root')
local entry_path = dir .. '/src/war3map.as'
local entry = util.read_file(entry_path) or ''
check(entry:find('void config()', 1, true) ~= nil and entry:find('void main()', 1, true) ~= nil,
  'new AS project: src/war3map.as template created')
check(vim.uv.fs_stat(dir .. '/.gitignore') ~= nil and notified('AngelScript/UjAPI project made'),
  'new AS project: .gitignore written and notice shown')
check(vim.api.nvim_buf_get_name(0) == bni, 'new AS project: wc3.bni opened')

-- Existing project is not overwritten.
util.write_file(entry_path, 'void main() { /* keep */ }\n')
notifications = {}
commands.new_angel_script_project({ path = dir })
check(util.read_file(entry_path) == 'void main() { /* keep */ }\n'
  and notified('is a project already'),
  'new AS project: existing project is opened, not overwritten')

-- Switch an existing JASS/Lua project: all builds get script=as, test ujapi=1,
-- an existing war3map.as is preserved.
local p2 = dir .. '/p2'
vim.fn.mkdir(p2 .. '/src', 'p')
local m2 = p2 .. '/wc3.bni'
util.write_file(m2, table.concat({
  '[code]', 'sources=src', '',
  '[build]', 'name=debug', 'out=build/debug.w3x', 'script=j', '',
  '[build]', 'name=release', 'out=release/map.w3x', 'script=lua', '',
  '[test]', 'ujapi=0', 'speed=1', '',
}, '\n'))
util.write_file(p2 .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
notifications = {}
local res = commands.switch_to_angel_script(p2)
local t2 = util.read_file(m2) or ''
local s0 = manifest.get(t2, 'build', 'script', 0)
local s1 = manifest.get(t2, 'build', 'script', 1)
check(#s0 == 1 and manifest.unvalue(s0[1]) == 'as'
  and #s1 == 1 and manifest.unvalue(s1[1]) == 'as',
  'switch: every [build] gets script=as')
check(manifest.get(t2, 'test', 'ujapi')[1] == '1'
  and manifest.get(t2, 'test', 'speed')[1] == '1',
  'switch: [test] ujapi=1 and other test keys kept')
local e2 = p2 .. '/src/war3map.as'
check(util.read_file(e2) ~= nil, 'switch: src/war3map.as created')
check(util.read_file(e2):find('void config()', 1, true) ~= nil,
  'switch: war3map.as has the AS template')
check(res == nil and notified('switched ' .. p2 .. ' to AngelScript/UjAPI: build script=as')
  and notified('[test] ujapi=1') and notified('created war3map.as'),
  'switch: report lists build/test/entry changes')
notifications = {}
local res2 = commands.switch_to_angel_script(p2)
check(res2 == nil and notified('already set up for AngelScript/UjAPI'),
  'switch: second run is a no-op')

-- Local override: [test] in wc3.local.bni is edited there; [build] in wc3.bni.
local p3 = dir .. '/p3'
vim.fn.mkdir(p3 .. '/src', 'p')
local m3 = p3 .. '/wc3.bni'
util.write_file(m3, table.concat({
  '[code]', 'sources=src', '',
  '[build]', 'script=j', '',
  '[test]', 'ujapi=0', 'speed=2', '',
}, '\n'))
util.write_file(p3 .. '/wc3.local.bni', '[test]\nujapi=0\nspeed=3\n')
util.write_file(p3 .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
commands.switch_to_angel_script(p3)
local main3 = util.read_file(m3) or ''
local local3 = util.read_file(p3 .. '/wc3.local.bni') or ''
check(manifest.get(main3, 'build', 'script')[1] == 'as',
  'switch/local: [build] script=as written in wc3.bni')
check(manifest.get(main3, 'test', 'ujapi')[1] == '0'
  and manifest.get(local3, 'test', 'ujapi')[1] == '1'
  and manifest.get(local3, 'test', 'speed')[1] == '3',
  'switch/local: [test] ujapi=1 edited in wc3.local.bni, rest kept')
local effective = project.settings_text(m3)
check(manifest.get(effective, 'test', 'ujapi')[1] == '1',
  'switch/local: effective settings see ujapi=1')

game.pick = orig_pick
vim.fn.delete(dir, 'rf')
finish()
