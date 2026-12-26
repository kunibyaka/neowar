-- :Wc3MapFiles picker actions: new, import, rename, delete inside a
-- real map archive via the wc3 server Fs protocol. Needs NEOWAR_TEST_MAP.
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
local sample_map = os.getenv('NEOWAR_TEST_MAP')

local select_queue, select_log = {}, {}
local function select_stub(items, opts, cb)
  local copy = {}
  for i, it in ipairs(items) do
    copy[i] = type(it) == 'table' and (it.label or tostring(it)) or tostring(it)
  end
  select_log[#select_log + 1] = { items = copy, opts = opts }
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
local input_queue = {}
vim.ui.select = select_stub
vim.ui.input = function(opts, cb)
  local v = table.remove(input_queue, 1)
  if v == nil then v = opts.default end
  cb(v)
end
local notifications = {}
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end
local function notified(pat)
  for _, m in ipairs(notifications) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end

require('neowar').setup({ bin = bin, lazy = false, warraft_url = false })
local util = require('neowar.util')
local server = require('neowar.server')
local commands = require('neowar.commands')

local function finish()
  if failures > 0 then
    io.write(('spec_mapfiles: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_mapfiles: OK\n')
  io.flush()
  os.exit(0)
end

if not sample_map or not vim.uv.fs_stat(sample_map) then
  io.write('skip: no sample map fixture\n')
  finish()
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, 'p')
local map = dir .. '/actions.w3x'
util.write_file(map, assert(util.read_file(sample_map), 'cannot read sample map'))

-- The picker has action rows + files; previews explain actions.
select_queue = { 'war3map.w3i' }
commands.map_files({ path = map })
local first = select_log[#select_log]
local txt = table.concat(first and first.items or {}, '\n')
check(txt:find('New file…', 1, true) ~= nil and txt:find('Import file…', 1, true) ~= nil
  and txt:find('Rename file…', 1, true) ~= nil and txt:find('Delete file…', 1, true) ~= nil,
  'picker: action rows listed')
check(txt:find(map .. '/war3map.w3i', 1, true) ~= nil, 'picker: map files listed')
local pv = table.concat(first and first.opts.preview('New file…') or {}, '\n')
check(pv:find('Create a new file', 1, true) ~= nil, 'picker: action preview text')
vim.cmd('bwipeout!')

-- New file…
select_queue = { 'New file…' }
input_queue = { 'newfile.txt' }
commands.map_files({ path = map })
check(vim.wait(5000, function()
  return vim.api.nvim_buf_get_name(0) == 'wc3map://' .. map .. '/newfile.txt'
end, 25, false), 'new: opens the created map file')
vim.cmd('bwipeout!')

-- Import a local file…
local src = dir .. '/local.txt'
util.write_file(src, 'IMPORTED CONTENT\n')
select_queue = { 'Import file…' }
input_queue = { src, 'imported.txt' }
commands.map_files({ path = map })
local imported = vim.wait(5000, function()
  return vim.api.nvim_buf_get_name(0) == 'wc3map://' .. map .. '/imported.txt'
end, 25, false)
check(imported, 'import: opens the imported map file')
if imported then
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  check(table.concat(lines, '\n'):find('IMPORTED CONTENT', 1, true) ~= nil,
    'import: content written into the map')
end
-- Text file contents are previewed; binary files say so.
select_log = {}
select_queue = {}
commands.map_files({ path = map })
local prev_opts = select_log[#select_log] and select_log[#select_log].opts
local text_prev = prev_opts and table.concat(prev_opts.preview(map .. '/imported.txt') or {}, '\n') or ''
check(text_prev:find('IMPORTED CONTENT', 1, true) ~= nil,
  'preview: text file contents shown')
local bin_prev = prev_opts and table.concat(prev_opts.preview(map .. '/war3map.w3i') or {}, '\n') or ''
check(bin_prev:find('binary file:', 1, true) ~= nil or bin_prev:find('in ', 1, true) ~= nil,
  'preview: binary file reported')
vim.cmd('bwipeout!')

-- Rename war3map.w3i inside the map.
select_log = {}
select_queue = { 'Rename file…', 'war3map.w3i' }
input_queue = { 'war3map.w3i.renamed' }
commands.map_files({ path = map })
local renamed = vim.wait(5000, function()
  for i = select_log[1] and 2 or #select_log + 1, #select_log do
    local items = select_log[i].items or {}
    local joined = table.concat(items, '\n')
    if joined:find('/war3map.w3i.renamed', 1, true) ~= nil
      and not joined:find('/war3map.w3i\n', 1, true) then
      return true
    end
  end
  return false
end, 25, false)
check(renamed, 'rename: renamed file listed on reopen')
check(notified('renamed'), 'rename: reported')

-- Delete the renamed file.
notifications = {}
select_queue = { 'Delete file…', 'war3map.w3i.renamed', 'Delete' }
commands.map_files({ path = map })
local deleted = vim.wait(5000, function() return notified('deleted') end, 25, false)
check(deleted, 'delete: reported')
check(vim.wait(5000, function()
  local items = select_log[#select_log] and select_log[#select_log].items or {}
  local joined = table.concat(items, '\n')
  return joined:find('/war3map.w3i.renamed', 1, true) == nil
end, 25, false), 'delete: file gone from the map listing')

vim.fn.delete(dir, 'rf')
finish()
