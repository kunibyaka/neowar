-- :Wc3Ujapi, :Wc3UjapiInstall and UjAPI detection.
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
local ujapi = require('neowar.ujapi')
local project = require('neowar.project')
local commands = require('neowar.commands')

local function finish()
  if failures > 0 then
    io.write(('spec_ujapi: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_ujapi: OK\n')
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
vim.fn.mkdir(dir, 'p')
local full = dir .. '/ujapi_full'
local partial = dir .. '/ujapi_partial'
vim.fn.mkdir(full .. '/Modules', 'p')
vim.fn.mkdir(partial, 'p')
util.write_file(full .. '/UjAPI.dll', 'dll-bytes')
util.write_file(full .. '/UjAPI.mpq', 'mpq-bytes')
util.write_file(full .. '/Modules/AngelScript.dll', 'as-dll-bytes')
util.write_file(partial .. '/UjAPI.dll', 'partial-dll')

-- Project with AS build, UjAPI enabled, natives and .as files.
local proj = dir .. '/proj'
vim.fn.mkdir(proj .. '/src', 'p')
local manifest_path = proj .. '/wc3.bni'
util.write_file(manifest_path, table.concat({
  '[code]', 'sources=src', '',
  '[build]', 'script=as', '',
  '[test]', 'ujapi=1', '',
  '[as]', 'natives=AS\\Native\\common.j', '',
}, '\n'))
util.write_file(proj .. '/src/war3map.as',
  '#include "helper.as"\nvoid main() {}\n')
util.write_file(proj .. '/src/helper.as', 'void helper() {}\n')

-- Full UjAPI folder via config.ujapi; project inspection/report.
require('neowar').setup({ bin = bin, lazy = true, warraft_url = false, ujapi = full })
local env = ujapi.env()
check(env and env.WC3_UJAPI == full, 'env: config.ujapi resolves WC3_UJAPI')
check(project.ujapi_env() and project.ujapi_env().WC3_UJAPI == full,
  'project.ujapi_env delegates to the UjAPI resolver')
local info = ujapi.inspect(manifest_path)
check(info.found == full and info.source == 'config.ujapi',
  'inspect: finds the configured UjAPI folder')
check(#info.files == 3 and info.files[1].present and info.files[2].present
  and info.files[3].present, 'inspect: required files all present')
check(info.project and info.project.script_as and info.project.ujapi
  and info.project.as_natives[1] == 'AS\\Native\\common.j',
  'inspect: reads build script=as, test ujapi=1 and [as] natives')
check(#info.project.as_files == 2 and #info.project.entries == 1
  and info.project.entries[1] == 'src/war3map.as',
  'inspect: finds .as files and the war3map.as entry')
check(#info.warnings == 0,
  'inspect: no warnings for a configured AS/UjAPI project (' .. vim.inspect(info.warnings) .. ')')

notifications = {}
commands.ujapi({ proj })
local rep = float_text()
check(rep:find('WC3 UjAPI', 1, true) ~= nil
  and rep:find('UjAPI folder: ' .. full .. '  (config.ujapi)', 1, true) ~= nil
  and rep:find('UjAPI.dll', 1, true) ~= nil and rep:find('ok', 1, true) ~= nil
  and rep:find('build scripts: (default)=as', 1, true) ~= nil
  and rep:find('[test] ujapi:  1', 1, true) ~= nil
  and rep:find('src/war3map.as', 1, true) ~= nil
  and rep:find('No UjAPI/AngelScript warnings.', 1, true) ~= nil,
  'status: float shows folder, files, project settings and no warnings')
close_floats()

-- Partial folder + mismatched project: warnings and missing files.
require('neowar').setup({ bin = bin, lazy = true, warraft_url = false, ujapi = partial })
local badproj = dir .. '/badproj'
vim.fn.mkdir(badproj .. '/src', 'p')
local bad_manifest = badproj .. '/wc3.bni'
util.write_file(bad_manifest, '[code]\nsources=src\n\n[build]\nscript=as\n')
util.write_file(badproj .. '/src/foo.as', 'void foo() {}\n')
local binfo = ujapi.inspect(bad_manifest)
local function has_warning(list, pat)
  for _, w in ipairs(list) do if w:find(pat, 1, true) then return true end end
  return false
end
check(binfo.found == partial and not binfo.files[2].present and not binfo.files[3].present,
  'inspect: reports missing UjAPI.mpq and AngelScript.dll')
check(has_warning(binfo.warnings, 'no UjAPI.mpq')
  and has_warning(binfo.warnings, 'no Modules/AngelScript.dll')
  and has_warning(binfo.warnings, 'script=as')
  and has_warning(binfo.warnings, 'no war3map.as entry'),
  'inspect: warns about missing files, ujapi flag and war3map.as entry')
local badrep = table.concat(ujapi.report_lines(binfo), '\n')
check(badrep:find('UjAPI.mpq', 1, true) ~= nil
  and badrep:find('MISSING', 1, true) ~= nil
  and badrep:find('Warnings:', 1, true) ~= nil,
  'report: shows MISSING files and warnings block')
local summary = table.concat(ujapi.summary_lines(binfo), '\n')
check(summary:find('ujapi:', 1, true) ~= nil and summary:find('scripts: (default)=as', 1, true) ~= nil
  and summary:find('warning:', 1, true) ~= nil,
  'summary: concise lines for ProjectInfo/Status')

-- project_info float includes the UjAPI/AngelScript section.
commands.project_info(proj)
local pinfo = ''
vim.wait(15000, function()
  pinfo = float_text()
  return pinfo:find('UjAPI / AngelScript:', 1, true) ~= nil
end, 20, false)
check(pinfo:find('UjAPI / AngelScript:', 1, true) ~= nil
  and pinfo:find('ujapi:', 1, true) ~= nil
  and pinfo:find('scripts: (default)=as', 1, true) ~= nil,
  ':Wc3ProjectInfo shows UjAPI/AngelScript state: ' .. pinfo:gsub('\n', ' | '):sub(1, 200))
close_floats()

-- Install: copy files to ~/.wc3/ujapi (HOME overridden to a temp dir).
local old_home = vim.env.HOME
local home = dir .. '/home'
vim.fn.mkdir(home, 'p')
vim.env.HOME = home
notifications = {}
local res, err = ujapi.install(full)
check(res ~= nil and res.dest == home .. '/.wc3/ujapi'
  and #res.copied == 3 and #res.missing == 0,
  'install: copies all three files into ~/.wc3/ujapi (' .. tostring(err) .. ')')
check(util.read_file(home .. '/.wc3/ujapi/UjAPI.dll') == 'dll-bytes'
  and util.read_file(home .. '/.wc3/ujapi/Modules/AngelScript.dll') == 'as-dll-bytes',
  'install: files land with nested Modules/AngelScript.dll')
local res2 = ujapi.install(full)
check(res2 and #res2.copied == 0 and #res2.kept == 3,
  'install: second run keeps up-to-date files')
notifications = {}
local partial_res = ujapi.install_command({ partial })
check(partial_res and #partial_res.copied == 1 and #partial_res.missing == 2
  and notified('missing: UjAPI.mpq, Modules/AngelScript.dll'),
  'install command: reports missing source files')
vim.env.HOME = old_home

-- Default candidates include $WC3_UJAPI and ~/.wc3/ujapi.
local old_env = vim.env.WC3_UJAPI
vim.env.WC3_UJAPI = full
local old_home2 = vim.env.HOME
vim.env.HOME = home
require('neowar').setup({ bin = bin, lazy = true, warraft_url = false, ujapi = nil })
local srcs = {}
for _, c in ipairs(ujapi.candidates()) do srcs[c.source] = c.path end
check(srcs['$WC3_UJAPI'] == vim.fs.normalize(full)
  and srcs['~/.wc3/ujapi'] == vim.fs.normalize(home .. '/.wc3/ujapi'),
  'candidates: $WC3_UJAPI and ~/.wc3/ujapi are included')
vim.env.WC3_UJAPI = old_env
vim.env.HOME = old_home2

-- checkhealth runs with the UjAPI section.
local ok_h, herr = pcall(function() require('neowar.health').check() end)
check(ok_h, ':checkhealth runs with UjAPI checks (' .. tostring(herr) .. ')')

vim.fn.delete(dir, 'rf')
finish()
