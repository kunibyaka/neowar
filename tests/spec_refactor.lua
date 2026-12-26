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
local original_content_async = refactor.content_async

-- Block closer logic, independent of the binary's answer. Enter is sent
-- from real insert mode (`A<CR>`); the headless loop does not fire
-- TextChangedI for typed keys, so `complete_enter` (its handler) is
-- called after the newline landed.
local canned
refactor.content = function(_, _, _, _)
  return canned
end
refactor.content_async = function(_, _, _, _, cb)
  cb(canned)
end
local cr = vim.api.nvim_replace_termcodes('<CR>', true, false, true)
local esc = vim.api.nvim_replace_termcodes('<Esc>', true, false, true)
local function enter_after_end(buf)
  -- `A<CR>` (still in insert: TextChangedI would fire before InsertLeave);
  -- the headless loop does not fire it, so call `complete_enter` by hand,
  -- then leave insert mode.
  vim.api.nvim_feedkeys('A' .. cr, 'tx', false)
  refactor.complete_enter(buf)
  vim.api.nvim_feedkeys(esc, 'tx', false)
end

local function new_scratch(name, ft, lines_in)
  local b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(b, fixture .. '/src/' .. name)
  vim.bo[b].filetype = ft
  vim.bo[b].expandtab = true
  vim.bo[b].shiftwidth = 4
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines_in)
  vim.api.nvim_win_set_buf(0, b)
  server.state.tracked[util.id_and_path(fixture .. '/src/' .. name)] = ft
  refactor.on_attach(b)
  return b
end

-- Plain Enter (the server has nothing to close): one newline, no edits,
-- no extra lines.
local plain_buf = new_scratch('plainclose.j', 'jass', {
  'function Plain takes nothing returns nothing',
  '    call Foo()',
  'endfunction',
})
canned = nil
vim.api.nvim_win_set_cursor(0, { 2, 0 })
enter_after_end(plain_buf)
check(#lines(plain_buf) == 4, 'close: plain Enter makes just one new line')
check(lines(plain_buf)[2] == '    call Foo()' and lines(plain_buf)[3] == ''
  and lines(plain_buf)[4] == 'endfunction', 'close: plain Enter leaves the block intact')

-- `loop` with a following line: the closer goes between, not over it.
local closer_buf = new_scratch('closer.j', 'jass', {
  'function Bar takes nothing returns nothing',
  '    loop',
  '        call Foo()',
  '    endloop',
  'endfunction',
})
server.state.tracked[util.id_and_path(fixture .. '/src/closer.j')] = 'jass'
canned = { closer = 'endloop', at = vim.NIL }
vim.api.nvim_win_set_cursor(0, { 2, 0 })
enter_after_end(closer_buf)
check(lines(closer_buf)[2] == '    loop', 'close: opener line kept')
check(lines(closer_buf)[3] == '        ', 'close: blank indented line inside the block')
check(lines(closer_buf)[4] == '    endloop', 'close: endloop at the opener\'s indent')
check(lines(closer_buf)[5] == '        call Foo()', 'close: existing lines after stay')
check(lines(closer_buf)[6] == '    endloop' and lines(closer_buf)[7] == 'endfunction',
  'close: rest of the function intact')
check(vim.api.nvim_win_get_cursor(0)[1] == 3, 'close: cursor on the blank line')

-- `if` missing `then`: insert `" then"` at `at` and close with `endif`.
local if_buf = new_scratch('ifclose.j', 'jass', {
  'function Baz takes nothing returns nothing',
  '    if i > 0',
})
canned = { closer = 'endif', at = 12, insert = ' then' }
vim.api.nvim_win_set_cursor(0, { 2, 0 })
enter_after_end(if_buf)
check(lines(if_buf)[2] == '    if i > 0 then', 'close: inserts the missing then')
check(lines(if_buf)[4] == '    endif', 'close: inserts endif')

-- AngelScript at an ordinary line: nothing returned, Enter normal.
local as_buf = new_scratch('plain.as', 'angelscript', {
  'class Spell {',
  '    void use(){}',
  '}',
})
canned = nil
vim.api.nvim_win_set_cursor(0, { 2, 0 })
enter_after_end(as_buf)
check(#lines(as_buf) == 4 and lines(as_buf)[3] == '' and lines(as_buf)[4] == '}',
  'close: AngelScript plain Enter is normal')

-- A multi-line auto-pair expansion (Enter between `{}`): its split is
-- kept, but the inside is indented one unit and the `}` at the opener's
-- indent (the languages have no indent script of their own).
local pair_buf = new_scratch('pair.as', 'angelscript', {
  'class Spell {',
  '    Spell(int test){ ',
  '}',
})
canned = {}
local pair_line = lines(pair_buf)[2]
vim.api.nvim_win_set_cursor(0, { 2, #pair_line - 1 })
refactor.record_enter(pair_buf)
vim.api.nvim_buf_set_lines(pair_buf, 1, 2, false, {
  '    Spell(int test){', '    ', '    }',
})
vim.api.nvim_win_set_cursor(0, { 3, 4 })
refactor.complete_enter(pair_buf)
check(#lines(pair_buf) == 5 and lines(pair_buf)[2] == '    Spell(int test){',
  'close: auto-pair split kept')
check(lines(pair_buf)[3] == '        ', 'close: auto-pair inside indented one unit')
check(lines(pair_buf)[4] == '    }', 'close: auto-pair closer at opener indent')
check(vim.api.nvim_win_get_cursor(0)[1] == 3, 'close: auto-pair cursor inside')

-- Indentation of openers whose closer is already further down (close
-- answers nothing, yet Enter should go one unit in): JASS/vJASS, Zinc,
-- AngelScript.
local ex_j = new_scratch('exist.j', 'jass', {
  'function a takes nothing returns nothing',
  '    call Foo()',
  'endfunction',
})
canned = nil
vim.api.nvim_win_set_cursor(0, { 1, 0 })
enter_after_end(ex_j)
check(lines(ex_j)[2] == '    ', 'indent: JASS function opener with closer below')
check(lines(ex_j)[3] == '    call Foo()', 'indent: JASS following line intact')

local ex_as = new_scratch('exist.as', 'angelscript', {
  'class Spell {',
  '    void use(){}',
  '}',
})
canned = nil
vim.api.nvim_win_set_cursor(0, { 1, 0 })
enter_after_end(ex_as)
check(lines(ex_as)[2] == '    ', 'indent: AngelScript class brace with closer below')

local ex_zn = new_scratch('exist.zn', 'zinc', {
  'library Foo {',
  '    function bar() {',
  '    }',
  '}',
})
canned = nil
vim.api.nvim_win_set_cursor(0, { 2, 0 })
enter_after_end(ex_zn)
check(lines(ex_zn)[2] == '    function bar() {', 'indent: Zinc line stays')
check(lines(ex_zn)[3] == '        ', 'indent: Zinc brace indented one unit')

-- opens_block covers the keywords without `{` too.
check(refactor.opens_block('    if x then') == true, 'opens_block: JASS then')
check(refactor.opens_block('    elseif y then') == true, 'opens_block: JASS elseif')
check(refactor.opens_block('private method foo takes nothing returns nothing') == true,
  'opens_block: vJASS private method')
check(refactor.opens_block('        if (x)') == true, 'opens_block: Zinc/AngelScript if')
check(refactor.opens_block('    call Foo()') == false, 'opens_block: plain call')

refactor.content = original_content
refactor.content_async = original_content_async
for _, b in ipairs({ plain_buf, closer_buf, if_buf, as_buf, pair_buf, ex_j, ex_as, ex_zn }) do
  vim.api.nvim_buf_delete(b, { force = true })
end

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
