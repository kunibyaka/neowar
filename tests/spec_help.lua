-- :Wc3Help contextual cheatsheet: code, project, trigger views,
-- object/SLK/AI editors, scenario/WTS/object files and described maps.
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
require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local help = require('neowar.help')

local function finish()
  if failures > 0 then
    io.write(('spec_help: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_help: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=src\n')
util.write_file(dir .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))
local text = table.concat(help.lines(0), '\n')
check(text:find('WC3 Help', 1, true) ~= nil, 'help: title')
check(text:find(dir, 1, true) ~= nil, 'help: project root shown')
check(text:find(':Wc3Fix', 1, true) ~= nil and text:find(':Wc3Build', 1, true) ~= nil
  and text:find(':Wc3Diagnostics', 1, true) ~= nil and text:find(':Wc3Grep', 1, true) ~= nil,
  'help: code commands listed')
check(text:find(':Wc3ObjectEditor', 1, true) == nil, 'help: unrelated object commands not listed for code')
check(text:find(':Wc3Pick', 1, true) ~= nil and text:find(':Wc3Help', 1, true) ~= nil,
  'help: generic commands listed')

-- Trigger view context: static keys plus described buffer mappings.
local view = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(view, 'wc3view://' .. dir .. '/src/main.j')
vim.bo[view].filetype = 'text'
vim.keymap.set('n', '<leader>z', function() end, { buffer = view, desc = 'custom probe mapping' })
local vtext = table.concat(help.lines(view), '\n')
check(vtext:find('Trigger view keys', 1, true) ~= nil and vtext:find('gc', 1, true) ~= nil,
  'help: trigger view keys')
check(vtext:find(':Wc3TriggerView', 1, true) ~= nil
  and vtext:find(':Wc3ShowJass', 1, true) ~= nil,
  'help: trigger commands')
check(vtext:find('custom probe mapping', 1, true) ~= nil, 'help: described buffer-local mapping')

local tree = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(tree, 'wc3tree://' .. dir .. '/src/main.j')
local ttext = table.concat(help.lines(tree), '\n')
check(ttext:find('Trigger tree keys', 1, true) ~= nil
  and ttext:find('nc', 1, true) ~= nil and ttext:find('nt', 1, true) ~= nil,
  'help: trigger tree keys')

local ai = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(ai, 'wc3ai://' .. dir .. '/root/war3map.wai')
local atext = table.concat(help.lines(ai), '\n')
check(atext:find('AI editor keys', 1, true) ~= nil
  and atext:find(':Wc3AiEditor', 1, true) ~= nil
  and atext:find(':Wc3AiScript', 1, true) ~= nil,
  'help: AI editor keys and commands')

local field = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(field, 'wc3field://' .. dir .. '/root/war3map.w3u#hfoo')
local ftext = table.concat(help.lines(field), '\n')
check(ftext:find('Object field editor keys', 1, true) ~= nil
  and ftext:find(':Wc3ObjectEditor', 1, true) ~= nil,
  'help: object field editor keys and commands')

local slk = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(slk, 'wc3slk://' .. dir .. '/root/units.slk')
local stext = table.concat(help.lines(slk), '\n')
check(stext:find('SLK table keys', 1, true) ~= nil
  and stext:find(':Wc3SlkTable', 1, true) ~= nil,
  'help: SLK table keys and commands')

-- Filetype contexts.
local ft_seq = 0
local function ft_text(name, ft)
  ft_seq = ft_seq + 1
  local b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(b, dir .. '/' .. ft_seq .. '-' .. name)
  vim.bo[b].filetype = ft
  return table.concat(help.lines(b), '\n')
end
check(ft_text('wc3.bni', 'bni'):find(':Wc3ProjectSettings', 1, true) ~= nil
  and ft_text('wc3.bni', 'bni'):find(':Wc3ChooseGame', 1, true) ~= nil,
  'help: bni context has project settings')
check(ft_text('x.trg', 'trg'):find(':Wc3TriggerView', 1, true) ~= nil
  and ft_text('x.trg', 'trg'):find(':Wc3TakeCodeOut', 1, true) ~= nil,
  'help: trg context has trigger commands')
check(ft_text('x.wts', 'wts'):find(':Wc3Wts', 1, true) ~= nil,
  'help: wts context has :Wc3Wts')
check(ft_text('x.scenario', 'wc3-scenario'):find(':Wc3GamePlay', 1, true) ~= nil,
  'help: scenario context has :Wc3GamePlay')
check(ft_text('x.w3u', 'w3u'):find(':Wc3ObjectEditor', 1, true) ~= nil,
  'help: object file context has object commands')

-- The command opens the help float.
vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))
require('neowar.commands').help()
local found_float = false
for _, win in ipairs(vim.api.nvim_list_wins()) do
  local cfg = vim.api.nvim_win_get_config(win)
  if cfg.relative ~= '' then
    local b = vim.api.nvim_win_get_buf(win)
    local txt = table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
    if txt:find('WC3 Help', 1, true) then found_float = true end
  end
end
check(found_float, ':Wc3Help opens the help float')

vim.fn.delete(dir, 'rf')
finish()
