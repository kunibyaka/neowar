-- :Wc3Regions, :Wc3Cameras, :Wc3Sounds, :Wc3Imports and
-- :Wc3MinimapIcons pickers (tool calls, labels, previews, query and
-- section jump in the decoded map files).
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
local mapmeta = require('neowar.mapmeta')

local function finish()
  if failures > 0 then
    io.write(('spec_mapmeta: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_mapmeta: OK\n')
  io.flush()
  os.exit(0)
end

local function call_tool(name, args)
  local res, err = nil, nil
  agent.call_tool(name, args, {}, function(r, e)
    res, err = r, e
  end)
  vim.wait(15000, function() return res ~= nil or err ~= nil end, 10, false)
  assert(not err, 'tool ' .. name .. ': ' .. tostring(err))
  return res
end

-- Fixture project with a new map and one file of each metadata kind.
local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n\n[map]\nroot=root\n')
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\nendfunction\n')
call_tool('map_new', { project = dir })
local w3r_path = dir .. '/root/war3map.w3r'
call_tool('w3r_new', { path = w3r_path,
  values = { name = 'Spawn', left = -10, bottom = -20, right = 30, top = 40 } })
call_tool('w3r_new', { path = w3r_path,
  values = { name = 'Shop', left = 100, bottom = 0, right = 256, top = 128, weather = 'RAhr' } })
local w3c_path = dir .. '/root/war3map.w3c'
call_tool('w3c_new', { path = w3c_path, values = { name = 'Intro', target_x = 1, target_y = 2 } })
call_tool('w3c_new', { path = w3c_path, values = { name = 'Outro', target_x = 10, target_y = 20, field_of_view = 90 } })
local w3s_path = dir .. '/root/war3map.w3s'
call_tool('w3s_new', { path = w3s_path,
  values = { name = 'gg_snd_Rain', file = 'Sound\\Ambient\\Rain.wav' } })
call_tool('w3s_new', { path = w3s_path,
  values = { name = 'gg_snd_Thunder', file = 'Sound\\Ambient\\Thunder.wav',
    flags = 6, volume = 80 } })
local imp_path = dir .. '/root/war3map.imp'
util.write_file(imp_path, '')
call_tool('imp_write', { path = imp_path, text = table.concat({
  '[imp]', 'version=1',
  'file=13,"war3mapImported\\Icon.blp"',
  'file=10,"Units\\Human\\Footman\\Footman.mdx"',
  '',
}, '\n') })
local mmp_path = dir .. '/root/war3map.mmp'
util.write_file(mmp_path, '')
call_tool('mmp_write', { path = mmp_path, text = table.concat({
  '[mmp]', 'version=0',
  '', '[icon]', 'kind=0', 'x=10', 'y=20', 'color=255,3,3,255',
  '', '[icon]', 'kind=2', 'x=180', 'y=32', 'color=0,0,255,255',
  '',
}, '\n') })
vim.cmd.edit(vim.fn.fnameescape(main_path))

local orig_call = agent.call_tool
local calls = {}
agent.call_tool = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  return orig_call(name, args, opts, cb)
end
local function wait_select(n)
  return vim.wait(15000, function() return #select_log >= (n or 1) end, 10, false)
end
local function pick_and_lines(n)
  local log = select_log[n]
  return (log and log.items or {}), (log and log.opts or {})
end

-- Regions: label/preview, query filter, jump to [Shop].
select_log, select_queue, notifications, calls = {}, { false }, {}, {}
mapmeta.regions({})
check(wait_select(1), 'regions: picker opened')
check(calls[1] and calls[1].name == 'w3r_list' and calls[1].args.path == w3r_path
  and calls[1].args.project == manifest_path,
  'regions: calls w3r_list with map path and project')
local ritems, ropts = pick_and_lines(1)
check(#ritems == 2 and ropts.format_item(ritems[1]):find('[Spawn]', 1, true) ~= nil
  and ropts.format_item(ritems[1]):find('gg_rct_Spawn', 1, true) ~= nil,
  'regions: label shows name and script variable: ' .. ropts.format_item(ritems[1]))
local rpv = table.concat(ropts.preview(ritems[2]), '\n')
check(rpv:find('variable:  gg_rct_Shop', 1, true) ~= nil
  and rpv:find('left:      100', 1, true) ~= nil
  and rpv:find('size:      156 × 128', 1, true) ~= nil
  and rpv:find('RAhr', 1, true) ~= nil
  and rpv:find('Enter: open war3map.w3r', 1, true) ~= nil,
  'regions: preview shows rect, size, weather and jump hint')
select_log, select_queue = {}, { false }
mapmeta.regions({ 'Shop' })
check(wait_select(1), 'regions: query picker opened')
local rq = pick_and_lines(1)
check(#rq == 1 and rq[1].name == 'Shop', 'regions: query filters to one region')
select_log, select_queue = {}, { '[Shop]' }
mapmeta.regions({})
check(wait_select(1), 'regions: jump picker opened')
local rlines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local rpos = vim.api.nvim_win_get_cursor(0)
check(vim.api.nvim_buf_get_name(0):find('war3map.w3r', 1, true) ~= nil
  and vim.bo.filetype == 'w3r' and rlines[rpos[1]] == '[Shop]',
  ('regions: Enter opens war3map.w3r at [Shop] (line %d: %s)')
    :format(rpos[1], tostring(rlines[rpos[1]])))

-- Cameras.
select_log, select_queue, notifications, calls = {}, { false }, {}, {}
mapmeta.cameras({})
check(wait_select(1), 'cameras: picker opened')
check(calls[1] and calls[1].name == 'w3c_list' and calls[1].args.path == w3c_path
  and calls[1].args.project == nil,
  'cameras: calls w3c_list with map path only')
local citems, copts = pick_and_lines(1)
local cpv = table.concat(copts.preview(citems[2]), '\n')
check(#citems == 2 and copts.format_item(citems[2]):find('[Outro]', 1, true) ~= nil
  and cpv:find('target_x:    10', 1, true) ~= nil
  and cpv:find('field_of_view: 90', 1, true) ~= nil,
  'cameras: list/preview show name, target and field of view')
select_log, select_queue = {}, { 'Outro' }
mapmeta.cameras({})
check(wait_select(1), 'cameras: jump picker opened')
local clines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local cpos = vim.api.nvim_win_get_cursor(0)
check(vim.api.nvim_buf_get_name(0):find('war3map.w3c', 1, true) ~= nil
  and vim.bo.filetype == 'w3c' and clines[cpos[1]] == '[Outro]',
  ('cameras: Enter opens war3map.w3c at [Outro] (line %d: %s)')
    :format(cpos[1], tostring(clines[cpos[1]])))
select_log, select_queue = {}, { false }
mapmeta.cameras({ 'Outro' })
check(wait_select(1) and #(pick_and_lines(1)) == 1, 'cameras: query filters to Outro')

-- Sounds.
select_log, select_queue, notifications, calls = {}, { false }, {}, {}
mapmeta.sounds({})
check(wait_select(1), 'sounds: picker opened')
local sitems, sopts = pick_and_lines(1)
local slabel = sopts.format_item(sitems[2])
local spv = table.concat(sopts.preview(sitems[2]), '\n')
check(calls[1] and calls[1].name == 'w3s_list' and calls[1].args.path == w3s_path
  and calls[1].args.project == manifest_path,
  'sounds: calls w3s_list with map path and project')
check(#sitems == 2 and slabel:find('gg_snd_Thunder', 1, true) ~= nil
  and slabel:find('3D sound', 1, true) ~= nil
  and spv:find('volume:      80', 1, true) ~= nil
  and spv:find('flags:       0x6 (3D sound, stop when out of range)', 1, true) ~= nil
  and spv:find('Sound\\Ambient\\Thunder.wav', 1, true) ~= nil,
  'sounds: label/preview show file, volume and decoded flags')
select_log, select_queue = {}, { 'gg_snd_Thunder' }
mapmeta.sounds({})
check(wait_select(1), 'sounds: jump picker opened')
local slines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local spos = vim.api.nvim_win_get_cursor(0)
check(vim.api.nvim_buf_get_name(0):find('war3map.w3s', 1, true) ~= nil
  and vim.bo.filetype == 'w3s' and slines[spos[1]] == '[gg_snd_Thunder]',
  ('sounds: Enter opens war3map.w3s at [gg_snd_Thunder] (line %d: %s)')
    :format(spos[1], tostring(slines[spos[1]])))

-- Imports.
select_log, select_queue, notifications, calls = {}, { false }, {}, {}
mapmeta.imports({})
check(wait_select(1), 'imports: picker opened')
local iitems, iopts = pick_and_lines(1)
local ipv = table.concat(iopts.preview(iitems[2]), '\n')
check(calls[1] and calls[1].name == 'imp_list' and calls[1].args.path == imp_path
  and calls[1].args.project == nil,
  'imports: calls imp_list with map path only')
check(#iitems == 2 and iopts.format_item(iitems[1]):find('war3mapImported\\Icon.blp', 1, true) ~= nil
  and iopts.format_item(iitems[1]):find('custom path', 1, true) ~= nil
  and ipv:find('Units\\Human\\Footman\\Footman.mdx', 1, true) ~= nil
  and ipv:find('in map:', 1, true) ~= nil
  and ipv:find('flags:     0x0A', 1, true) ~= nil,
  'imports: label/preview show path, in-map path and flags')
select_log, select_queue = {}, { 'Footman.mdx' }
mapmeta.imports({})
check(wait_select(1), 'imports: jump picker opened')
local ilines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local ipos = vim.api.nvim_win_get_cursor(0)
local iline = ilines[ipos[1]] or ''
check(vim.api.nvim_buf_get_name(0):find('war3map.imp', 1, true) ~= nil
  and vim.bo.filetype == 'imp'
  and iline == 'war3mapImported\\Footman.mdx',
  ('imports: Enter opens war3map.imp at the second path line (line %d: %s)')
    :format(ipos[1], iline))

-- Minimap icons.
select_log, select_queue, notifications, calls = {}, { false }, {}, {}
mapmeta.minimap_icons({})
check(wait_select(1), 'minimap icons: picker opened')
local mitems, mopts = pick_and_lines(1)
local mlabels = {}
for _, it in ipairs(mitems) do mlabels[#mlabels + 1] = mopts.format_item(it) end
local mpv = table.concat(mopts.preview(mitems[2]), '\n')
check(calls[1] and calls[1].name == 'mmp_list' and calls[1].args.path == mmp_path
  and calls[1].args.project == nil,
  'minimap icons: calls mmp_list with map path only')
check(#mitems == 2 and mlabels[1]:find('gold mine', 1, true) ~= nil
  and mlabels[2]:find('start location', 1, true) ~= nil
  and mpv:find('kind:      start location (2)', 1, true) ~= nil
  and mpv:find('color:     0,0,255,255  #0000FF', 1, true) ~= nil,
  'minimap icons: labels and preview show kind, position and color')
select_log, select_queue = {}, { '#1' }
mapmeta.minimap_icons({})
check(wait_select(1), 'minimap icons: jump picker opened')
local mlines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
local mpos = vim.api.nvim_win_get_cursor(0)
local icon_sections = 0
for i = 1, mpos[1] do
  if mlines[i] and mlines[i]:match('^%s*%[icon%]%s*$') then icon_sections = icon_sections + 1 end
end
check(vim.api.nvim_buf_get_name(0):find('war3map.mmp', 1, true) ~= nil
  and vim.bo.filetype == 'mmp' and mlines[mpos[1]] == '[icon]' and icon_sections == 2,
  ('minimap icons: Enter opens war3map.mmp at the second [icon] (line %d, sections %d)')
    :format(mpos[1], icon_sections))

agent.call_tool = orig_call
vim.fn.delete(dir, 'rf')
finish()
