-- Phase-2 spec: SLK table edit, trigger view (toggle/param/tree move),
-- storage list/open, extract triggers. Env: NEOWAR_TEST_BIN (required),
-- NEOWAR_TEST_GAME (trigger/storage/extract checks need it),
-- NEOWAR_FIXTURE (required, made by run.sh).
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
local game = os.getenv('NEOWAR_TEST_GAME')
local has_game = game ~= nil and game ~= ''

-- Stubs for the dialogs (restored nowhere: the spec owns the session).
local input_answer = nil
local select_pick = nil
vim.ui.input = function(opts, cb)
  if input_answer ~= nil then
    local v = input_answer
    input_answer = nil
    return cb(v)
  end
  cb(opts.default)
end
vim.ui.select = function(items, opts, cb)
  if select_pick then
    for _, it in ipairs(items) do
      local label = type(it) == 'string' and it or it.label
      if label == select_pick or label:find(select_pick, 1, true) then
        return cb(it)
      end
    end
  end
  cb(items[1])
end

require('neowar').setup({
  bin = bin,
  lazy = false,
  warraft_url = false,
  rename_warn_in_maps = false,
})

local util = require('neowar.util')
local server = require('neowar.server')
local commands = require('neowar.commands')
local CR = vim.api.nvim_replace_termcodes('<CR>', true, false, true)

local function buf_text(path)
  local b = vim.fn.bufnr(path)
  if b == -1 then
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      local _, p = util.id_and_path(vim.api.nvim_buf_get_name(buf))
      if p == path then b = buf break end
    end
  end
  if b == -1 then return '' end
  return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n')
end

-- ------------------------------------------------------------ SLK
vim.cmd.edit(vim.fn.fnameescape(fixture .. '/src/sample.slk'))
commands.slk_table()
local slk_ok = vim.wait(15000, function()
  return vim.api.nvim_buf_get_name(0):sub(1, 9) == 'wc3slk://'
    and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('hfoo', 1, true) ~= nil
end, 25, false)
check(slk_ok, 'SLK table shows cells')
vim.api.nvim_win_set_cursor(0, { 4, 12 }) -- row 2, column B (420)
input_answer = '430'
vim.api.nvim_feedkeys(CR, 'tx', false)
local slk_edited = vim.wait(15000, function()
  return buf_text(fixture .. '/src/sample.slk'):find('430', 1, true) ~= nil
end, 25, false)
check(slk_edited, 'SLK cell edit writes the text (430)')
vim.cmd('bwipeout!')

if not has_game then
  io.write('skip: game-dependent phase2 checks (NEOWAR_TEST_GAME unset)\n')
  server.stop()
  require('neowar.modelbackend').stop()
  if failures > 0 then os.exit(1) end
  io.write('spec_phase2: OK\n')
  io.flush()
  os.exit(0)
end

-- ------------------------------------------------------------ trigger view (.trg)
vim.cmd.edit(vim.fn.fnameescape(fixture .. '/src/trig.trg'))
commands.trigger_view()
local view_ok = vim.wait(20000, function()
  return vim.api.nvim_buf_get_name(0):sub(1, 10) == 'wc3view://'
    and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('Hello', 1, true) ~= nil
end, 25, false)
check(view_ok, 'trigger view renders the action')
local hello_line, hello_col = nil, nil
for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
  local s = l:find('Hello', 1, true)
  if s then hello_line, hello_col = i, s + 1 break end
end
check(hello_line ~= nil, 'found the Hello value in the view')
if hello_line then
  vim.api.nvim_win_set_cursor(0, { hello_line, hello_col })
  select_pick = 'Value'
  input_answer = 'World'
  vim.api.nvim_feedkeys(CR, 'tx', false)
  select_pick = nil
end
local param_ok = vim.wait(20000, function()
  return buf_text(fixture .. '/src/trig.trg'):find('"World"', 1, true) ~= nil
end, 25, false)
check(param_ok, 'param edit writes "World"')
-- Toggle the same line off (wait for the view to re-render first).
local now_line = nil
vim.wait(10000, function()
  for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if l:find('World', 1, true) then now_line = i return true end
  end
  return false
end, 25, false)
if now_line then
  vim.api.nvim_win_set_cursor(0, { now_line, 0 })
  vim.api.nvim_feedkeys('e', 'tx', false)
end
local toggled = vim.wait(15000, function()
  return buf_text(fixture .. '/src/trig.trg'):find('>!action', 1, true) ~= nil
end, 25, false)
check(toggled, 'toggle disables the action')
vim.cmd('bwipeout!')

-- ------------------------------------------------------------ .wtg tree + move
local function to_bytes(name, text)
  local args = server.wait_for(function(cb) server.objects(1, name, text, cb) end)
  return args and args[2], args and args[1]
end
local function trig_block(n)
  return table.concat({
    '[trigger]', 'name="' .. n .. '"', 'category=0', 'enabled=1',
    'event=MapInitializationEvent()',
    'action=DisplayTextToForce(GetPlayersAll(), "' .. n .. '")', '',
  }, '\n')
end
local move_wtg = fixture .. '/src/move.wtg'
local move_bin, move_err = to_bytes(move_wtg,
  '[wtg]\nversion=7\n\n[category]\nindex=0\nname="Init"\n\n'
  .. trig_block('Alpha') .. trig_block('Beta') .. trig_block('Gamma'))
check(move_bin ~= nil, 'move fixture built (' .. tostring(move_err) .. ')')
if move_bin then util.write_file(move_wtg, move_bin) end

vim.cmd.edit('wc3obj://' .. move_wtg)
commands.trigger_view({ path = move_wtg })
local tree_buf = nil
local tree_ok = vim.wait(20000, function()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):sub(1, 10) == 'wc3tree://'
      and table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n'):find('Beta', 1, true) then
      tree_buf = b
      return true
    end
  end
  return false
end, 25, false)
check(tree_ok, 'wtg tree shows the triggers')
if tree_buf then
  local win = vim.fn.bufwinid(tree_buf)
  vim.api.nvim_set_current_win(win)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(tree_buf, 0, -1, false)) do
    if l:find('Beta', 1, true) then vim.api.nvim_win_set_cursor(win, { i, 0 }) break end
  end
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<M-k>', true, false, true), 'tx', false)
end
local moved = vim.wait(20000, function()
  local text = buf_text(move_wtg)
  local a, b = text:find('Alpha', 1, true), text:find('Beta', 1, true)
  return a ~= nil and b ~= nil and b < a
end, 25, false)
check(moved, 'tree move-up swaps Beta before Alpha')
vim.cmd('bwipeout!')

-- ------------------------------------------------------------ storage
local listed, list_done = nil, false
require('neowar.modelbackend').list(fixture .. '/wc3.bni', '', function(names, err)
  listed = names
  list_done = true
  _ = err
end)
vim.wait(60000, function() return list_done end, 50, false)
check(listed ~= nil and #listed > 1000, 'storage lists game files')
local has_common = false
for _, n in ipairs(listed or {}) do
  if n:find('common%.j$') then has_common = true break end
end
check(has_common, 'storage includes Scripts/common.j')

require('neowar.storage').open_file(fixture .. '/wc3.bni', '', 'Scripts\\common.j', 'open')
local game_ok = vim.wait(20000, function()
  return vim.api.nvim_buf_get_name(0):sub(1, 10) == 'wc3game://'
    and vim.bo.filetype == 'jass'
end, 25, false)
check(game_ok, 'storage opens common.j as a wc3game buffer')
vim.cmd('bwipeout!')

-- ------------------------------------------------------------ extract
local ex = fixture .. '/extract'
vim.fn.mkdir(ex .. '/root', 'p')
vim.fn.mkdir(ex .. '/src', 'p')
util.write_file(ex .. '/wc3.bni', table.concat({
  '[project]', 'game=' .. tostring(game), '',
  '[code]', 'sources=src', '',
  '[map]', 'root=root', '',
}, '\n'))
local ex_wtg_bin = to_bytes(ex .. '/root/war3map.wtg',
  '[wtg]\nversion=7\n\n[category]\nindex=0\nname="Init"\n\n' .. trig_block('Spawn'))
local ex_wct_bin = to_bytes(ex .. '/root/war3map.wct',
  '// @wct version=1\n// @wct comment ""\n// @wct header\n\n// @wct trigger none\n')
if ex_wtg_bin then util.write_file(ex .. '/root/war3map.wtg', ex_wtg_bin) end
if ex_wct_bin then util.write_file(ex .. '/root/war3map.wct', ex_wct_bin) end
select_pick = 'Convert to JASS'
commands.extract_triggers({ path = ex .. '/root/war3map.wtg' })
select_pick = nil
local extracted = vim.wait(60000, function()
  return vim.uv.fs_stat(ex .. '/triggers/_triggers.j') ~= nil
end, 250, false)
check(extracted, 'extract writes _triggers.j')
check(vim.uv.fs_stat(ex .. '/root/war3map.wtg') == nil, 'extract moves war3map.wtg away')
check((util.read_file(ex .. '/wc3.bni') or ''):find('triggers', 1, true) ~= nil,
  'extract adds sources=triggers')

server.stop()
require('neowar.modelbackend').stop()
if failures > 0 then
  io.write(('spec_phase2: %d failure(s)\n'):format(failures))
  io.flush()
  os.exit(1)
end
io.write('spec_phase2: OK\n')
io.flush()
os.exit(0)
