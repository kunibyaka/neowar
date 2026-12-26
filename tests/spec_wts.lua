-- :Wc3Wts string table picker: target resolution, labels/preview and
-- opening the .wts at the picked STRING (real `wc3 tool wts_list`).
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
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end
local notifications = {}
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local server = require('neowar.server')
local wts = require('neowar.wts')

local function finish()
  if failures > 0 then
    io.write(('spec_wts: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_wts: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=src\n\n[map]\nroot=root\n')
util.write_file(dir .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
local wts_path = dir .. '/root/war3map.wts'
util.write_file(wts_path, table.concat({
  'STRING 3',
  '// Units: h000',
  '{',
  'Keeper of the Grove',
  '}',
  '',
  'STRING 12',
  '{',
  'Second line',
  '}',
  '',
}, '\n'))

-- Pure label/preview helpers and target resolution.
local e3 = { id = 3, comments = { '// Units: h000' }, text = 'Keeper of the Grove', length = 19 }
local e12 = { id = 12, comments = {}, text = 'Second line\nmore', length = 16 }
check(wts._trigstr(3) == 'TRIGSTR_003' and wts._trigstr(12) == 'TRIGSTR_012',
  'TRIGSTR formatting pads to three digits')
local label = wts._entry_label(e3)
check(label:find('TRIGSTR_003', 1, true) ~= nil and label:find('Keeper of the Grove', 1, true) ~= nil
  and label:find('Units: h000', 1, true) ~= nil,
  'label: number, comment/origin and text')
local pv = table.concat(wts._entry_preview(e12), '\n')
check(pv:find('Second line', 1, true) ~= nil and pv:find('more', 1, true) ~= nil
  and pv:find('STRINGS', 1, true) == nil and pv:find('STRING 12', 1, true) ~= nil,
  'preview: full string text and numbering')
local mkmap = dir .. '/dummy.w3x'
util.write_file(mkmap, 'x')
local resolved = wts.resolve_target(mkmap)
check(resolved and resolved.archive == mkmap, 'resolve_target: a .w3x is an archive')

if server.find_cli() then
  -- Explicit .wts path + query via the real wc3 tool wts_list.
  select_log, select_queue, notifications = {}, { 'TRIGSTR_003' }, {}
  wts.open({ wts_path, 'Keeper' })
  local picked = vim.wait(10000, function() return #select_log > 0 end, 25, false)
  check(picked, 'wts_list: picker opened for an explicit .wts')
  local items = select_log[1] and select_log[1].items or {}
  local str_item = nil
  for _, it in ipairs(items) do
    if type(it) == 'table' then str_item = it end
  end
  check(#items == 2 and str_item and str_item.id == 3,
    'wts_list: contains query filters to string 3 (plus edit action)')
  local s_opts = select_log[1] and select_log[1].opts or {}
  local preview_text = table.concat(s_opts.preview(str_item), '\n')
  check(preview_text:find('Units: h000', 1, true) ~= nil
    and preview_text:find('Keeper of the Grove', 1, true) ~= nil,
    'wts_list: preview shows comment/origin and text')
  check(vim.api.nvim_buf_get_name(0) == wts_path, 'Enter: opens the .wts file')
  check(vim.api.nvim_win_get_cursor(0)[1] == 1,
    'Enter: jumps to the STRING line (got ' .. vim.api.nvim_win_get_cursor(0)[1] .. ')')

  -- Project resolution (current buffer inside the project) with no path arg.
  select_log, select_queue = {}, { 'TRIGSTR_012' }
  vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))
  vim.cmd.edit(vim.fn.fnameescape(wts_path))
  vim.cmd('bwipeout!')
  vim.cmd.edit(vim.fn.fnameescape(dir .. '/src/main.j'))
  wts.open({})
  local picked2 = vim.wait(10000, function() return #select_log > 0 end, 25, false)
  check(picked2, 'project resolution: picker opened from a project buffer')
  items = select_log[1] and select_log[1].items or {}
  check(#items == 3, 'project resolution: lists both strings + edit action (got ' .. #items .. ')')
  check(vim.api.nvim_buf_get_name(0) == wts_path, 'project resolution: opens root/war3map.wts')
  local cur = vim.api.nvim_win_get_cursor(0)[1]
  check(cur == 7, 'project resolution: jumps to STRING 12 (got line ' .. cur .. ')')
  -- Edit a string through the wts_set action buffer.
  select_log, select_queue = {}, { 'Edit a string', 'TRIGSTR_012' }
  wts.open({ wts_path })
  local ebuf = vim.fn.bufnr('wc3wts://' .. wts_path .. '#12')
  local edit_ready = vim.wait(10000, function()
    ebuf = vim.fn.bufnr('wc3wts://' .. wts_path .. '#12')
    return ebuf ~= -1
  end, 25, false)
  check(edit_ready, 'edit: editor buffer opens via the wts_set action')
  if edit_ready then
    check(vim.bo[ebuf].filetype == 'wts', 'edit: editor filetype is wts')
    local init_lines = vim.api.nvim_buf_get_lines(ebuf, 0, -1, false)
    check(init_lines[1] == 'Second line', 'edit: full text loaded via wts_get')
    check(vim.api.nvim_get_current_buf() == ebuf, 'edit: editor buffer is focused')
    vim.api.nvim_buf_set_lines(ebuf, 0, -1, false, { 'Edited line', 'second' })
    vim.cmd.write()
    local saved = vim.wait(10000, function()
      local after = util.read_file(wts_path) or ''
      return after:find('Edited line', 1, true) ~= nil
    end, 25, false)
    check(saved, 'edit: :w runs wts_set and writes the file')
    local after = util.read_file(wts_path) or ''
    check(after:find('second', 1, true) ~= nil
      and after:find('Keeper of the Grove', 1, true) ~= nil,
      'edit: multiline edit saved, other strings preserved')
    check(vim.wait(3000, function()
      return vim.fn.bufnr('wc3wts://' .. wts_path .. '#12') == -1
    end, 25, false), 'edit: editor buffer closes after save')
  end
else
  io.write('skip: no full wc3 CLI (wts_list checks)\n')
end

vim.fn.delete(dir, 'rf')
finish()
