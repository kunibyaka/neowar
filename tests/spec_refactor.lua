-- Refactorings and block auto-closing (QUERY.CONTENT in refactor.lua).
-- Env: NEOWAR_TEST_BIN, NEOWAR_FIXTURE (from run.sh). The refactor
-- queries landed in wc3 after the bundled binary was built; when the
-- binary doesn't answer them, the server-backed checks skip while the
-- closer-logic checks still run against canned answers.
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

require('neowar').setup({
  bin = bin,
  lazy = false,
  warraft_url = false,
  close_blocks = true,
})

local server = require('neowar.server')
local util = require('neowar.util')
local refactor = require('neowar.refactor')
local Q = require('neowar.protocol').QUERY

local p = fixture .. '/src/ref.j'
local text = [[function Foo takes nothing returns nothing
    local integer i = 1
    if i > 0 then
        call BJDebugMsg("yes")
    endif
endfunction
]]
util.write_file(p, text)

-- Open through the LSP shim so the document is tracked and attached.
vim.cmd.edit(vim.fn.fnameescape(p))
local attached = vim.wait(15000, function()
  return #vim.lsp.get_clients({ name = 'neowar' }) > 0
end, 25, false)
check(attached, 'refactor spec: LSP client attached')

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local original_content = refactor.content

-- Block closer logic, independent of the binary's answer. Enter is sent
-- from real insert mode (`A<CR>`) so the cursor sits past the line's
-- last character, as it does when typing.
local canned
refactor.content = function(_, _, _, _)
  return canned
end
local cr = vim.api.nvim_replace_termcodes('<CR><Esc>', true, false, true)

local closer_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(closer_buf, fixture .. '/src/closer.j')
vim.bo[closer_buf].filetype = 'jass'
vim.bo[closer_buf].expandtab = true
vim.bo[closer_buf].shiftwidth = 4
vim.api.nvim_buf_set_lines(closer_buf, 0, -1, false, {
  'function Bar takes nothing returns nothing',
  '    loop',
})
vim.api.nvim_win_set_buf(0, closer_buf)
server.state.tracked[util.id_and_path(fixture .. '/src/closer.j')] = 'jass'
refactor.on_attach(closer_buf)
canned = { closer = 'endloop', at = vim.NIL }
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.api.nvim_feedkeys('A' .. cr, 'tx', false)
check(lines(closer_buf)[3] == '        ', 'close: blank indented line inside the block')
check(lines(closer_buf)[4] == '    endloop', 'close: endloop at the opener\'s indent')
check(vim.api.nvim_win_get_cursor(0)[1] == 3, 'close: cursor on the blank line')

-- `if` missing `then`: insert `" then"` at `at` and close with `endif`.
local if_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(if_buf, fixture .. '/src/ifclose.j')
vim.bo[if_buf].filetype = 'jass'
vim.bo[if_buf].expandtab = true
vim.bo[if_buf].shiftwidth = 4
vim.api.nvim_buf_set_lines(if_buf, 0, -1, false, {
  'function Baz takes nothing returns nothing',
  '    if i > 0',
})
vim.api.nvim_win_set_buf(0, if_buf)
server.state.tracked[util.id_and_path(fixture .. '/src/ifclose.j')] = 'jass'
refactor.on_attach(if_buf)
canned = { closer = 'endif', at = 12, insert = ' then' }
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.api.nvim_feedkeys('A' .. cr, 'tx', false)
check(lines(if_buf)[2] == '    if i > 0 then', 'close: inserts the missing then')
check(lines(if_buf)[4] == '    endif', 'close: inserts endif')

refactor.content = original_content
vim.api.nvim_buf_delete(closer_buf, { force = true })
vim.api.nvim_buf_delete(if_buf, { force = true })

-- Probe for refactor support in the binary.
local id = util.id_and_path(p)
local probe = server.wait_for(function(cb)
  server.query(Q.CONTENT, id, 0, 0, 'movable', 15000, cb)
end, 16000)
local supported = type(probe and probe[1] and probe[1].text) == 'string'
  and probe[1].text:sub(1, 1) == '{'

local function finish()
  if failures > 0 then
    io.write(('spec_refactor: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_refactor: OK\n')
  io.flush()
  os.exit(0)
end

if not supported then
  print('skip: server-backed refactor checks (binary predates refactor queries)')
  finish()
end

-- Dialog stubs.
vim.ui.input = function(opts, cb) cb(opts.default) end
vim.ui.select = function(items, opts, cb) cb(items[1]) end

local function client()
  return vim.lsp.get_clients({ name = 'neowar' })[1]
end
local function request(method, params)
  local c = client()
  if not c then return nil end
  local ok, res = pcall(c.request_sync, c, method, params, 30000,
    vim.uri_to_bufnr(params.textDocument.uri))
  if not ok then return nil end
  return res
end

local pbuf = vim.fn.bufnr(p)
if pbuf ~= -1 and vim.api.nvim_buf_is_valid(pbuf) then
  vim.api.nvim_set_current_buf(pbuf)
end
local buf = vim.api.nvim_get_current_buf()
local uri = vim.uri_from_fname(p)
vim.wait(500, function() return server.state.tokens[p] ~= nil end, 25, false)

local actions = request('textDocument/codeAction', {
  textDocument = { uri = uri },
  range = { start = { line = 3, character = 24 }, ['end'] = { line = 3, character = 29 } },
  context = { only = { 'refactor' }, diagnostics = {} },
})
local found = {}
for _, a in ipairs((actions and actions.result) or {}) do
  found[#found + 1] = a.title
end
check(#found > 0, 'codeAction refactor kinds answered (' .. table.concat(found, '; ') .. ')')

-- Extract to Local (selected expression `"yes"` on line 4, cols 24..29).
local function select_keys(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'tx', false)
end
vim.api.nvim_win_set_cursor(0, { 4, 24 })
select_keys('v4l<Esc>')
vim.cmd('Wc3RefactorExtractLocal value')
vim.wait(300)
local after_local = table.concat(lines(buf), '\n')
check(after_local:find('local string value = "yes"', 1, true) ~= nil,
  ':Wc3RefactorExtractLocal inserts the local')
check(after_local:find('call BJDebugMsg%(value%)', 1) ~= nil,
  ':Wc3RefactorExtractLocal uses the local')

-- Extract to Function (line with `call BJDebugMsg(value)`).
local start_line = nil
for i, l in ipairs(lines(buf)) do
  if l:find('call BJDebugMsg', 1, true) then start_line = i end
end
if start_line then
  vim.api.nvim_win_set_cursor(0, { start_line, 0 })
  select_keys('V<Esc>')
  vim.cmd('Wc3RefactorExtractFunction SayIt')
  vim.wait(300)
  local after_fn = table.concat(lines(buf), '\n')
  check(after_fn:find('function SayIt takes', 1, true) ~= nil,
    ':Wc3RefactorExtractFunction makes the function')
  check(after_fn:find('call SayIt()', 1, true) ~= nil,
    ':Wc3RefactorExtractFunction calls it')
end

-- Inline the local `value`.
local value_line = nil
for i, l in ipairs(lines(buf)) do
  if l:find('local string value', 1, true) then value_line = i end
end
if value_line then
  local inline_before = table.concat(lines(buf), '\n')
  local _, locals_before = inline_before:gsub('local string ', '')
  local at = lines(buf)[value_line]:find('value', 1, true) - 1
  vim.api.nvim_win_set_cursor(0, { value_line, at })
  vim.cmd('Wc3RefactorInline')
  vim.wait(300)
  local inline_after = table.concat(lines(buf), '\n')
  local _, locals_after = inline_after:gsub('local string ', '')
  check(locals_after == locals_before - 1,
    ':Wc3RefactorInline removes the local')
end

-- Move to File: move a function into a second file of the project.
local to = fixture .. '/src/extra.j'
util.write_file(to, '')
vim.cmd('Wc3RefactorMove Foo ' .. vim.fn.fnameescape(to))
local extra = util.read_file(to) or ''
check(extra:find('function Foo', 1, true) ~= nil,
  ':Wc3RefactorMove moves the declaration into the target file')

-- The same refactoring through an LSP code action command's arguments
-- (`neowar.refactor`: `{uri, 'extract_local', start, end_line, end_char}`).
local cmd = client() and client().commands['neowar.refactor']
if cmd then
  util.write_file(p, text)
  vim.cmd('edit!')
  vim.wait(500)
  local cbuf = vim.api.nvim_get_current_buf()
  local before = table.concat(lines(cbuf), '\n')
  vim.api.nvim_win_set_cursor(0, { 4, 24 })
  select_keys('v4l<Esc>')
  local ok, err = pcall(cmd.execute, {
    command = 'neowar.refactor',
    arguments = { uri, 'extract_local', { line = 3, character = 24 }, 3, 29 },
  })
  vim.wait(300)
  local after_cmd = table.concat(lines(cbuf), '\n')
  local _, locals_before = before:gsub('local string ', '')
  local _, locals_after = after_cmd:gsub('local string ', '')
  check(ok and locals_after == locals_before + 1,
    'code action command runs the refactoring (' .. tostring(err) .. ')')
end

finish()
