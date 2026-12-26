-- :Wc3ImageEdit interactive operation builder and image_edit call.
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
local input_log, input_queue = {}, {}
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
    if type(it) == 'table' then return tostring(it.label or '') end
    return tostring(it)
  end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end
vim.ui.input = function(opts, cb)
  input_log[#input_log + 1] = opts
  local v = table.remove(input_queue, 1)
  if type(v) == 'function' then v = v(opts) end
  if v == nil then return cb(nil) end
  cb(v)
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local agent = require('neowar.agent')
local imageedit = require('neowar.imageedit')

local function finish()
  if failures > 0 then
    io.write(('spec_imageedit: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_imageedit: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n')
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(main_path))
local pic = dir .. '/pic.png'
util.write_file(pic, 'not really an image')

-- Parsing helpers.
check(imageedit._parse_resize('32x16').width == 32 and imageedit._parse_resize('32x16').height == 16
  and imageedit._parse_resize('64').width == 64 and imageedit._parse_resize('64').height == nil
  and imageedit._parse_resize('nope') == nil,
  'parse: resize width, widthxheight and invalid')
local crop = imageedit._parse_crop('1,2,3,4')
check(crop and crop.x == 1 and crop.y == 2 and crop.width == 3 and crop.height == 4
  and imageedit._parse_crop('1,2,3') == nil,
  'parse: crop x,y,width,height')
check(imageedit._describe_op({ op = 'rotate', turns = 2 }) == 'rotate 180° clockwise'
  and imageedit._describe_op({ op = 'flip', axis = 'y' }) == 'flip vertically'
  and imageedit._describe_op({ op = 'resize', width = 32, height = 16 }) == 'resize to 32x16',
  'describe: operation labels')
local def = imageedit._default_out('/p/icon.blp')
check(def == '/p/icon_edit.blp', 'default: output path beside the source')

-- Full interactive sequence with --to.
local calls = {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  if name ~= 'image_edit' then return cb(nil, 'unexpected ' .. name) end
  cb('/tmp/out.png: 32x16 (was 64x64), 123 bytes', nil)
end
local out = dir .. '/edited.png'
select_log, select_queue, input_log, input_queue, notifications = {}, {
  'Trim', 'Square', 'Rotate 90', 'Flip horizontally', 'Resize', 'Crop', 'Apply and save',
}, {}, { '32x16', '1,2,3,4' }, {}
imageedit.open({ pic, '--to=' .. out, '--quality=80' })
check(#calls == 1 and calls[1].name == 'image_edit'
  and calls[1].args.from == pic and calls[1].args.path == out
  and calls[1].args.quality == 80,
  'image edit: calls image_edit with source, output and quality')
local ops = calls[1].args.ops
check(type(ops) == 'table' and #ops == 6
  and ops[1].op == 'trim' and ops[2].op == 'square'
  and ops[3].op == 'rotate' and ops[3].turns == 1
  and ops[4].op == 'flip' and ops[4].axis == 'x'
  and ops[5].op == 'resize' and ops[5].width == 32 and ops[5].height == 16
  and ops[6].op == 'crop' and ops[6].x == 1 and ops[6].y == 2
  and ops[6].width == 3 and ops[6].height == 4,
  'image edit: operations collected in menu order')
check(#select_log >= 7 and select_log[#select_log].opts.preview,
  'image edit: menu reopens after each operation and preview is provided')
local last_preview = table.concat(select_log[#select_log].opts.preview(select_log[#select_log].items[1]), '\n')
check(last_preview:find('output: ' .. out, 1, true) ~= nil
  and last_preview:find('crop 1,2 3x4', 1, true) ~= nil
  and last_preview:find('run image_edit', 1, true) ~= nil,
  'image edit: apply preview lists the collected operations')
check(notified('32x16 (was 64x64), 123 bytes'), 'image edit: success message shown')
check(#vim.tbl_filter(function(x) return x.args and x.args.path == out end, calls) == 1,
  'image edit: --to skips the output prompt')

-- Without --to: prompts for output with the default path.
calls, select_log, select_queue, input_log, input_queue = {}, {}, {
  'Rotate 180', 'Power of two', 'Undo last', 'Apply and save',
}, {}, { function(opts)
  check(opts.prompt:find('Save edited image', 1, true) ~= nil
    and opts.default == dir .. '/pic_edit.png',
    'output prompt: default is <stem>_edit.<ext> (got ' .. tostring(opts.default) .. ')')
  return dir .. '/interactive.jpg'
end }
imageedit.open({ pic })
check(#calls == 1 and calls[1].args.path == dir .. '/interactive.jpg'
  and #calls[1].args.ops == 1
  and calls[1].args.ops[1].op == 'rotate' and calls[1].args.ops[1].turns == 2,
  'image edit: Undo last removes the last operation; output prompt used')
check(#input_log == 1, 'output prompt: asked once')

-- Cancel does not run image_edit.
calls, select_log, select_queue, input_log, input_queue = {}, {}, { 'Trim', 'Cancel' }, {}, {}
imageedit.open({ pic, '--to=' .. out })
check(#calls == 0, 'image edit: cancel closes without calling image_edit')

-- Clear all operations.
calls, select_log, select_queue = {}, {}, { 'Trim', 'Square', 'Clear all', 'Apply and save' }
imageedit.open({ pic, '--to=' .. out })
check(#calls == 1 and #calls[1].args.ops == 0, 'image edit: clear all empties operations')

-- Invalid resize input prompts again and does not add an op.
calls, select_log, select_queue, input_log, input_queue, notifications = {}, {}, {
  'Resize', 'Cancel',
}, {}, { 'abc', '48' }, {}
imageedit.open({ pic, '--to=' .. out })
check(notified('resize expects WIDTH or WIDTHxHEIGHT') and #calls == 0,
  'image edit: invalid resize input reports an error and reopens menu')

-- Missing/non-image file notice.
notifications = {}
imageedit.open({ dir .. '/missing.png' })
check(notified('cannot read'), 'image edit: missing file reported')

vim.fn.delete(dir, 'rf')
finish()
