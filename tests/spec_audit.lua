-- :Wc3MissingAssets / :Wc3AssetAudit: game_missing into quickfix and picker.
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
    if type(it) == 'table' then return tostring(it.label or it.path or '') end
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
local audit = require('neowar.audit')

local function finish()
  if failures > 0 then
    io.write(('spec_audit: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_audit: OK\n')
  io.flush()
  os.exit(0)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n\n[map]\nroot=root\n')
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\nendfunction\n')
local w3u_path = dir .. '/root/war3map.w3u'
util.write_file(w3u_path, 'dummy')
vim.cmd.edit(vim.fn.fnameescape(main_path))

local calls = {}
local responses = {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  local r = table.remove(responses, 1)
  if name ~= 'game_missing' then return cb(nil, 'unexpected ' .. name) end
  cb(r, nil)
end
local function respond(r) responses[#responses + 1] = r end

-- Path resolution for `at`.
local at_file, at_line = audit._locate_at(manifest_path, 'war3map.w3u h000 ufil')
check(at_file == w3u_path and at_line == 1,
  'locate: object file in the map root found for at')
local j_file, j_line = audit._locate_at(manifest_path, 'war3map.j:12')
check(j_file == nil and j_line == 12,
  'locate: script at extracts the line even without a disk file')

-- Missing list: quickfix entries, picker, preview and copy on Enter.
calls, select_log, select_queue, notifications = {}, {}, { 'Grunt.mdx' }, {}
respond({
  checked = 5,
  missing = {
    { path = 'Units\\Orc\\Grunt\\Grunt.mdx', kind = 'model', at = 'war3map.w3u h000 ufil' },
    { path = 'Sound\\Rain.wav', kind = 'sound', at = 'war3map.w3s gg_snd_Rain' },
    { path = 'ReplaceableTextures\\BTNTest.blp', kind = 'texture', at = 'war3map.j:12' },
  },
})
audit.missing_assets({})
check(#calls == 1 and calls[1].name == 'game_missing'
  and calls[1].args.project == manifest_path and calls[1].opts.cwd == dir,
  'missing assets: calls game_missing with project manifest')
local qf = vim.fn.getqflist()
local title = vim.fn.getqflist({ title = 0 }).title
check(title == 'WC3 Missing Assets' and #qf == 3,
  ('missing assets: quickfix has 3 items and title (%d, %s)'):format(#qf, tostring(title)))
check(qf[1].bufnr > 0 and vim.fn.bufname(qf[1].bufnr) == w3u_path
  and qf[1].lnum == 1 and qf[1].type == 'W'
  and qf[1].text:find('missing model: Units\\Orc\\Grunt\\Grunt.mdx', 1, true) ~= nil
  and qf[1].text:find('named at war3map.w3u h000 ufil', 1, true) ~= nil,
  'missing assets: quickfix item points at the map object file')
check(qf[3].text:find('missing texture', 1, true) ~= nil
  and qf[3].text:find('war3map.j:12', 1, true) ~= nil,
  'missing assets: script/other entries become text quickfix warnings')
local sitems = select_log[1] and select_log[1].items or {}
local sopts = select_log[1] and select_log[1].opts or {}
check(#sitems == 3 and sopts.format_item(sitems[1]):find('model', 1, true) ~= nil
  and sopts.format_item(sitems[1]):find('Grunt.mdx', 1, true) ~= nil
  and sopts.format_item(sitems[1]):find('war3map.w3u h000 ufil', 1, true) ~= nil,
  'missing assets: picker label shows kind, path and where named')
local pv = table.concat(sopts.preview(sitems[1]), '\n')
check(pv:find('kind:      model', 1, true) ~= nil
  and pv:find('named at:  war3map.w3u h000 ufil', 1, true) ~= nil
  and pv:find('copy the missing path', 1, true) ~= nil,
  'missing assets: preview explains the missing asset')
check(vim.fn.getreg('"') == 'Units\\Orc\\Grunt\\Grunt.mdx'
  and notified('copied missing path Units\\Orc\\Grunt\\Grunt.mdx'),
  'missing assets: Enter copies the missing path')
check(notified('3 missing asset(s) of 5 checked'), 'missing assets: summary notice shown')

-- Clean result: no picker, empty quickfix, info message.
calls, select_log, select_queue, notifications = {}, {}, { false }, {}
respond({ checked = 2, missing = {} })
audit.missing_assets({ dir })
check(#select_log == 0 and #vim.fn.getqflist() == 0
  and notified('checked 2 named asset reference(s); none missing'),
  'missing assets: clean map reports none missing and clears quickfix')

-- Tool error.
calls, select_log, notifications = {}, {}, {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = args }
  cb(nil, 'no game folders')
end
audit.missing_assets({})
check(notified('missing assets: no game folders'), 'missing assets: tool error is reported')

vim.fn.delete(dir, 'rf')
finish()
