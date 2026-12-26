-- :Wc3QuickFix and :Wc3Fix for AngelScript/Zinc/Lua (`QUERY.ACTIONS`).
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
local select_log, select_queue = {}, {}
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end
local function notified(pat)
  for _, m in ipairs(notifications) do
    if m:find(pat, 1, true) then return true end
  end
  return false
end
vim.ui.select = function(items, opts, cb)
  select_log[#select_log + 1] = { items = items, opts = opts }
  local want = table.remove(select_queue, 1)
  if want == nil or want == false then return cb(nil) end
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or it.title or it.name or '') end
    return tostring(it)
  end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local quickfix = require('neowar.quickfix')
local commands = require('neowar.commands')

local function finish()
  if failures > 0 then
    io.write(('spec_quickfix: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_quickfix: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=src\n\n[build]\nscript=as\n')
local as_path = dir .. '/src/main.as'
util.write_file(as_path, 'void main() {}\n')
vim.cmd.edit(vim.fn.fnameescape(as_path))

local orig_query = server.query
local queries, responses = {}, {}
server.query = function(kind, id, line, ch, text, timeout, cb)
  _ = timeout
  queries[#queries + 1] = { kind = kind, id = id, line = line, char = ch, text = text }
  local res = table.remove(responses, 1)
  if res == nil then res = {} end
  cb({ text = vim.json.encode(res) })
end

local unused = {
  name = 'unused-local', title = 'Remove unused local',
  edits = { { 1, 4, 1, 19, '' } },
}
local empty_else = {
  name = 'empty-else', title = 'Remove empty else',
  edits = { { 2, 16, 2, 24, '' } },
}
local base_lines = {
  'void main() {',
  '    int unused = 1;',
  '    if (true) {} else {}',
  '}',
}
local function reset_buf()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, base_lines)
  vim.bo.modified = false
end

check(vim.bo.filetype == 'angelscript', 'quickfix: .as buffer is angelscript')

-- Picker: whole-file QUERY.ACTIONS, label/preview and applying one action.
queries, responses, select_log, select_queue, notifications = {}, { { unused, empty_else } }, {}, { 'Remove unused local' }, {}
reset_buf()
quickfix.open({})
check(#queries == 1 and queries[1].kind == protocol.QUERY.ACTIONS
  and queries[1].id == as_path and queries[1].line == 0 and queries[1].char == 0
  and queries[1].text == '3',
  'quickfix: asks whole-file Actions for the AS buffer')
local items = select_log[1] and select_log[1].items or {}
local opts = select_log[1] and select_log[1].opts or {}
check(#items == 2 and opts.format_item(items[1]):find('Remove unused local', 1, true) ~= nil
  and opts.format_item(items[1]):find('unused-local', 1, true) ~= nil,
  'quickfix: picker label shows title and fix name')
local pv = table.concat(opts.preview(items[1]), '\n')
check(pv:find('edits: 1', 1, true) ~= nil and pv:find('2:5-2:20', 1, true) ~= nil
  and pv:find('apply this quick fix', 1, true) ~= nil,
  'quickfix: preview shows edit range and apply hint')
local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
check(lines[2] == '    ' and lines[3] == base_lines[3] and vim.bo.modified,
  'quickfix: chosen edit applied to the buffer, unsaved')
check(notified('WC3 QuickFix: applied Remove unused local [unused-local]'),
  'quickfix: applied fix reported')

-- Apply all (!): non-overlapping fixes from a pass, then re-query.
queries, responses, select_log, select_queue, notifications = {}, { { unused, empty_else }, {} }, {}, {}, {}
reset_buf()
quickfix.open({ all = true })
local all_lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
check(#select_log == 0 and #queries == 2
  and all_lines[2] == '    ' and all_lines[3] == '    if (true) {}',
  'quickfix: apply-all applies all non-overlapping fixes and re-queries')
check(notified('WC3 QuickFix: applied 2 fixes'), 'quickfix: apply-all reports the count')

-- :Wc3Fix on an AngelScript buffer routes to the quick-fix picker.
queries, responses, select_log, select_queue, notifications = {}, { { unused } }, {}, { 'Remove unused local' }, {}
reset_buf()
commands.fix()
local fix_lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
check(#queries == 1 and queries[1].kind == protocol.QUERY.ACTIONS and fix_lines[2] == '    ',
  'quickfix: :Wc3Fix on .as applies the picked quick fix')

-- No actions.
queries, responses, select_log, select_queue, notifications = {}, { {} }, {}, {}, {}
reset_buf()
quickfix.open({})
check(#select_log == 0 and notified('no quick fixes in this file'),
  'quickfix: empty action list reports nothing to fix')

server.query = orig_query
vim.fn.delete(dir, 'rf')
finish()
