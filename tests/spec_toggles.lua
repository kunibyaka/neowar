-- Runtime toggles for build_on_save / build_on_external_change and
-- their statusline/status indicators.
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

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local cfg = require('neowar.config').get()
local commands = require('neowar.commands')
local neowar = require('neowar')

local function finish()
  if failures > 0 then
    io.write(('spec_toggles: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_toggles: OK\n')
  io.flush()
  os.exit(0)
end

check(vim.fn.exists(':Wc3ToggleBuildOnSave') == 2, ':Wc3ToggleBuildOnSave registered')
check(vim.fn.exists(':Wc3ToggleWatch') == 2, ':Wc3ToggleWatch registered')
check(cfg.build_on_save == false and cfg.build_on_external_change == false,
  'defaults are off')
check(neowar.statusline() == '', 'statusline empty with server off and both off')

-- build on save toggles config, autocmd group and statusline.
check(commands.toggle_build_on_save() == true, 'toggle_build_on_save: goes on')
check(cfg.build_on_save == true, 'toggle_build_on_save: config updated')
local ok_au, au = pcall(vim.api.nvim_get_autocmds, { group = 'neowar-build-on-save', event = 'BufWritePost' })
check(ok_au and #au >= 1, 'toggle_build_on_save: BufWritePost autocmd registered')
check(neowar.status().build_on_save == true, 'status(): build_on_save true')
check(neowar.statusline():find('save', 1, true) ~= nil,
  'statusline: shows save (got ' .. neowar.statusline() .. ')')
local st_text = {}
commands.status()
check(commands.toggle_build_on_save(false) == false, 'toggle_build_on_save: force off')
check(cfg.build_on_save == false, 'toggle_build_on_save: config off')
local still = pcall(vim.api.nvim_get_autocmds, { group = 'neowar-build-on-save' })
check(not still, 'toggle_build_on_save: autocmd group removed')
check(neowar.statusline() == '', 'statusline: empty again after save off')
_ = st_text

-- external watch toggles config, lsp hook and statusline.
check(commands.toggle_watch_build() == true, 'toggle_watch_build: goes on')
check(cfg.build_on_external_change == true, 'toggle_watch_build: config updated')
check(type(require('neowar.lsp').on_file_hook) == 'function',
  'toggle_watch_build: on_file_hook installed')
check(neowar.status().build_on_external_change == true, 'status(): watch true')
check(neowar.statusline():find('watch', 1, true) ~= nil,
  'statusline: shows watch (got ' .. neowar.statusline() .. ')')
check(commands.toggle_watch_build() == false, 'toggle_watch_build: goes off')
check(cfg.build_on_external_change == false, 'toggle_watch_build: config off')
check(require('neowar.lsp').on_file_hook == nil, 'toggle_watch_build: hook removed')
check(neowar.statusline() == '', 'statusline: empty after watch off')

-- Both on at once.
commands.toggle_build_on_save(true)
commands.toggle_watch_build(true)
local both = neowar.statusline()
check(both:find('save', 1, true) ~= nil and both:find('watch', 1, true) ~= nil,
  'statusline: shows both save and watch (' .. both .. ')')
commands.toggle_build_on_save(false)
commands.toggle_watch_build(false)

finish()
