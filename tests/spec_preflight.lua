-- :Wc3Preflight: one quickfix + report across build, code_check,
-- obj_check, slk_lint and game_missing.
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
local agent = require('neowar.agent')
local preflight = require('neowar.preflight')

local function finish()
  if failures > 0 then
    io.write(('spec_preflight: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_preflight: OK\n')
  io.flush()
  os.exit(0)
end

local function float_text()
  local out = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      local b = vim.api.nvim_win_get_buf(win)
      out[#out + 1] = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
    end
  end
  return table.concat(out, '\n----\n')
end

local function close_floats()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n\n[map]\nroot=root\n')
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\nendfunction\n')
local slk_path = dir .. '/src/bad.slk'
util.write_file(slk_path, 'ID;PWXL;N;E\nB;Y2;X2;D0\n')
local w3u_path = dir .. '/root/war3map.w3u'
util.write_file(w3u_path, 'dummy')
vim.cmd.edit(vim.fn.fnameescape(main_path))

-- Parser.
local po = preflight._parse_args({ '--no-build', '--build=Release', '--errors', '--project=/p', 'extra' })
check(po.no_build and po.build == 'Release' and po.errors and po.project == '/p',
  'preflight: parses options')

-- Main run: every step finds something.
local orig_run = project.run_wc3
local orig_call = agent.call_tool
local build_calls, tool_calls = {}, {}
project.run_wc3 = function(args, opts, cb)
  build_calls[#build_calls + 1] = { args = vim.deepcopy(args), opts = opts }
  cb({ code = 0, out = dir .. ': built map.w3x (1 files)\n', err = '' })
end
agent.call_tool = function(name, args, opts, cb)
  tool_calls[#tool_calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  if name == 'code_check' then
    return cb({
      total = 2,
      problems = {
        { file = 'src/main.j', line = 3, col = 2, level = 'error', rule = 'undefined', message = 'UndefinedThing' },
        { file = 'src/main.j', line = 1, col = 1, level = 'warning', rule = 'unused', message = 'unused local' },
      },
    }, nil)
  elseif name == 'obj_check' then
    return cb({
      total = 1,
      problems = {
        { object = 'h000', key = 'uhpm', level = 'error', rule = 'limit', message = 'too high' },
      },
    }, nil)
  elseif name == 'slk_lint' then
    return cb({
      errors = { { line = 2, column = 3, message = 'bad cell' } },
      warnings = { { line = 1, rule = 'duplicate', message = 'cell set twice' } },
    }, nil)
  elseif name == 'game_missing' then
    return cb({
      checked = 4,
      missing = { { path = 'Units\\Orc\\Grunt\\Grunt.mdx', kind = 'model', at = 'war3map.w3u h000 ufil' } },
    }, nil)
  end
  cb(nil, 'unexpected ' .. name)
end
notifications = {}
preflight.run({})
local qf = vim.fn.getqflist()
local title = vim.fn.getqflist({ title = 0 }).title
check(#build_calls == 1 and table.concat(build_calls[1].args, ' ') == 'build --project ' .. dir
  and build_calls[1].opts.cwd == dir,
  'preflight: runs wc3 build for the project')
local by_name = {}
for _, c in ipairs(tool_calls) do by_name[c.name] = c end
check(by_name.code_check and by_name.code_check.args.path == manifest_path
  and by_name.code_check.args.limit == 500 and by_name.code_check.args.errors == nil,
  'preflight: code_check args')
check(by_name.obj_check and by_name.obj_check.args.path == w3u_path
  and by_name.obj_check.args.project == manifest_path,
  'preflight: obj_check args for the map object file')
check(by_name.slk_lint and by_name.slk_lint.args.path == slk_path,
  'preflight: slk_lint called for the project .slk file')
check(by_name.game_missing and by_name.game_missing.args.project == manifest_path,
  'preflight: game_missing args')
check(title == 'WC3 Preflight' and #qf == 6,
  ('preflight: 6 issues in one quickfix (%d, %s)'):format(#qf, tostring(title)))
local found_code_e, found_code_w, found_obj, found_slk_e, found_slk_w, found_asset
local function name_of(it)
  return it.bufnr and it.bufnr > 0 and vim.fn.bufname(it.bufnr) or ''
end
for _, it in ipairs(qf) do
  local file = name_of(it)
  if file == main_path and it.lnum == 3 and it.type == 'E'
    and it.text:find('[undefined] UndefinedThing', 1, true) then found_code_e = true end
  if file == main_path and it.lnum == 1 and it.type == 'W'
    and it.text:find('[unused] unused local', 1, true) then found_code_w = true end
  if file == w3u_path and it.type == 'E'
    and it.text:find('[limit] war3map.w3u h000.uhpm: too high', 1, true) then found_obj = true end
  if file == slk_path and it.lnum == 2 and it.col == 3 and it.type == 'E'
    and it.text:find('[slk] bad cell', 1, true) then found_slk_e = true end
  if file == slk_path and it.lnum == 1 and it.type == 'W'
    and it.text:find('[slk] [duplicate] cell set twice', 1, true) then found_slk_w = true end
  if file == w3u_path and it.type == 'W'
    and it.text:find('missing model: Units\\Orc\\Grunt\\Grunt.mdx', 1, true) then found_asset = true end
end
check(found_code_e and found_code_w, 'preflight: code_check issues mapped to quickfix')
check(found_obj, 'preflight: obj_check issue mapped to quickfix')
check(found_slk_e and found_slk_w, 'preflight: slk_lint error and warning mapped to quickfix')
check(found_asset, 'preflight: missing asset mapped to quickfix warning')
local report = float_text()
check(report:find('Build: OK', 1, true) ~= nil
  and report:find('Code: 1 error(s), 1 warning(s)', 1, true) ~= nil
  and report:find('Objects: 1 file(s), 1 error(s), 0 warning(s)', 1, true) ~= nil
  and report:find('SLK: 1 file(s), 1 error(s), 1 warning(s)', 1, true) ~= nil
  and report:find('Assets: 4 checked, 1 missing', 1, true) ~= nil
  and report:find('Total: 3 error(s), 3 warning(s)', 1, true) ~= nil,
  'preflight: report float lists each step and totals: ' .. report:gsub('\n', ' | '):sub(1, 260))
check(notified('preflight: 3 error(s), 3 warning(s)'), 'preflight: summary notification')
close_floats()

-- Clean run with --no-build and --errors.
vim.fn.delete(w3u_path)
vim.fn.delete(slk_path)
build_calls, tool_calls, notifications = {}, {}, {}
project.run_wc3 = function(args)
  _ = args
  error('build must not run with --no-build')
end
agent.call_tool = function(name, args, opts, cb)
  _ = opts
  tool_calls[#tool_calls + 1] = { name = name, args = vim.deepcopy(args) }
  if name == 'code_check' then
    return cb({ total = 0, problems = {} }, nil)
  elseif name == 'game_missing' then
    return cb({ checked = 0, missing = {} }, nil)
  end
  return cb(nil, 'unexpected ' .. name)
end
preflight.run({ '--no-build', '--errors' })
local clean_names = {}
for _, c in ipairs(tool_calls) do clean_names[c.name] = c end
check(#build_calls == 0 and clean_names.obj_check == nil and clean_names.slk_lint == nil,
  'preflight: --no-build skips build; no object/slk files skip their tools')
check(clean_names.code_check.args.errors == true,
  'preflight: --errors is forwarded to code_check')
local clean = float_text()
check(#vim.fn.getqflist() == 0
  and clean:find('Build: skipped (--no-build)', 1, true) ~= nil
  and clean:find('Code: 0 error(s), 0 warning(s)', 1, true) ~= nil
  and clean:find('Objects: no object data files found in the map roots', 1, true) ~= nil
  and clean:find('SLK: no .slk files in the project', 1, true) ~= nil
  and clean:find('Assets: 0 checked, 0 missing', 1, true) ~= nil
  and clean:find('Preflight clean.', 1, true) ~= nil,
  'preflight: clean report and empty quickfix')
check(notified('preflight clean'), 'preflight: clean notification')
close_floats()

-- Build failure with --build=Release parses build output into quickfix.
build_calls, tool_calls, notifications = {}, {}, {}
project.run_wc3 = function(args, opts, cb)
  build_calls[#build_calls + 1] = { args = vim.deepcopy(args), opts = opts }
  cb({ code = 2, out = '', err = 'src/main.j:5:2: error: boom\n' })
end
agent.call_tool = function(name, args, opts, cb)
  _ = opts
  tool_calls[#tool_calls + 1] = { name = name, args = vim.deepcopy(args) }
  if name == 'code_check' then return cb({ total = 0, problems = {} }, nil) end
  if name == 'game_missing' then return cb({ checked = 0, missing = {} }, nil) end
  return cb(nil, 'unexpected ' .. name)
end
preflight.run({ '--build=Release' })
local bqf = vim.fn.getqflist()
check(#build_calls == 1 and table.concat(build_calls[1].args, ' ') == 'build --project ' .. dir .. ' Release',
  'preflight: --build=Release selects the build')
check(#bqf == 1 and name_of(bqf[1]) == main_path and bqf[1].lnum == 5
  and bqf[1].col == 2 and bqf[1].type == 'E'
  and bqf[1].text:find('error: boom', 1, true) ~= nil,
  'preflight: build error line becomes quickfix entry')
local breport = float_text()
check(breport:find('Build: script errors (1 issue(s))', 1, true) ~= nil
  and breport:find('Total: 1 error(s), 0 warning(s)', 1, true) ~= nil,
  'preflight: build failure summarized in report')
check(notified('preflight: 1 error(s), 0 warning(s)'), 'preflight: failure notification')
close_floats()

-- UjAPI/AngelScript step: missing includes, stray .as, missing natives and
-- partial UjAPI folder warnings.
local asdir = dir .. '/asproj'
vim.fn.mkdir(asdir .. '/src', 'p')
local as_manifest = asdir .. '/wc3.bni'
util.write_file(as_manifest, table.concat({
  '[code]', 'sources=src', '',
  '[build]', 'script=as', '',
  '[test]', 'ujapi=1', '',
  '[as]', 'natives=AS\\Native\\UjAPI.j', '',
}, '\n'))
local as_entry = asdir .. '/src/war3map.as'
util.write_file(as_entry, '#include "missing.as"\nvoid main() {}\n')
local as_stray = asdir .. '/src/extra.as'
util.write_file(as_stray, 'void extra() {}\n')
local partial_uj = dir .. '/uj_partial'
vim.fn.mkdir(partial_uj, 'p')
util.write_file(partial_uj .. '/UjAPI.dll', 'dll')
require('neowar').setup({ bin = bin, lazy = true, warraft_url = false, ujapi = partial_uj })
build_calls, tool_calls, notifications = {}, {}, {}
project.run_wc3 = function(args)
  _ = args
  error('build must not run with --no-build')
end
local game_find_call = nil
agent.call_tool = function(name, args, opts, cb)
  _ = opts
  tool_calls[#tool_calls + 1] = { name = name, args = vim.deepcopy(args) }
  if name == 'code_check' then
    return cb({ total = 0, problems = {} }, nil)
  elseif name == 'game_missing' then
    return cb({ checked = 0, missing = {} }, nil)
  elseif name == 'game_find' then
    game_find_call = vim.deepcopy(args)
    return cb({ files = {
      { path = 'AS\\Native\\UjAPI.j', found = false },
      { path = 'Scripts\\common.ai', found = true },
    } }, nil)
  end
  return cb(nil, 'unexpected ' .. name)
end
preflight.run({ asdir, '--no-build' })
local aqf = vim.fn.getqflist()
local function qf_has(pat, typ, want_file)
  for _, it in ipairs(aqf) do
    local f = name_of(it)
    if (not typ or it.type == typ) and it.text:find(pat, 1, true)
      and (not want_file or f == want_file) then return true end
  end
  return false
end
check(game_find_call and game_find_call.project == as_manifest
  and game_find_call.names[1] == 'AS\\Native\\UjAPI.j',
  'preflight: calls game_find for [as] natives files')
check(qf_has('missing #include "missing.as"', 'E', as_entry),
  'preflight: missing AS include is an error in quickfix')
check(qf_has('not included by any war3map.as entry', 'W', as_stray),
  'preflight: stray .as file is a warning')
check(qf_has('no UjAPI.mpq', 'W', as_manifest)
  and qf_has('no Modules/AngelScript.dll', 'W', as_manifest),
  'preflight: partial UjAPI folder warnings added to quickfix')
check(qf_has('AS\\Native\\UjAPI.j not found', 'W', as_manifest),
  'preflight: missing AS natives file warning')
local arep = float_text()
check(arep:find('UjAPI/AngelScript:', 1, true) ~= nil
  and arep:find('script=as', 1, true) ~= nil
  and arep:find('ujapi=1', 1, true) ~= nil
  and arep:find('1 error(s), 4 warning(s)', 1, true) ~= nil,
  'preflight: report shows UjAPI/AngelScript step and counts: ' .. arep:gsub('\n', ' | '):sub(1, 260))
close_floats()

-- Game folder UjAPI marking.
local game = require('neowar.game')
local gdir = dir .. '/game_uj'
vim.fn.mkdir(gdir .. '/Modules', 'p')
util.write_file(gdir .. '/UjAPI.mpq', 'mpq')
util.write_file(gdir .. '/Modules/AngelScript.dll', 'as')
local gf = game.ujapi_flags(gdir)
check(gf.any and gf.mpq and gf.module and not gf.dll and game.is_ujapi_folder(gdir),
  'game: detects UjAPI files in a game folder')
local grender = table.concat(game.format_result({ folder = gdir, version = '1.26', runs = nil }), '\n')
check(grender:find('UjAPI: UjAPI.mpq, Modules/AngelScript.dll', 1, true) ~= nil,
  'game: format_result shows UjAPI files')

project.run_wc3 = orig_run
agent.call_tool = orig_call
vim.fn.delete(dir, 'rf')
finish()
