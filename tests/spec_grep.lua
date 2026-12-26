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
local server = require('neowar.server')
local protocol = require('neowar.protocol')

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

-- Regex and extension filters.
local rx = grep.search(dir, 'needle\\s+second', { regex = true })
check(#rx == 1 and rx[1].lnum == 3 and rx[1].text:find('needle second', 1, true) ~= nil,
  'regex: needle\\s+second matches line 3 (got ' .. #rx .. ')')
local trg_only = grep.search(dir, 'needle', { exts = { trg = true } })
check(#trg_only == 2 and trg_only[1].file == trig and trg_only[2].file == trig,
  'ext filter: only .trg files searched (got ' .. #trg_only .. ')')
local o, q = grep._parse_args({ '--regex', '--ext=j,trg', '--no-archives', 'foo', 'bar' })
check(o.regex and o.no_archives and o.exts and o.exts.j and o.exts.trg
  and not o.exts.wts and q == 'foo bar',
  'parse_args: regex, --ext=, --no-archives and rest query')
local bad = grep.search(dir, 'foo(', { regex = true })
check(bad == nil, 'regex: invalid pattern returns nil')
notifications = {}
select_log = {}
grep.open('--regex foo(')
check(notified('invalid regex'), 'regex: invalid pattern reported')
check(#select_log == 0, 'regex: no picker for invalid pattern')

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

-- Search inside a .w3x map root archive (needs the sample map + server).
local sample = os.getenv('NEOWAR_TEST_MAP')
if sample and vim.uv.fs_stat(sample) then
  local act = dir .. '/act.w3x'
  util.write_file(act, assert(util.read_file(sample), 'cannot read sample map'))
  local bni = util.read_file(dir .. '/wc3.bni') or ''
  util.write_file(dir .. '/wc3.bni', bni .. 'root=act.w3x\n')
  server.ensure()
  local inner = 'function main takes nothing returns nothing\n    // librehub_marker\nendfunction\n'
  local wargs = server.wait_for(function(cb)
    server.fs(protocol.FS_OP.WRITE, act .. '/war3map.j', '',
      protocol.FS_FLAG.CREATE + protocol.FS_FLAG.OVERWRITE, inner,
      function(ans, err) cb(ans, err) end)
  end, 10000)
  check(wargs and wargs[1] and not wargs[1].error, 'archive: test map member written')
  vim.cmd.edit(vim.fn.fnameescape(main))
  local am, atrunc, anotes = grep.search(dir, 'librehub_marker', { archives = { act } })
  check(am ~= nil and not atrunc, 'archive: search ran')
  local found_map = false
  for _, m in ipairs(am or {}) do
    if m.archive == act and m.inner == 'war3map.j' and m.rel:find('act.w3x', 1, true) then
      found_map = true
      am[1] = m
      break
    end
  end
  check(found_map, 'archive: finds librehub_marker in war3map.j inside the map')
  if found_map then
    local apv = table.concat(grep.preview(am[1]), '\n')
    check(apv:find('librehub_marker', 1, true) ~= nil,
      'archive: preview includes the map member line')
  end
  check(#anotes == 0 or type(anotes) == 'table', 'archive: notes returned')
  local noarch = grep.search(dir, 'librehub_marker', {})
  check(#noarch == 0, 'archive: not searched when archives list is empty')
  select_log, select_choice = {}, 'war3map.j'
  grep.open('librehub_marker')
  check(#select_log == 1 and #(select_log[1].items or {}) >= 1,
    'archive: :Wc3Grep finds the map archive by default')
  check(vim.api.nvim_buf_get_name(0):sub(1, 9) == 'wc3map://'
    and vim.api.nvim_buf_get_name(0):sub(-10) == '/war3map.j',
    'archive: Enter opens the map member (got ' .. vim.api.nvim_buf_get_name(0) .. ')')
else
  io.write('skip: archive search checks (NEOWAR_TEST_MAP unset)\n')
end

vim.fn.delete(dir, 'rf')
finish()
