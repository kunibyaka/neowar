-- Floating terminal helper: a failing command keeps its window with the
-- log (Y copies, q closes); a good or stopped one closes.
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
require('neowar').setup({ bin = bin, lazy = false, warraft_url = false })
local util = require('neowar.util')

local function finish()
  if failures > 0 then
    io.write(('spec_terminal: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_terminal: OK\n')
  io.flush()
  os.exit(0)
end

local notices = {}
local orig_notify = vim.notify
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
local function notified(pat)
  for _, m in ipairs(notices) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end

-- Failure: window stays, buffer has the output, Y copies, q closes.
local failed_code, failed_rec = nil, nil
local rec = util.terminal_window({ 'sh', '-c', 'echo boom-line; exit 3' }, {
  cwd = fixture,
  title = 'Test terminal',
  on_fail = function(code, r) failed_code, failed_rec = code, r end,
})
vim.wait(5000, function() return failed_code ~= nil end, 25, false)
check(failed_code == 3, 'failure: on_fail got the exit code')
check(rec.failed == true, 'failure: record marked failed')
check(vim.api.nvim_win_is_valid(rec.win), 'failure: terminal window stays open')
local text = table.concat(vim.api.nvim_buf_get_lines(rec.buf, 0, -1, false), '\n')
check(text:find('boom-line', 1, true) ~= nil, 'failure: log text kept in the buffer')
local maps = {}
for _, km in ipairs(vim.api.nvim_buf_get_keymap(rec.buf, 'n')) do
  maps[km.lhs] = km
end
check(maps.q ~= nil and maps.Y ~= nil, 'failure: q and Y mappings on the log buffer')
if maps.Y and maps.Y.callback then
  notices = {}
  pcall(maps.Y.callback)
  check(notified('log copied'), 'failure: Y copies the log')
end
if maps.q and maps.q.callback then
  pcall(maps.q.callback)
end
check(not vim.api.nvim_win_is_valid(rec.win), 'failure: q closes the log window')

-- Success: the window closes itself.
local closed = false
local rec_ok = util.terminal_window({ 'sh', '-c', 'echo fine; exit 0' }, {
  cwd = fixture, on_close = function() closed = true end,
})
vim.wait(5000, function() return closed end, 25, false)
check(closed and not vim.api.nvim_win_is_valid(rec_ok.win), 'success: window closes')

-- Stopped on purpose: closes without the failure notice.
local stopped_closed = false
local rec_stop = util.terminal_window({ 'sh', '-c', 'sleep 5' }, {
  cwd = fixture, on_close = function() stopped_closed = true end,
})
vim.wait(500, function() return false end, 25, false)
rec_stop.stopped = true
pcall(vim.fn.jobstop, rec_stop.job)
vim.wait(5000, function() return stopped_closed end, 25, false)
check(stopped_closed and not vim.api.nvim_win_is_valid(rec_stop.win),
  'stopped: window closes')

vim.notify = orig_notify
finish()
