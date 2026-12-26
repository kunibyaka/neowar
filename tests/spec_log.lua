-- Test Map logs: parsing, quickfix locations, :Wc3TestLog filters, and
-- saving a terminal window's output to a log file.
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
  if want == nil or want == false then return cb(nil) end
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or '') end
    return tostring(it)
  end
  for _, it in ipairs(items) do
    local t = label(it)
    if t == want or t:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end
require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local logs = require('neowar.logs')
local util = require('neowar.util')

local function finish()
  if failures > 0 then
    io.write(('spec_log: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_log: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/.wc3', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=src\n')
util.write_file(dir .. '/src/main.j',
  table.concat(vim.tbl_map(function(i) return '// line ' .. i end, vim.fn.range(1, 15)), '\n') .. '\n')
util.write_file(dir .. '/foo.as', 'void main() {}\n')

local log_path = logs.test_map_log(dir)
local lines = {
  '[2026-12-26T13:17:52.701Z INFO  wc3_run::game::glyphs] glyphs: the game\'s fonts',
  'src/main.j:12: error: cannot find function UndefinedThing',
  'foo.as:5:2: something wrong',
  '[2026-12-26T13:17:56.951Z WARN  wc3_run::win::sync] thread 0xa has waited 5 s',
  "thread 'main' panicked at /usr/src/wgpu/gles/device.rs:649:39:",
  'Could not lock adapter context. This is most-likely a deadlock.',
  '[2026-12-26T13:18:06.878Z ERROR wc3_run::game] game failed',
  '[2026-12-26T13:18:07.851Z INFO  wc3_run::win::host] frame 200',
}
local text = table.concat(lines, '\n') .. '\n'
util.write_file(log_path, text)

local entries = logs.parse(text, { root = dir, log_path = log_path })
check(#entries == 5, 'parse: five entries (got ' .. #entries .. ')')
local by_line = {}
for _, e in ipairs(entries) do by_line[e.log_line] = e end
check(by_line[2] and by_line[2].source == true and by_line[2].filename == dir .. '/src/main.j'
  and by_line[2].lnum == 12 and by_line[2].kind == 'error',
  'parse: src/main.j:12 resolves under [code] sources=')
check(by_line[3] and by_line[3].source == true and by_line[3].filename == dir .. '/foo.as'
  and by_line[3].lnum == 5 and by_line[3].col == 2 and by_line[3].kind == 'error',
  'parse: foo.as:5:2 resolves under the project root')
check(by_line[4] and by_line[4].kind == 'warn' and by_line[4].source == false
  and by_line[4].filename == log_path and by_line[4].lnum == 4,
  'parse: WARN line stays at its log line')
check(by_line[5] and by_line[5].kind == 'error' and by_line[5].source == false
  and by_line[5].filename == log_path,
  'parse: panic line outside the project stays at its log line')
check(by_line[7] and by_line[7].kind == 'error' and by_line[7].source == false,
  'parse: ERROR log line is an entry')
check(by_line[1] == nil and by_line[8] == nil, 'parse: INFO lines are not entries')
local ec, wc = logs.counts(entries)
check(ec == 4 and wc == 1, ('counts: %d errors, %d warnings (want 4, 1)'):format(ec, wc))

-- Full log opens in a split buffer with quickfix source locations.
logs.open_path(log_path, 'all')
local buf = vim.api.nvim_get_current_buf()
check(vim.bo[buf].filetype == 'wclog', 'open: wclog filetype')
check(vim.bo[buf].modifiable == false and vim.bo[buf].readonly == true, 'open: read-only scratch')
local buf_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
check(#buf_lines == 8 and buf_lines[2] == lines[2], 'open: full log lines shown')
local qf = vim.fn.getqflist()
local qf_j = nil
for _, q in ipairs(qf) do
  if q.bufnr > 0 and vim.api.nvim_buf_get_name(q.bufnr):match('main%.j$') and q.lnum == 12 then
    qf_j = q
  end
end
check(qf_j ~= nil and qf_j.type == 'E', 'open: quickfix has src/main.j:12 error')
check(qf_j and qf_j.text:find('cannot find function', 1, true) ~= nil, 'open: quickfix text is the message')

-- <CR> on line 2 jumps to the source line.
local km = nil
for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
  if m.lhs == '<CR>' then km = m end
end
check(km and km.callback ~= nil, 'open: <CR> mapping installed')
if km and km.callback then
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  pcall(km.callback)
  local cur = vim.api.nvim_buf_get_name(0)
  local pos = vim.api.nvim_win_get_cursor(0)
  check(cur == dir .. '/src/main.j' and pos[1] == 12,
    'open: <CR> jumps to the error line (got ' .. cur .. ':' .. tostring(pos[1]) .. ')')
end

-- Filtered view keeps only the status lines asked for.
logs.open_path(log_path, 'errors')
local ebuf = vim.api.nvim_get_current_buf()
local elines = vim.api.nvim_buf_get_lines(ebuf, 0, -1, false)
local etext = table.concat(elines, '\n')
check(etext:find('src/main.j:12:', 1, true) ~= nil, 'errors filter: keeps source errors')
check(etext:find('panicked at', 1, true) ~= nil, 'errors filter: keeps panic')
check(etext:find('WARN', 1, true) == nil, 'errors filter: drops WARN lines')
check(etext:find("game's fonts", 1, true) == nil, 'errors filter: drops INFO lines')
local eqf = vim.fn.getqflist()
local all_e = #eqf > 0
for _, q in ipairs(eqf) do
  if q.type ~= 'E' then all_e = false end
end
check(all_e, 'errors filter: quickfix is all errors')

logs.open({'warnings', log_path})
local wbuf = vim.api.nvim_get_current_buf()
local wtext = table.concat(vim.api.nvim_buf_get_lines(wbuf, 0, -1, false), '\n')
check(wtext:find('WARN', 1, true) ~= nil and wtext:find('panicked at', 1, true) == nil,
  'warnings filter: only WARN lines')

-- Terminal window writes the log on exit and exposes its lines.
local tlog = dir .. '/.wc3/terminal.log'
local rec = util.terminal_window({ 'sh', '-c', 'echo saved-line; echo second; exit 1' }, {
  cwd = dir, title = 'Log test', log_path = tlog,
})
vim.wait(4000, function() return rec.log_saved == true end, 25, false)
local saved = util.read_file(tlog) or ''
check(saved:find('saved-line', 1, true) ~= nil and saved:find('second', 1, true) ~= nil,
  'terminal: log_path written on exit')
check(rec.log_lines and #rec.log_lines >= 2, 'terminal: rec.log_lines exposed')
rec.close()

-- Last log path and default path.
logs.record_last(log_path)
check(logs.last_log() == log_path, 'last_log remembers the path written')
local saved_default = logs.default_path()
check(saved_default == log_path or saved_default == nil or type(saved_default) == 'string',
  'default_path returns a path or nil')

-- quickfix helper (used automatically on Test Map failure/build failure).
local qtext = 'src/main.j:3: error: boom\n[2026-12-26T13:17:56.951Z WARN  wc3_run::win::sync] slow\n'
local qentries, qe, qw = logs.quickfix(qtext, { root = dir, log_path = log_path, title = 'probe' })
local qfl = vim.fn.getqflist()
check(#qentries == 2 and qe == 1 and qw == 1 and #qfl == 2
  and vim.fn.getqflist({ title = 0 }).title == 'probe',
  'quickfix: parses log entries and fills quickfix')
local commands = require('neowar.commands')
local cmd1 = commands._test_map_command('/bin/wc3', '/proj', 'debug')
check(#cmd1 == 6 and cmd1[1] == '/bin/wc3' and cmd1[2] == 'test' and cmd1[3] == 'debug'
  and cmd1[4] == '--project' and cmd1[5] == '/proj' and cmd1[6] == '--no-start',
  ':Wc3TestMap build argument passed to wc3 test: ' .. table.concat(cmd1, ' '))
local cmd2 = commands._test_map_command('/bin/wc3', '/proj')
check(#cmd2 == 5 and cmd2[3] == '--project', ':Wc3TestMap without build keeps wc3 test args')

-- Timestamped history and :Wc3TestLog history picker.
local htext1 = 'src/main.j:4: error: archived error\n'
logs.write(log_path, htext1)
local htext2 = 'src/main.j:5: warning: archived warning\n'
logs.write(log_path, htext2)
local hdir = dir .. '/.wc3/test-map-logs'
local hfiles = {}
local hh = vim.uv.fs_scandir(hdir)
if hh then
  while true do
    local n = vim.uv.fs_scandir_next(hh)
    if not n then break end
    hfiles[#hfiles + 1] = n
  end
end
check(#hfiles >= 2, 'history: logs.write archives timestamped copies (' .. #hfiles .. ')')
select_log, select_queue = {}, { false }
logs.open({ 'history' })
local hitems = select_log[1] and select_log[1].items or {}
check(#hitems >= 3, 'history picker: latest + archived logs listed (got ' .. #hitems .. ')')
local hpick = nil
for _, it in ipairs(hitems) do
  if it.path and it.path:find('test-map-logs', 1, true) then hpick = it.path break end
end
check(hpick ~= nil, 'history picker: has an archived path')
select_log, select_queue = {}, { vim.fn.fnamemodify(hpick or '', ':t') }
logs.open({ 'history' })
check(vim.bo[vim.api.nvim_get_current_buf()].filetype == 'wclog'
  and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('archived', 1, true) ~= nil,
  'history picker: Enter opens the archived log')

vim.fn.delete(dir, 'rf')
finish()
