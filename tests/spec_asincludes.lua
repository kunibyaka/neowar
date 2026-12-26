-- :Wc3AsIncludes: AngelScript #include resolution, focus and project pickers.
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
    if type(it) == 'table' then return tostring(it.label or it.rel or it.name or '') end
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
local asincludes = require('neowar.asincludes')

local function finish()
  if failures > 0 then
    io.write(('spec_asincludes: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_asincludes: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src/Scripts/Sub', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, table.concat({
  '[code]', 'sources=src', '',
  '[map]', 'root=root', '',
  '[build]', 'script=as', '',
  '[test]', 'ujapi=1', '',
}, '\n'))
local entry = dir .. '/src/war3map.as'
util.write_file(entry, table.concat({
  '#include "helper.as"',
  '#include "Scripts\\\\deep.as"',
  '#include "missing.as"',
  'void main() {}',
  '',
}, '\n'))
local helper_path = dir .. '/src/helper.as'
util.write_file(helper_path, 'void helper() {}\n')
local deep_path = dir .. '/src/Scripts/deep.as'
util.write_file(deep_path, '#include "Sub\\\\leaf.as"\nvoid deep() {}\n')
local leaf_path = dir .. '/src/Scripts/Sub/leaf.as'
util.write_file(leaf_path, 'void leaf() {}\n')
local stray_path = dir .. '/src/stray.as'
util.write_file(stray_path, 'void stray() {}\n')

-- Parsing includes (quotes/angle, comments ignored by matching).
local parsed = asincludes.scan_includes('#include "a.as"\n  #include <b/c.as>\n// #include "no.as"\n')
check(#parsed == 2 and parsed[1].name == 'a.as' and parsed[1].line == 1
  and parsed[2].name == 'b/c.as' and parsed[2].line == 2,
  'scan: finds quoted and angle includes with lines')

-- Model: resolution, graph reachability and missing includes.
local model = asincludes._model(dir, manifest_path)
check(#model.files == 5, 'model: scans all 5 .as files (' .. #model.files .. ')')
local rec = model.records['src/war3map.as']
check(rec and rec.status == 'entry' and #rec.includes == 3,
  'model: war3map.as is the entry with 3 includes')
check(rec.includes[1].target == 'src/helper.as' and not rec.includes[1].missing
  and rec.includes[2].target == 'src/Scripts/deep.as' and not rec.includes[2].missing
  and rec.includes[3].missing and rec.includes[3].target == nil,
  'model: resolves beside, backslash path and reports missing include')
local deep_rec = model.records['src/Scripts/deep.as']
check(deep_rec and #deep_rec.includes == 1
  and deep_rec.includes[1].target == 'src/Scripts/Sub/leaf.as'
  and deep_rec.status == 'included',
  'model: nested include resolves beside its file and is marked included')
local stray_rec = model.records['src/stray.as']
check(stray_rec and stray_rec.status == 'stray' and #stray_rec.includes == 0,
  'model: unreferenced .as is marked stray')

-- Focus mode from the current .as buffer: list includes and jump.
vim.cmd.edit(vim.fn.fnameescape(entry))
select_log, select_queue, notifications = {}, { 'src/Scripts/deep.as' }, {}
asincludes.open({})
local fitems = select_log[1] and select_log[1].items or {}
local fopts = select_log[1] and select_log[1].opts or {}
check(#fitems == 3 and fopts.format_item(fitems[1]):find('helper.as', 1, true) ~= nil
  and fopts.format_item(fitems[1]):find('src/helper.as', 1, true) ~= nil
  and fopts.format_item(fitems[3]):find('MISSING', 1, true) ~= nil,
  'focus: lists includes with resolved targets and MISSING')
local fpv = table.concat(fopts.preview(fitems[1]), '\n')
check(fpv:find('include: helper.as', 1, true) ~= nil
  and fpv:find('resolved: src/helper.as', 1, true) ~= nil
  and fpv:find('open the included file', 1, true) ~= nil,
  'focus: preview shows source, line and resolved path')
check(vim.api.nvim_buf_get_name(0) == deep_path,
  'focus: Enter opens the resolved included file')

-- Missing include selection warns, does not open.
vim.cmd.edit(vim.fn.fnameescape(entry))
select_log, select_queue, notifications = {}, { 'missing.as' }, {}
asincludes.open({})
check(notified('missing include "missing.as" in src/war3map.as'),
  'focus: choosing a missing include reports a warning')

-- Project mode: labels statuses, previews graph and opens chosen file.
select_log, select_queue = {}, { 'stray.as' }
asincludes.open({ '--project', dir })
local pitems = select_log[1] and select_log[1].items or {}
local popts = select_log[1] and select_log[1].opts or {}
local labels = {}
for _, it in ipairs(pitems) do labels[#labels + 1] = popts.format_item(it) end
local ltext = table.concat(labels, '\n')
check(#pitems == 5 and ltext:find('[entry] src/war3map.as', 1, true) ~= nil
  and ltext:find('[included] src/helper.as', 1, true) ~= nil
  and ltext:find('[stray] src/stray.as', 1, true) ~= nil
  and ltext:find('1 MISSING', 1, true) ~= nil,
  'project: labels entries, included files, stray files and missing count')
local entry_rec = nil
for _, it in ipairs(pitems) do if it.rel == 'src/war3map.as' then entry_rec = it end end
local ppv = table.concat(popts.preview(entry_rec), '\n')
check(ppv:find('status: entry', 1, true) ~= nil
  and ppv:find('line 3: #include "missing.as" -> MISSING', 1, true) ~= nil
  and ppv:find('line 2: #include "Scripts\\\\deep.as" -> src/Scripts/deep.as', 1, true) ~= nil,
  'project: preview shows status and include lines with targets')
check(vim.api.nvim_buf_get_name(0) == stray_path,
  'project: Enter opens the chosen .as file')

-- Explicit file argument switches to focus mode.
select_log, select_queue = {}, { false }
asincludes.open({ entry })
check(#select_log == 1 and #select_log[1].items == 3,
  'open: explicit .as file opens its include list')

-- Empty include list reports info.
select_log, select_queue, notifications = {}, { false }, {}
asincludes.open({ stray_path })
check(#select_log == 0 and notified('has no #include lines'),
  'focus: file with no includes reports info')

vim.fn.delete(dir, 'rf')
finish()
