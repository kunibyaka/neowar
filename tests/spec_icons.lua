-- :Wc3IconSets and :Wc3IconPreview.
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
local icons = require('neowar.icons')

local function finish()
  if failures > 0 then
    io.write(('spec_icons: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_icons: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/icons', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n')
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(main_path))

-- Icon sets: list, preview and copying the set name.
local calls = {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  if name ~= 'icon_sets' then return cb(nil, 'unexpected ' .. name) end
  cb({
    source = dir .. '/icons', default = 'classic', quality = 90,
    sets = {
      { name = 'classic', title = 'Classic', own = false, params = {},
        variants = {
          { name = 'BTN', path = 'ReplaceableTextures\\CommandButtons\\BTN%name%.blp' },
          { name = 'DISBTN', path = 'ReplaceableTextures\\CommandButtonsDisabled\\DISBTN%name%.blp' },
        }, issues = {} },
      { name = 'my', title = 'My Set', own = true,
        params = { { name = 'grade', default = 'common', values = { 'common', 'rare' } } },
        variants = { { name = 'BTN', path = 'MyIcons\\BTN%name%.blp' } },
        issues = { 'line 1: bad param' } },
    },
  }, nil)
end
select_log, select_queue, notifications = {}, { 'my' }, {}
icons.icon_sets({})
check(#calls == 1 and calls[1].name == 'icon_sets' and calls[1].args.project == dir
  and calls[1].opts.cwd == dir,
  'icon sets: calls icon_sets with the project folder')
local sitems = select_log[1] and select_log[1].items or {}
local sopts = select_log[1] and select_log[1].opts or {}
check(#sitems == 2 and sopts.format_item(sitems[1]):find('classic', 1, true) ~= nil
  and sopts.format_item(sitems[1]):find('[default]', 1, true) ~= nil
  and sopts.format_item(sitems[2]):find('[project]', 1, true) ~= nil
  and sopts.format_item(sitems[2]):find('1 issue(s)', 1, true) ~= nil,
  'icon sets: labels show title, project/default and issues')
local spv = table.concat(sopts.preview(sitems[2]), '\n')
check(spv:find('source:  ' .. dir .. '/icons', 1, true) ~= nil
  and spv:find('grade: default=common values: common, rare', 1, true) ~= nil
  and spv:find('BTN          MyIcons\\BTN%name%.blp', 1, true) ~= nil
  and spv:find('line 1: bad param', 1, true) ~= nil
  and spv:find('copy the set name', 1, true) ~= nil,
  'icon sets: preview shows source, params, variants, issues')
check(vim.fn.getreg('"') == 'my' and notified('copied icon set name my'),
  'icon sets: Enter copies the set name')

-- Icon preview: content parsing, PNG writing, picker and viewer.
local pic = dir .. '/icons/pic.png'
util.write_file(pic, 'source image bytes')
local orig_content = agent.call_tool_content
local content_calls = {}
agent.call_tool_content = function(name, args, opts, cb)
  content_calls[#content_calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  cb({ content = {
    { type = 'text', text = 'pic by Classic (classic)' },
    { type = 'text', text = 'BTN: ReplaceableTextures\\CommandButtons\\BTNpic.blp' },
    { type = 'image', mimeType = 'image/png', data = vim.base64.encode('PNGDATA1') },
    { type = 'text', text = 'DISBTN: ReplaceableTextures\\CommandButtonsDisabled\\DISBTNpic.blp' },
    { type = 'image', mimeType = 'image/png', data = vim.base64.encode('PNGDATA2') },
    { type = 'text', text = 'PASBTN: missing something' },
  } }, nil)
end
local opened = {}
local orig_open = agent.open_external
agent.open_external = function(path) opened[#opened + 1] = path end
select_log, select_queue, notifications, content_calls = {}, { 'BTN' }, {}, {}
icons.icon_preview({ pic, '--set=classic', '--params=grade=rare,frame=gold' })
check(#content_calls == 1 and content_calls[1].name == 'icon_preview'
  and content_calls[1].args.path == pic and content_calls[1].args.set == 'classic'
  and content_calls[1].args.params.grade == 'rare'
  and content_calls[1].args.params.frame == 'gold',
  'icon preview: calls icon_preview through MCP content with set and params')
local out_dir = dir .. '/.wc3/icons/pic'
check(util.read_file(out_dir .. '/BTN.png') == 'PNGDATA1'
  and util.read_file(out_dir .. '/DISBTN.png') == 'PNGDATA2'
  and util.read_file(out_dir .. '/PASBTN.png') == nil,
  'icon preview: writes generated variant PNGs under .wc3/icons/<name>')
check(notified('wrote 2 image(s)'), 'icon preview: reports written images')
local pitems = select_log[1] and select_log[1].items or {}
local popts = select_log[1] and select_log[1].opts or {}
check(#pitems == 3 and popts.format_item(pitems[1]):find('BTN', 1, true) ~= nil
  and popts.format_item(pitems[1]):find('BTNpic.blp', 1, true) ~= nil
  and popts.format_item(pitems[1]):find('[preview:', 1, true) ~= nil
  and popts.format_item(pitems[3]):find('PASBTN', 1, true) ~= nil,
  'icon preview: picker lists variants with target paths and preview files')
local ppv = table.concat(popts.preview(pitems[1]), '\n')
check(ppv:find('pic by Classic (classic)', 1, true) ~= nil
  and ppv:find('target:  ReplaceableTextures\\CommandButtons\\BTNpic.blp', 1, true) ~= nil
  and ppv:find('written: ' .. out_dir .. '/BTN.png', 1, true) ~= nil
  and ppv:find('Enter: open the preview image', 1, true) ~= nil,
  'icon preview: preview shows header, map target and written file')
check(opened[1] == out_dir .. '/BTN.png', 'icon preview: Enter opens the written PNG externally')

-- --out overrides the output folder; parsed content helper.
local h2, e2 = icons._parse_content({
  { type = 'text', text = 'header' },
  { type = 'text', text = 'BTN: map/path.blp' },
  { type = 'image', data = 'abc' },
})
check(h2 == 'header' and #e2 == 1 and e2[1].name == 'BTN'
  and e2[1].detail == 'map/path.blp' and e2[1].image == 'abc',
  'icon preview: parses MCP content sequence')
local custom = dir .. '/custom_icons'
select_log, select_queue = {}, { false }
icons.icon_preview({ '--from=' .. pic, '--out=' .. custom })
check(util.read_file(custom .. '/BTN.png') == 'PNGDATA1', 'icon preview: --out overrides output dir')

-- Content with no images (all errors) still reports a picker with messages.
agent.call_tool_content = function(name, args, opts, cb)
  _ = name; _ = args; _ = opts
  cb({ content = {
    { type = 'text', text = 'bad by Classic (classic)' },
    { type = 'text', text = 'BTN: cannot encode' },
  } }, nil)
end
select_log, select_queue, notifications = {}, { false }, {}
icons.icon_preview({ pic })
local eitems = select_log[1] and select_log[1].items or {}
check(#eitems == 1 and eitems[1].detail == 'cannot encode'
  and table.concat(select_log[1].opts.preview(eitems[1]), '\n'):find('could not be made', 1, true) ~= nil,
  'icon preview: failed variants are listed with their error')

agent.call_tool_content = orig_content
agent.open_external = orig_open
vim.fn.delete(dir, 'rf')
finish()
