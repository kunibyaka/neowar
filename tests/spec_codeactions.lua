-- :Wc3CodeActions (LSP code action picker) with a fake LSP client.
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
    if type(it) == 'table' then return tostring(it.label or it.name or '') end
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
local codeactions = require('neowar.codeactions')

local function finish()
  if failures > 0 then
    io.write(('spec_codeactions: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_codeactions: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n')
local a_path = dir .. '/src/a.j'
util.write_file(a_path, table.concat({
  'library Lib',
  'function Foo takes nothing returns nothing',
  'endfunction',
  'function Bar takes nothing returns nothing',
  'endfunction',
  'endlibrary',
  '',
}, '\n'))
vim.cmd.edit(vim.fn.fnameescape(a_path))

-- Fake wc3 LSP client.
local requests = {}
local code_action_reply = nil
local fake = {}
function fake:request(method, params, cb, bufnr)
  requests[#requests + 1] = { method = method, params = vim.deepcopy(params), bufnr = bufnr }
  if method == 'textDocument/codeAction' then
    if code_action_reply then return cb(nil, code_action_reply) end
    local uri = params.textDocument.uri
    return cb(nil, {
      {
        title = 'Fix the thing', kind = 'quickfix', isPreferred = true,
        edit = { changes = { [uri] = {
          { range = { start = { line = 1, character = 0 }, ['end'] = { line = 1, character = 5 } }, newText = 'FIXED' },
        } } },
        diagnostics = { { message = 'thing bad' } },
      },
      {
        title = 'Extract to Function…', kind = 'refactor.extract.function',
        command = { title = 'Extract', command = 'neowar.refactor',
          arguments = { uri, 'extract_function', params.range.start.line,
            math.max(params.range.start.line,
              params.range['end'].line - (params.range['end'].character == 0 and 1 or 0)),
            'name' } },
      },
      {
        title = 'Maybe unavailable', kind = 'quickfix', disabled = { reason = 'not here' },
      },
    })
  end
  cb(nil, {})
end
local orig_get = vim.lsp.get_clients
vim.lsp.get_clients = function(filter)
  if filter and filter.name == 'neowar' then return { fake } end
  return orig_get(filter)
end

-- Code actions: diagnostics in context, picker preview, workspace edit.
vim.api.nvim_win_set_cursor(0, { 2, 0 })
local ns = vim.api.nvim_create_namespace('neowar-spec-codeactions')
vim.diagnostic.set(ns, vim.api.nvim_get_current_buf(), {
  { lnum = 1, col = 0, end_lnum = 1, end_col = 5, message = 'thing bad',
    severity = vim.diagnostic.severity.ERROR },
})
requests, select_log, notifications = {}, {}, {}
code_action_reply = nil
select_queue = { 'Fix the thing' }
codeactions.open({ range = 0 })
local creq = requests[#requests]
check(creq and creq.method == 'textDocument/codeAction'
  and creq.params.range.start.line == 1
  and creq.params.context.diagnostics[1].message == 'thing bad'
  and creq.params.context.diagnostics[1].range.start.line == 1,
  'code actions: request has range and buffer diagnostic context')
local citems = select_log[1] and select_log[1].items or {}
local copts = select_log[1] and select_log[1].opts or {}
check(#citems == 3 and copts.format_item(citems[1]):find('Fix the thing', 1, true) ~= nil
  and copts.format_item(citems[1]):find('★', 1, true) ~= nil
  and copts.format_item(citems[3]):find('unavailable', 1, true) ~= nil,
  'code actions: picker lists preferred and unavailable actions')
local cpv = table.concat(copts.preview(citems[1]), '\n')
check(cpv:find('Edit:', 1, true) ~= nil and cpv:find('FIXED', 1, true) ~= nil
  and cpv:find('thing bad', 1, true) ~= nil,
  'code actions: preview shows edit and diagnostics')
local line2 = vim.api.nvim_buf_get_lines(0, 1, 2, false)[1]
check(line2 and line2:sub(1, 5) == 'FIXED',
  'code actions: workspace edit applied (got ' .. vim.inspect(line2) .. ')')

-- Refactoring command action with a command range.
local lsp = require('neowar.lsp')
local handler = lsp.client_commands['neowar.refactor']
local orig_exec = handler.execute
local captured = nil
handler.execute = function(args) captured = args end
requests, select_log = {}, {}
vim.fn.setpos("'<", { 0, 2, 1, 0 })
vim.fn.setpos("'>", { 0, 3, 1, 0 })
vim.cmd('edit!')
select_queue = { 'Extract to Function' }
codeactions.open({ range = 2, line1 = 2, line2 = 3 })
check(captured and captured.command == 'neowar.refactor'
  and captured.arguments[2] == 'extract_function'
  and captured.arguments[3] == 1 and captured.arguments[4] == 2,
  'code actions: refactor command action executed with arguments ('
    .. vim.inspect(captured and captured.arguments) .. ')')
handler.execute = orig_exec

-- Range calculation for a line selection.
local r = codeactions._buffer_range(vim.api.nvim_get_current_buf(), { range = 2, line1 = 2, line2 = 3 })
check(r.start.line == 1 and r['end'].line == 2 and r.start.character == 0,
  'code actions: command range mapped to LSP range')

-- Unavailable action refuses.
notifications = {}
local ran = codeactions.execute_action({ title = 'No', disabled = { reason = 'not here' } })
check(not ran and notified('code action unavailable'), 'code actions: disabled action is refused')

-- No actions case.
code_action_reply = {}
notifications, select_log, select_queue = {}, {}, {}
codeactions.open({})
check(notified('no code actions'), 'code actions: empty result reported')
check(#select_log == 0, 'code actions: no picker when empty')
code_action_reply = nil

vim.diagnostic.reset(ns, vim.api.nvim_get_current_buf())
vim.lsp.get_clients = orig_get
vim.fn.delete(dir, 'rf')
finish()
