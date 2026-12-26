-- :Wc3Grep project text search: files scanned, loaded buffer edits
-- searched, skipped dirs excluded, picker preview and cursor jump.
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
local select_log, select_choice = {}, nil
vim.ui.select = function(items, opts, cb)
  select_log[#select_log + 1] = { items = items, opts = opts }
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or '') end
    return tostring(it)
  end
  local want = select_choice
  if want == nil then return cb(nil) end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end
local input_queue = {}
vim.ui.input = function(opts, cb)
  local v = table.remove(input_queue, 1)
  if v == nil then return cb(nil) end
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

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local project = require('neowar.project')
local grep = require('neowar.grep')

local function finish()
  if failures > 0 then
    io.write(('spec_grep: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_grep: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
vim.fn.mkdir(dir .. '/build', 'p')
vim.fn.mkdir(dir .. '/src/.hidden', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=src\n\n[map]\nroot=root\n')
local main = dir .. '/src/main.j'
local trig = dir .. '/src/main.trg'
local wts = dir .. '/root/war3map.wts'
local ignored = dir .. '/build/ignored.j'
local hidden = dir .. '/src/.hidden/hidden.j'
util.write_file(main, 'function main takes nothing returns nothing\n    call DoNeedleThing(1)\n    // needle second\nendfunction\n')
util.write_file(trig, '[trigger]\nname="Needle trigger"\naction=DisplayTextToPlayer(Player(0), 0, 0, "needle")\n')
util.write_file(wts, 'STRING 1\n{\nA Needle in the WTS\n}\n')
util.write_file(ignored, 'local needle = true\n')
util.write_file(hidden, 'local needle = true\n')
-- non-text/unknown extension ignored, and a NUL file ignored.
util.write_file(dir .. '/src/blob.bin', 'needle\0needle')
vim.cmd.edit(vim.fn.fnameescape(main))

local matches, truncated = grep.search(dir, 'needle')
check(not truncated, 'search: not truncated')
local files = {}
for _, m in ipairs(matches) do files[m.rel] = (files[m.rel] or 0) + 1 end
check((files['src/main.j'] or 0) == 2 and (files['src/main.trg'] or 0) == 2
  and (files['root/war3map.wts'] or 0) == 1,
  ('search: finds src/main.j=%s, trg=%s, wts=%s'):format(
    tostring(files['src/main.j']), tostring(files['src/main.trg']), tostring(files['root/war3map.wts'])))
check(files['build/ignored.j'] == nil and files['src/.hidden/hidden.j'] == nil
  and files['src/blob.bin'] == nil,
  'search: skips build/, hidden dirs and non-text files')
for _, m in ipairs(matches) do
  if m.file == main and m.lnum == 2 then
    check(m.col == 12 and m.text:find('DoNeedleThing', 1, true) ~= nil,
      'search: match column and text (col=' .. tostring(m.col) .. ')')
  end
end
local fmt = grep.format_item(matches[1])
check(fmt:lower():find('needle', 1, true) ~= nil,
  'format_item: has the line text')
local pv = table.concat(grep.preview(matches[1]), '\n')
check(pv:find('function main', 1, true) ~= nil or pv:find('Needle', 1, true) ~= nil,
  'preview: shows surrounding context')

-- Unsaved buffer edits are searched.
vim.api.nvim_buf_set_lines(0, -1, -1, false, { '// fresh needle from buffer' })
local matches2 = grep.search(dir, 'from buffer')
check(#matches2 == 1 and matches2[1].file == main and matches2[1].lnum == 5,
  'search: sees unsaved buffer text (lnum=' .. tostring(matches2[1] and matches2[1].lnum) .. ')')
vim.cmd.write()

-- :Wc3Grep opens picker, selects a match and jumps to it.
select_log, select_choice = {}, 'main.trg:3:'
grep.open('needle')
check(#select_log == 1, 'grep: picker opened')
local items = select_log[1] and select_log[1].items or {}
check(#items == 6, 'grep: lists all matches (got ' .. #items .. ')')
check(vim.api.nvim_buf_get_name(0) == trig, 'grep: Enter opens the matching file')
local tmatch = nil
for _, m in ipairs(matches) do
  if m.rel == 'src/main.trg' and m.lnum == 3 then tmatch = m end
end
local pos = vim.api.nvim_win_get_cursor(0)
check(tmatch and pos[1] == tmatch.lnum and pos[2] == tmatch.start - 1,
  ('grep: cursor at the match (got %d:%d, want %d:%d)'):format(pos[1], pos[2],
    tmatch and tmatch.lnum or 0, tmatch and tmatch.start - 1 or 0))

-- A query with no matches reports it.
notifications, select_log = {}, {}
select_choice = nil
grep.open('no-such-needle-xyz')
check(notified('no matches'), 'grep: no matches reported')
check(#select_log == 0, 'grep: no picker on no matches')

-- No query argument asks for one (default / input).
vim.cmd.edit(vim.fn.fnameescape(wts))
input_queue = { 'WTS' }
select_choice = 'war3map.wts'
grep.open(nil)
check(#select_log == 1 and #(select_log[1].items or {}) == 1,
  'grep: no argument prompts for the query')

vim.fn.delete(dir, 'rf')
finish()
