-- :Wc3Symbols (document and workspace symbols picker) with a fake LSP client.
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
local symbols = require('neowar.symbols')

local function finish()
  if failures > 0 then
    io.write(('spec_symbols: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_symbols: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n')
local a_path = dir .. '/src/a.j'
local b_path = dir .. '/src/b.j'
util.write_file(a_path, table.concat({
  'library Lib',
  'function Foo takes nothing returns nothing',
  'endfunction',
  'function Bar takes nothing returns nothing',
  'endfunction',
  'endlibrary',
  '',
}, '\n'))
util.write_file(b_path, 'library Other\nfunction Baz takes nothing returns nothing\nendfunction\nendlibrary\n')
vim.cmd.edit(vim.fn.fnameescape(a_path))

-- Fake wc3 LSP client.
local requests = {}
local fake = {}
function fake:request(method, params, cb, bufnr)
  requests[#requests + 1] = { method = method, params = vim.deepcopy(params), bufnr = bufnr }
  if method == 'textDocument/documentSymbol' then
    local uri = params.textDocument.uri
    return cb(nil, {
      {
        name = 'Lib', detail = 'library', kind = 2,
        range = { start = { line = 0, character = 0 }, ['end'] = { line = 5, character = 0 } },
        selectionRange = { start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 10 } },
        children = {
          {
            name = 'Foo', detail = 'function', kind = 12,
            range = { start = { line = 1, character = 0 }, ['end'] = { line = 2, character = 0 } },
            selectionRange = { start = { line = 1, character = 9 }, ['end'] = { line = 1, character = 12 } },
          },
          {
            name = 'Bar', detail = 'function', kind = 12,
            range = { start = { line = 3, character = 0 }, ['end'] = { line = 4, character = 0 } },
            selectionRange = { start = { line = 3, character = 9 }, ['end'] = { line = 3, character = 12 } },
          },
        },
      },
    })
  elseif method == 'workspace/symbol' then
    if params.query == 'nothing' then return cb(nil, {}) end
    return cb(nil, { {
      name = 'Baz', kind = 12, container = 'Other',
      location = {
        uri = vim.uri_from_fname(b_path),
        range = { start = { line = 1, character = 9 }, ['end'] = { line = 1, character = 12 } },
      },
    } })
  end
  cb(nil, {})
end
local orig_get = vim.lsp.get_clients
vim.lsp.get_clients = function(filter)
  if filter and filter.name == 'neowar' then return { fake } end
  return orig_get(filter)
end

-- Document symbols: flattened tree, preview and jump.
requests, select_log, notifications = {}, {}, {}
select_queue = { 'Foo' }
symbols.open({})
local req1 = requests[#requests]
check(req1 and req1.method == 'textDocument/documentSymbol'
  and req1.params.textDocument.uri == vim.uri_from_fname(a_path),
  'symbols: requests document symbols for the current buffer')
local sitems = select_log[1] and select_log[1].items or {}
local sopts = select_log[1] and select_log[1].opts or {}
check(#sitems == 3 and sitems[1].name == 'Lib' and sitems[2].name == 'Foo'
  and sitems[2].depth == 1,
  'symbols: document symbols flattened with depth')
check(sopts.format_item(sitems[2]):find('Foo', 1, true) ~= nil
  and sopts.format_item(sitems[2]):find('function', 1, true) ~= nil,
  'symbols: label includes name, detail and kind')
local spv = table.concat(sopts.preview(sitems[2]), '\n')
check(spv:find('kind:    Function', 1, true) ~= nil
  and spv:find('inside:  Lib', 1, true) ~= nil
  and spv:find('function Foo takes', 1, true) ~= nil,
  'symbols: preview shows kind, parent and source context')
local pos = vim.api.nvim_win_get_cursor(0)
check(vim.api.nvim_buf_get_name(0) == a_path and pos[1] == 2 and pos[2] == 9,
  ('symbols: Enter jumps to the symbol (got %d:%d)'):format(pos[1], pos[2]))

-- Document symbol query filter.
select_log, select_queue = {}, { false }
symbols.open({ 'Bar' })
local flt = select_log[1] and select_log[1].items or {}
check(#flt == 1 and flt[1].name == 'Bar', 'symbols: document query filters items')

-- Workspace symbols: query passed, selection opens another file.
requests, select_log, select_queue = {}, {}, { 'Baz' }
symbols.open({ 'workspace', 'Baz' })
local wreq = requests[#requests]
check(wreq and wreq.method == 'workspace/symbol' and wreq.params.query == 'Baz',
  'symbols: workspace symbol request carries the query')
local witems = select_log[1] and select_log[1].items or {}
check(#witems == 1 and witems[1].name == 'Baz' and witems[1].uri == vim.uri_from_fname(b_path),
  'symbols: workspace symbol has location')
pos = vim.api.nvim_win_get_cursor(0)
check(vim.api.nvim_buf_get_name(0) == b_path and pos[1] == 2 and pos[2] == 9,
  ('symbols: workspace Enter opens the file and position (got %s %d:%d)')
    :format(vim.api.nvim_buf_get_name(0), pos[1], pos[2]))

-- No symbols reported.
requests, select_log, notifications = {}, {}, {}
symbols.open({ 'workspace', 'nothing' })
check(#select_log == 0, 'symbols: no picker when the workspace answer has no symbols')

vim.lsp.get_clients = orig_get
vim.fn.delete(dir, 'rf')
finish()
