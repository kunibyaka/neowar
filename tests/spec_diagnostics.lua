-- Project-wide diagnostics picker, quickfix and quick-fix applying.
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
local select_log = {}
local select_queue = {}
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end
vim.ui.select = function(items, opts, cb)
  select_log[#select_log + 1] = { items = items, opts = opts }
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or '') end
    return tostring(it)
  end
  local want = table.remove(select_queue, 1)
  if want == nil or want == false then return cb(nil) end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end
local function notified(pat)
  for _, m in ipairs(notifications) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local server = require('neowar.server')
local diagnostics = require('neowar.diagnostics')

local function finish()
  if failures > 0 then
    io.write(('spec_diagnostics: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_diagnostics: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/.wc3', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=src\n')
local a_path = dir .. '/src/a.j'
vim.fn.mkdir(dir .. '/.wc3', 'p')
util.write_file(a_path, 'line1\nline2\ncall Foo()\nline4\nline5\n')
local other = vim.fn.tempname() .. '.j'
util.write_file(other, 'int x;\n')
vim.cmd.edit(vim.fn.fnameescape(a_path))

server.state.diagnostics = {
  [a_path] = {
    {
      severity = 0,
      range = { 2, 0, 2, 5 },
      message = 'unknown thing Foo',
      rule = 'unknown-name',
      fix = {
        title = 'Use Bar',
        edits = { { range = { 2, 0, 2, 10 }, text = 'call Bar()' } },
      },
      related = { { id = a_path, range = { 0, 0, 0, 3 }, message = 'declared here' } },
    },
    {
      severity = 1,
      range = { 3, 2, 3, 4 },
      message = 'unused local',
      rule = 'unused-local',
    },
  },
  [other] = {
    { severity = 0, range = { 0, 0, 0, 1 }, message = 'outside the project' },
  },
}

local entries = diagnostics.collect({ root = dir })
check(#entries == 2, 'collect: only project diagnostics (got ' .. #entries .. ')')
local err, warn = nil, nil
for _, e in ipairs(entries) do
  if e.severity == 'error' then err = e elseif e.severity == 'warn' then warn = e end
end
check(err and err.path == a_path and err.lnum == 3 and err.col == 1
  and err.rule == 'unknown-name' and err.fix ~= nil and err.fix.title == 'Use Bar',
  'collect: error has path, location, rule and fix')
check(warn and warn.lnum == 4 and warn.col == 3 and warn.severity == 'warn',
  'collect: warning has its location')
local ec, wc = diagnostics.counts(entries)
check(ec == 1 and wc == 1, 'counts: 1 error, 1 warning')
check(#diagnostics.collect({ root = dir, filter = 'errors' }) == 1,
  'collect: errors filter')
check(#diagnostics.collect({ root = dir, filter = 'warnings' }) == 1,
  'collect: warnings filter')
local pv = table.concat(diagnostics.preview(err, dir), '\n')
check(pv:find('Use Bar', 1, true) ~= nil and pv:find('declared here', 1, true) ~= nil
  and pv:find('call Foo()', 1, true) ~= nil,
  'preview: fix, related location and source context')
local qf = diagnostics.qf_items({ err, warn })
check(#qf == 2 and qf[1].type == 'E' and qf[2].type == 'W'
  and qf[1].filename == a_path and qf[1].lnum == 3 and qf[1].col == 1,
  'quickfix: entries carry file, line, column, type')

-- :Wc3Diagnostics errors: quickfix filled, picker lists and Enter jumps.
notifications, select_log = {}, {}
select_queue = { 'unknown thing' }
diagnostics.open({ 'errors' })
local qfl = vim.fn.getqflist()
check(#qfl == 1 and qfl[1].type == 'E' and qfl[1].lnum == 3,
  'open errors: quickfix has the one error')
check(notified('1 error(s), 0 warning(s)'), 'open errors: notification has counts')
local items = select_log[#select_log] and select_log[#select_log].items or {}
check(#items == 4, 'open errors: picker has scope, fix-all, diagnostic and fix rows (got ' .. #items .. ')')
check(vim.api.nvim_buf_get_name(0) == a_path
  and vim.api.nvim_win_get_cursor(0)[1] == 3,
  'open errors: Enter opens the diagnostic location')

-- Selecting the fix row applies its edit to the buffer.
select_log = {}
select_queue = { 'fix: Use Bar' }
diagnostics.open({})
local buf = vim.api.nvim_buf_get_name(0)
check(buf == a_path, 'fix: opens the fixed file')
local line3 = vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 2, 3, false)[1]
check(line3 == 'call Bar()', 'fix: edit applied (got ' .. vim.inspect(line3) .. ')')
check(vim.bo[vim.api.nvim_get_current_buf()].modified == true,
  'fix: buffer left modified to save')

-- Scope switch: current project vs all projects.
notifications, select_log = {}, {}
local function log_labels(entry)
  local out = {}
  for _, it in ipairs(entry and entry.items or {}) do
    local s = entry.opts.format_item and entry.opts.format_item(it) or it.label or it
    out[#out + 1] = tostring(s)
  end
  return table.concat(out, '\n')
end
select_queue = { 'Scope: current project', false }
diagnostics.open({})
local first_txt = log_labels(select_log[1])
check(first_txt:find('Scope: current project', 1, true) ~= nil
  and first_txt:find('unknown thing', 1, true) ~= nil
  and first_txt:find('outside the project', 1, true) == nil,
  'scope: current project is the default (outside excluded)')
local last_txt = log_labels(select_log[#select_log])
check(last_txt:find('Scope: all projects', 1, true) ~= nil
  and last_txt:find('outside the project', 1, true) ~= nil,
  'scope: toggling shows all projects diagnostics')
check(#vim.fn.getqflist() == 3, 'scope: all projects fills quickfix with 3 entries')
notifications, select_log = {}, {}
select_queue = { false }
diagnostics.open({ '--all-projects', 'errors' })
check(notified('2 error(s), 0 warning(s)'), 'scope: --all-projects errors count')
check(#vim.fn.getqflist() == 2, 'scope: --all-projects errors quickfix has 2')

-- Apply all fixable fixes across files in hidden buffers.
local b_path = dir .. '/src/b.j'
util.write_file(b_path, 'line1\ncall Baz()\nline3\n')
util.write_file(a_path, 'line1\nline2\ncall Foo()\nline4\nline5\n')
local old_abuf = vim.fn.bufnr(a_path)
if old_abuf ~= -1 then pcall(vim.api.nvim_buf_delete, old_abuf, { force = true }) end
vim.cmd.edit(vim.fn.fnameescape(a_path))
server.state.diagnostics = {
  [a_path] = {
    { severity = 0, range = { 2, 0, 2, 10 }, message = 'fix a', rule = 'r1',
      fix = { title = 'Fix A', edits = { { range = { 2, 0, 2, 10 }, text = 'call Bar()' } } } },
  },
  [b_path] = {
    { severity = 0, range = { 1, 0, 1, 10 }, message = 'fix b', rule = 'r2',
      fix = { title = 'Fix B', edits = { { range = { 1, 0, 1, 10 }, text = 'call Qux()' } } } },
  },
}
notifications, select_log, select_queue = {}, {}, { 'Apply all fixable fixes' }
diagnostics.open({})
check(notified('applied 2 fix(es) in 2 buffer(s)'), 'fix all: reports applied fixes')
local abuf = vim.fn.bufnr(a_path)
local bbuf = vim.fn.bufnr(b_path)
check(abuf ~= -1 and bbuf ~= -1, 'fix all: both file buffers exist')
if abuf ~= -1 and bbuf ~= -1 then
  check(vim.api.nvim_buf_get_lines(abuf, 2, 3, false)[1] == 'call Bar()',
    'fix all: first file edited')
  check(vim.api.nvim_buf_get_lines(bbuf, 1, 2, false)[1] == 'call Qux()',
    'fix all: second file edited in a hidden buffer')
  check(vim.bo[abuf].modified and vim.bo[bbuf].modified,
    'fix all: both buffers left modified')
end

-- No diagnostics: a quiet info, no picker.
notifications, select_log = {}, {}
server.state.diagnostics = {}
diagnostics.open({})
check(notified('no diagnostics'), 'empty: says no diagnostics')
check(#select_log == 0, 'empty: no picker opened')

vim.fn.delete(dir, 'rf')
vim.fn.delete(other)
finish()
