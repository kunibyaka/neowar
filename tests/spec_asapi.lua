-- :Wc3AsApi and AS-aware :Wc3Natives (`Jass::` prefix).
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
local agent = require('neowar.agent')
local asapi = require('neowar.asapi')
local catalog = require('neowar.catalog')

local function finish()
  if failures > 0 then
    io.write(('spec_asapi: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_asapi: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
util.write_file(dir .. '/wc3.bni', '[code]\nsources=src\n')
local as_path = dir .. '/src/main.as'
util.write_file(as_path, 'void main() {\n}\n')
vim.cmd.edit(vim.fn.fnameescape(as_path))

-- Catalog contents and search.
local function has_entry(name)
  for _, it in ipairs(asapi.ENTRIES) do
    if it.name == name then return it end
  end
  return nil
end
local names = { 'string', 'array', 'dictionary', 'table', 'any', 'datetime', 'ref',
  'weakref', 'grid', 'math', 'Jass', 'print', 'FourCC', 'yield', 'createThread',
  'GetCallbackAddress', 'GetBoolexprAddress', 'std::sleep_ms', 'std::command',
  'std::string::hash64', 'std::chrono::get_ns', 'CallbackFunc', 'BoolexprFunc' }
local missing = {}
for _, n in ipairs(names) do if not has_entry(n) then missing[#missing + 1] = n end end
check(#missing == 0, 'as api: required API entries present' .. (#missing > 0 and (': ' .. table.concat(missing, ', ')) or ''))
check(#asapi.search('dictionary') >= 1 and asapi.search('dictionary')[1].name == 'dictionary',
  'as api: query filters to dictionary')
local hashes = asapi.search('hash')
local hash_names = {}
for _, it in ipairs(hashes) do hash_names[it.name] = true end
check(hash_names['std::string::hash'] and hash_names['std::string::hash64'],
  'as api: query finds std::string hash functions')
check(#asapi.search('no-such-as-entry') == 0,
  'as api: unmatched query returns no entries')

-- Picker label/preview and insertion.
local dict = has_entry('dictionary')
local label = asapi._item_label(dict)
check(label:find('class', 1, true) ~= nil and label:find('dictionary', 1, true) ~= nil
  and label:find('scriptdictionary', 1, true) ~= nil,
  'as api: label shows kind, name and summary')
local pv = table.concat(asapi._item_preview(dict), '\n')
check(pv:find('set(key, value)', 1, true) ~= nil
  and pv:find('insert dictionary at the cursor', 1, true) ~= nil,
  'as api: preview shows documentation and insertion hint')
select_log, select_queue, notifications = {}, { 'dictionary' }, {}
vim.api.nvim_buf_set_lines(0, 0, -1, false, { '  ' })
vim.api.nvim_win_set_cursor(0, { 1, 1 })
asapi.open({ 'dictionary' })
local has_dict = false
for _, it in ipairs(select_log[1].items) do if it.name == 'dictionary' then has_dict = true end end
check(#select_log[1].items >= 1 and has_dict,
  'as api: picker lists the filtered entry')
local inserted = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
check(inserted == '  dictionary' and notified('inserted dictionary'),
  'as api: Enter inserts the API name at the cursor (got ' .. vim.inspect(inserted) .. ')')

-- :Wc3Natives in an AngelScript buffer inserts Jass::Name.
local calls = {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  if name ~= 'jass_natives' then return cb(nil, 'unexpected ' .. name) end
  cb({
    total = 1,
    items = { {
      name = 'KillUnit', kind = 'native', script = 'common.j', line = 123,
      declaration = 'native KillUnit takes unit whichUnit returns nothing',
      comment = 'Kills a unit.',
    } },
  }, nil)
end
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'call ' })
vim.api.nvim_win_set_cursor(0, { 1, 4 })
select_log, select_queue, notifications = {}, { 'KillUnit' }, {}
catalog.natives({ 'KillUnit' })
local nitems = select_log[1].items
local nopts = select_log[1].opts
check(calls[1].name == 'jass_natives' and calls[1].args.path == as_path,
  'as natives: calls jass_natives with the AS project file')
check(nopts.format_item(nitems[1]):find('Jass::KillUnit', 1, true) ~= nil
  and table.concat(nopts.preview(nitems[1]), '\n'):find('as name:     Jass::KillUnit', 1, true) ~= nil,
  'as natives: label and preview show the Jass:: namespace name')
local nline = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
check(nline == 'call Jass::KillUnit',
  'as natives: Enter inserts Jass::KillUnit (got ' .. vim.inspect(nline) .. ')')
check(notified('inserted Jass::KillUnit'), 'as natives: notification shows Jass:: name')

-- --as forces the prefix in a JASS buffer too.
local j_path = dir .. '/src/main.j'
util.write_file(j_path, 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(j_path))
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'call ' })
vim.api.nvim_win_set_cursor(0, { 1, 4 })
select_log, select_queue = {}, { 'KillUnit' }
catalog.natives({ '--as', 'KillUnit' })
local jline = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
check(jline == 'call Jass::KillUnit',
  'as natives: --as flag prefixes Jass:: in a JASS buffer (got ' .. vim.inspect(jline) .. ')')

vim.fn.delete(dir, 'rf')
finish()
