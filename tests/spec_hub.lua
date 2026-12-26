-- UI primitives (`neowar.ui`), events (`neowar.events`), the hub
-- (`:Wc3Hub`), the settings form (`:Wc3SettingsForm`) and the embedded
-- object field editor panel.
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
vim.notify = function(msg, level)
  notifications[#notifications + 1] = { msg = tostring(msg), level = level }
end
local function notified(pat)
  for _, n in ipairs(notifications) do
    if n.msg:find(pat, 1, true) then return true end
  end
  return false
end
local input_queue, select_queue = {}, {}
vim.ui.input = function(opts, cb)
  local v = table.remove(input_queue, 1)
  if v == nil then v = opts.default end
  cb(v)
end
vim.ui.select = function(items, opts, cb)
  local want = table.remove(select_queue, 1)
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or '') end
    return tostring(it)
  end
  if want == nil or want == false then return cb(nil) end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) then return cb(it) end
  end
  cb(nil)
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local agent = require('neowar.agent')
local events = require('neowar.events')
local ui = require('neowar.ui')
local hub = require('neowar.hub')
local settings = require('neowar.settings')
local commands = require('neowar.commands')
local lsp = require('neowar.lsp')

local function finish()
  pcall(function() server.stop() end)
  if failures > 0 then
    io.write(('spec_hub: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_hub: OK\n')
  io.flush()
  os.exit(0)
end

local function buf_text(buf)
  if not vim.api.nvim_buf_is_valid(buf) then return '' end
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end
local function find_line(buf, pat)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if l:find(pat, 1, true) then return i end
  end
  return nil
end
local function win_of_buf(buf)
  for _, w in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.api.nvim_win_is_valid(w) then return w end
  end
  return nil
end
local function win_with_prefix(prefix)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local b = vim.api.nvim_win_get_buf(w)
    if vim.api.nvim_buf_get_name(b):sub(1, #prefix) == prefix then return w, b end
  end
  return nil, nil
end
local function press_buf_key(buf, lhs)
  for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
    if km.lhs == lhs and km.callback then
      km.callback()
      return true
    end
  end
  return false
end
local function current_tab_wins()
  return #vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())
end

check(vim.fn.exists(':Wc3Hub') == 2 and vim.fn.exists(':Wc3SettingsForm') == 2,
  'commands :Wc3Hub and :Wc3SettingsForm are registered')
local neowar = require('neowar')
check(neowar.ui ~= nil and neowar.hub ~= nil and neowar.events ~= nil,
  'public API modules exposed (neowar.ui/hub/events)')

-- ------------------------------------------------------------ events
local seen_events = {}
local au = events.on(events.REFRESH, function(data)
  seen_events[#seen_events + 1] = data
end)
events.emit(events.REFRESH, { probe = 1 })
vim.wait(500, function() return #seen_events > 0 end, 10)
check(#seen_events == 1 and seen_events[1].probe == 1, 'events.emit fires the User event')
vim.api.nvim_del_autocmd(au)

local refreshed = 0
local lid = ui.on_refresh(function() refreshed = refreshed + 1 end)
events.emit(events.REFRESH, {})
vim.wait(1500, function() return refreshed > 0 end, 20)
ui.off_refresh(lid)
check(refreshed > 0, 'ui.on_refresh receives the refresh bus event')

-- ------------------------------------------------------------ ui: winbar
local bar = ui.make_winbar('100% done', { { 'b', 'build 50%' } })
check(bar:find('100%% done', 1, true) ~= nil and bar:find('b build 50%%', 1, true) ~= nil,
  'ui.make_winbar escapes % in title and hints')
check(bar:find('%#NeowarWinbar#', 1, true) ~= nil,
  'ui.make_winbar uses the tinted full-width bar')
check(ui.make_winbar('T', {}, true):find('%#NeowarWinbarActive#', 1, true) ~= nil,
  'ui.make_winbar uses the active bar group when focused')

-- ------------------------------------------------------------ ui: sections
local sbuf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(sbuf, 'neowar-ui-probe://sections')
vim.cmd('split')
vim.api.nvim_win_set_buf(0, sbuf)
local ran_item = false
ui.render(sbuf, {
  {
    id = 'one', title = 'One', info = 'info', items = {
      { text = 'item A', key = 'a', action = function() ran_item = true end },
      { text = 'item B', key = 'b' },
    },
  },
  {
    id = 'two', title = 'Two', items = { { text = 'item C', key = 'c' } },
  },
}, {
  header = { { text = 'Header line', key = 'h' } },
  footer = { { text = 'Footer line', key = 'f' } },
})
local stext = buf_text(sbuf)
check(stext:find('Header line', 1, true) ~= nil
  and stext:find('▾ One  info', 1, true) ~= nil
  and stext:find('› item A', 1, true) ~= nil
  and stext:find('▾ Two', 1, true) ~= nil
  and stext:find('Footer line', 1, true) ~= nil,
  'ui.render draws header, foldable sections and footer')
local aline = find_line(sbuf, 'item A')
check(ui.run(sbuf, aline) and ran_item, 'ui.run runs the item action')
local one_hdr = find_line(sbuf, '▾ One')
ui.run(sbuf, one_hdr)
stext = buf_text(sbuf)
check(stext:find('▸ One  info', 1, true) ~= nil
  and stext:find('item A', 1, true) == nil and stext:find('item C', 1, true) ~= nil,
  'section header folds its items')
-- Cursor is kept on the header item key across re-render.
local cwin = vim.fn.bufwinid(sbuf)
vim.api.nvim_win_set_cursor(cwin, { one_hdr, 0 })
ui.toggle(sbuf, 'one')
local new_one = find_line(sbuf, '▾ One')
check(vim.api.nvim_win_get_cursor(cwin)[1] == new_one, 'cursor stays on the toggled section header')
ui.close_windows(sbuf)
pcall(vim.api.nvim_buf_delete, sbuf, { force = true })

-- ------------------------------------------------------------ ui: menu
local menu_ran = nil
local rec = ui.menu({
  title = 'Probe menu',
  items = {
    { key = 'x', label = 'Run X', desc = 'first action', run = function() menu_ran = 'x' end },
    { key = 'y', label = 'Run Y', desc = 'second', run = function() menu_ran = 'y' end },
  },
})
check(rec and vim.api.nvim_win_is_valid(rec.win), 'ui.menu opens a floating menu')
check(buf_text(rec.buf):find('Run X', 1, true) ~= nil
  and buf_text(rec.buf):find('Run Y', 1, true) ~= nil, 'ui.menu lists its items')
local has_key = false
for _, m in ipairs(vim.api.nvim_buf_get_keymap(rec.buf, 'n')) do
  if m.lhs == 'x' then has_key = true end
end
check(has_key, 'ui.menu maps the item keys')
rec.choose('y')
check(menu_ran == 'y' and not vim.api.nvim_win_is_valid(rec.win),
  'ui.menu runs the chosen item and closes')

-- ------------------------------------------------------------ ui: open kinds
local obuf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(obuf, 'neowar-ui-probe://open')
local orig_win = vim.api.nvim_get_current_win()
local fwin = ui.open_buf(obuf, 'float', { width = 30, height = 6, title = 'Probe' })
check(fwin and vim.api.nvim_win_get_config(fwin).relative == 'editor'
  and vim.api.nvim_win_get_buf(fwin) == obuf, 'ui.open_buf: float kind')
ui.close_windows(obuf)
local swin = ui.open_buf(obuf, 'split', { height = 5 })
check(swin and vim.api.nvim_win_get_buf(swin) == obuf
  and vim.api.nvim_get_current_win() == swin, 'ui.open_buf: split kind')
check(ui.open_buf(obuf, 'split') == swin, 'ui.open_buf: reuses the displayed buffer window')
vim.api.nvim_set_current_win(orig_win)
ui.close_windows(obuf)
pcall(vim.api.nvim_buf_delete, obuf, { force = true })

-- ------------------------------------------------------------ fixture project
local ws = vim.fn.tempname()
local dir = ws .. '/proj1'
local dir2 = ws .. '/proj2'
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
vim.fn.mkdir(dir2 .. '/src', 'p')
vim.fn.mkdir(dir2 .. '/root', 'p')
local manifest_path = dir .. '/wc3.bni'
local manifest2 = dir2 .. '/wc3.bni'
local bni = '[project]\ngame=/games/wc3\n\n[code]\nsources=src\n\n[map]\nroot=root\n\n[build]\nscript=j\n\n[test]\nbuild=\nspeed=1\n'
util.write_file(manifest_path, bni)
util.write_file(manifest2, bni)
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\n    call UndefinedThing()\nendfunction\n')
util.write_file(dir .. '/root/war3map.j', 'function main takes nothing returns nothing\nendfunction\n')
util.write_file(dir2 .. '/src/main.j', 'function main takes nothing returns nothing\nendfunction\n')
vim.cmd.cd(vim.fn.fnameescape(ws))
vim.cmd.edit(vim.fn.fnameescape(main_path))
lsp.ensure_attached(vim.api.nvim_get_current_buf())
vim.wait(5000, function() return lsp._state.initialized end, 20)

-- Stub settings/project_write for a deterministic form and hub.
local schema = {
  { name = 'project', many = false, title = 'Project', help = 'game', keys = {
    { name = 'game', kind = 'text', many = true, default = '', help = 'game folder' },
  } },
  { name = 'code', many = false, title = 'Code', help = 'code files', keys = {
    { name = 'sources', kind = 'mask', many = true, default = '', help = 'sources' },
  } },
  { name = 'map', many = false, title = 'Map', help = 'map', keys = {
    { name = 'root', kind = 'folderOrMap', many = true, default = 'root', help = 'root' },
  } },
  { name = 'build', many = true, title = 'Build', help = 'builds', keys = {
    { name = 'script', kind = 'choice', choices = { 'j', 'lua', 'as' }, many = false, default = 'j', help = 'script' },
  } },
  { name = 'test', many = false, title = 'Test Map', help = 'test', keys = {
    { name = 'speed', kind = 'number', many = false, default = '1', help = 'speed' },
  } },
}
local orig_settings_of = project.settings_of
project.settings_of = function(root, text, cb)
  _ = root; _ = text
  cb({ sections = schema, test = { game = '/games/wc3', version = '1.26a', runner = 'wc3-run' } }, nil)
end
local tool_calls = {}
local orig_call_tool = agent.call_tool
agent.call_tool = function(name, args, opts, cb)
  tool_calls[#tool_calls + 1] = { name = name, args = vim.deepcopy(args) }
  _ = opts
  if name == 'project_write' then
    local ok, err = project.write_settings(args.path, args.text)
    if not ok then return cb(nil, tostring(err)) end
    return cb({ written = args.path }, nil)
  end
  cb({}, nil)
end

-- Deterministic diagnostics for the hub diagnostics section.
local diagnostics = require('neowar.diagnostics')
local orig_collect = diagnostics.collect
diagnostics.collect = function()
  return { {
    id = main_path, open = main_path, path = main_path,
    severity = 'error', message = 'probe error message', rule = 'probe-rule',
    lnum = 2, col = 3, char16 = 2, range = { 1, 2, 1, 10 }, fix = nil, related = {},
  } }
end

-- ------------------------------------------------------------ hub open/render
local tabs_before = #vim.api.nvim_list_tabpages()
local hub_win, hub_buf = hub.open(manifest_path)
check(hub_buf and vim.api.nvim_buf_get_name(hub_buf) == 'wc3hub://' .. manifest_path,
  'hub opens a wc3hub:// buffer')
check(#vim.api.nvim_list_tabpages() == tabs_before + 1
  and current_tab_wins() == 1
  and vim.api.nvim_get_current_win() == hub_win
  and vim.api.nvim_win_get_buf(hub_win) == hub_buf,
  'hub opens neogit-style as one full-window buffer in its own tab')
check(vim.bo[hub_buf].filetype == 'wc3hub', 'hub buffer filetype is wc3hub')
check(#vim.lsp.get_clients({ bufnr = hub_buf }) == 0,
  'hub buffer does not attach the LSP shim')
local htext = buf_text(hub_buf)
check(htext:find('▾ ◈ Project', 1, true) ~= nil
  and htext:find('▾ ▤ Map', 1, true) ~= nil
  and htext:find('▾ ▶ Builds & Test', 1, true) ~= nil
  and htext:find('▾ ! Diagnostics', 1, true) ~= nil
  and htext:find('▾ ⚙ Settings', 1, true) ~= nil
  and htext:find('▾ ◇ Objects', 1, true) ~= nil,
  'hub renders the main sections with icons')
check(htext:find('◈ WC3 Hub', 1, true) ~= nil
  and htext:find('▤ Map', 1, true) ~= nil,
  'hub has the hero header line')
check(htext:find('wc3.bni  ' .. manifest_path, 1, true) ~= nil
  and htext:find('Game  /games/wc3', 1, true) ~= nil
  and htext:find('Build scripts  (default)=j', 1, true) ~= nil
  and htext:find('Code sources  src', 1, true) ~= nil,
  'hub Project section shows manifest, game, scripts, sources')
check(htext:find('▾ ▤ root', 1, true) ~= nil
  and htext:find('war3map.j', 1, true) ~= nil,
  'hub Map section shows the map root tree node and its files')
check(htext:find('Build (default)', 1, true) ~= nil
  and htext:find('Test build: (default)', 1, true) ~= nil
  and htext:find('Test Map', 1, true) ~= nil,
  'hub Builds & Test section shows builds and Test Map')
check(htext:find('1 error(s)', 1, true) ~= nil
  and htext:find('E src/main.j:2:3', 1, true) ~= nil
  and htext:find('probe error message', 1, true) ~= nil,
  'hub Diagnostics section shows counts and entries')
check(htext:find('Open settings form…', 1, true) ~= nil,
  'hub Settings section offers the form')
local winbar = vim.wo[hub_win].winbar
check(winbar:find('WC3 Hub', 1, true) ~= nil and winbar:find('build', 1, true) ~= nil,
  'hub window has the title/hint winbar')
vim.wait(5000, function()
  return buf_text(hub_buf):find('reading…', 1, true) == nil
    and buf_text(hub_buf):find('No objects in the map roots.', 1, true) ~= nil
end, 25)

-- Fold the Project section through its header line.
local ph = find_line(hub_buf, '▾ ◈ Project')
check(ph ~= nil, 'found the Project section header')
if ph then
  ui.run(hub_buf, ph)
  check(buf_text(hub_buf):find('▸ ◈ Project', 1, true) ~= nil
    and buf_text(hub_buf):find('wc3.bni  ', 1, true) == nil,
    'hub section header folds')
  ui.run(hub_buf, find_line(hub_buf, '▸ ◈ Project'))
  check(buf_text(hub_buf):find('▾ ◈ Project', 1, true) ~= nil, 'hub section unfolds again')
end

-- Help for the hub and the form.
local help = require('neowar.help')
local hhelp = table.concat(help.lines(hub_buf), '\n')
check(hhelp:find('WC3 Hub keys', 1, true) ~= nil
  and hhelp:find(':Wc3Hub', 1, true) ~= nil
  and hhelp:find('hub: build & test menu', 1, true) ~= nil,
  'help.lua shows hub keys, mappings and commands')

-- Hub menus (transient action menus).
local st = hub._states[hub_buf]
local rec_build = hub._open_menu(st, 'build')
check(rec_build and #rec_build.items >= 5, 'hub build menu opens with actions')
local keys = {}
for _, it in ipairs(rec_build.items) do keys[it.key] = true end
check(keys.b and keys.t and keys.l and keys.h and keys.o and keys.w,
  'hub build menu has build/test/log/toggle keys')
rec_build.choose('o')
local cfg = require('neowar.config').get()
check(cfg.build_on_save == true, 'hub build menu toggle runs the action')
commands.toggle_build_on_save(false)
local rec_proj = hub._open_menu(st, 'project')
local pkeys = {}
for _, it in ipairs(rec_proj.items or {}) do pkeys[it.key] = true end
check(rec_proj and pkeys.g and pkeys.s and pkeys.p and pkeys.n, 'hub project menu has game/settings/switch/new')
rec_proj.close()
local rec_map = hub._open_menu(st, 'map')
local mkeys = {}
for _, it in ipairs(rec_map.items or {}) do mkeys[it.key] = true end
check(rec_map and mkeys.f and mkeys.u and mkeys.w and mkeys.t and mkeys.P,
  'hub map menu has files/units/wts/images')
rec_map.close()
local rec_obj = hub._open_menu(st, 'objects')
local okeys = {}
for _, it in ipairs(rec_obj.items or {}) do okeys[it.key] = true end
check(rec_obj and okeys.c and okeys.b and okeys.n and okeys.s, 'hub objects menu has choose/browser/new/standards')
rec_obj.close()

-- ------------------------------------------------------------ settings form
vim.api.nvim_set_current_win(win_of_buf(hub_buf))
local forms_line = find_line(hub_buf, 'Open settings form…')
check(forms_line ~= nil, 'settings form row is in the hub')
local hub_win_id = win_of_buf(hub_buf)
ui.run(hub_buf, forms_line)
local form_win, form_buf = nil, nil
vim.wait(3000, function()
  local w, b = win_with_prefix('wc3settings://')
  form_win, form_buf = w, b
  return (w ~= nil and buf_text(b):find('[test]', 1, true) ~= nil) or false
end, 25)
form_win, form_buf = win_with_prefix('wc3settings://')
check(form_buf ~= nil and vim.api.nvim_buf_get_name(form_buf) == 'wc3settings://' .. manifest_path,
  'hub opens the settings form buffer')
check(form_win == hub_win_id and win_of_buf(hub_buf) == nil and current_tab_wins() == 1,
  'settings form replaces the hub buffer in the same single window')
local ftext = buf_text(form_buf)
check(vim.bo[form_buf].filetype == 'wc3settings'
  and ftext:find('Project Settings', 1, true) ~= nil
  and ftext:find('Add build…', 1, true) ~= nil
  and ftext:find('[test]', 1, true) ~= nil
  and ftext:find('speed', 1, true) ~= nil
  and ftext:find('= 1', 1, true) ~= nil,
  'settings form renders rows and actions')
check(#vim.lsp.get_clients({ bufnr = form_buf }) == 0,
  'settings form buffer does not attach the LSP shim')
local fhelp = table.concat(help.lines(form_buf), '\n')
check(fhelp:find('Project Settings form keys', 1, true) ~= nil
  and fhelp:find(':Wc3SettingsForm', 1, true) ~= nil,
  'help.lua shows settings form keys and commands')
local fwin = win_of_buf(form_buf)
check(fwin and vim.wo[fwin].winbar:find('WC3 Settings', 1, true) ~= nil,
  'settings form window has its winbar')

-- Edit [test] speed through the form row (input value 3, stubbed write).
local settings_events = 0
local au_settings = events.on(events.SETTINGS_CHANGED, function(data)
  if data and data.path == manifest_path then settings_events = settings_events + 1 end
end)
local sp = nil
for i, l in ipairs(vim.api.nvim_buf_get_lines(form_buf, 0, -1, false)) do
  if l:find('[test]', 1, true) and l:find('speed', 1, true) then sp = l and i break end
end
check(sp ~= nil, 'settings form has the [test] speed row')
if sp then
  vim.api.nvim_set_current_win(win_of_buf(form_buf))
  local ok = ui.run(form_buf, sp)
  check(ok, 'settings form row action runs')
  local popup_buf, popup_win = nil, nil
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative ~= '' then
      local b = vim.api.nvim_win_get_buf(w)
      if b ~= form_buf then popup_buf, popup_win = b, w end
    end
  end
  check(popup_buf ~= nil and popup_win ~= nil, 'field edit opens an inline popup')
  if popup_buf then
    vim.api.nvim_buf_set_lines(popup_buf, 0, -1, false, { '3' })
    local submit = nil
    for _, km in ipairs(vim.api.nvim_buf_get_keymap(popup_buf, 'n')) do
      if km.lhs == '<CR>' then submit = km.callback end
    end
    check(submit ~= nil, 'inline input popup maps <CR>')
    if submit then pcall(submit) end
  end
  local changed = vim.wait(3000, function()
    return (util.read_file(manifest_path) or ''):find('speed=3', 1, true) ~= nil
  end, 25)
  check(changed, 'settings form writes the edited value through project_write')
  check(tool_calls[#tool_calls] and tool_calls[#tool_calls].name == 'project_write'
    and tool_calls[#tool_calls].args.text:find('speed=3', 1, true) ~= nil,
    'settings form validates with project_write')
  local rerendered = vim.wait(3000, function()
    return buf_text(form_buf):find('speed', 1, true) ~= nil
      and buf_text(form_buf):find('= 3', 1, true) ~= nil
  end, 25)
  check(rerendered, 'settings form refreshes after the edit')
  vim.wait(500, function() return settings_events > 0 end, 20)
  check(settings_events > 0, 'NeowarSettingsChanged fires for the written file')
end
vim.api.nvim_del_autocmd(au_settings)
-- Close the form with q: the hub buffer returns to the same window.
vim.api.nvim_set_current_win(form_win)
check(press_buf_key(form_buf, 'q'), 'settings form q is mapped')
check(vim.api.nvim_win_get_buf(hub_win_id) == hub_buf
  and win_of_buf(hub_buf) == hub_win_id and current_tab_wins() == 1,
  'q in the settings form restores the hub in the same single window')
check(vim.wo[hub_win_id].winbar:find('WC3 Hub', 1, true) ~= nil,
  'hub winbar returns when the settings form closes')

-- ------------------------------------------------------------ build event + live hub
local got_build = nil
local au_build = events.on(events.BUILD_DONE, function(data) got_build = data end)
local orig_system = vim.system
local fake_handle = { kill = function() end }
vim.system = function(cmd, opts, cb)
  local fixture_args = cmd
  _ = fixture_args
  local handle = fake_handle
  vim.schedule(function()
    if opts and opts.stdout then opts.stdout(nil, 'built: ' .. dir .. '/build/map.w3x (probe)\n') end
    if cb then cb({ code = 0, stdout = 'built: ' .. dir .. '/build/map.w3x (probe)\n', stderr = '' }) end
  end)
  return handle
end
commands.build(manifest_path)
local build_ok = vim.wait(5000, function() return got_build ~= nil end, 25)
vim.system = orig_system
vim.api.nvim_del_autocmd(au_build)
check(build_ok and got_build.manifest == manifest_path and got_build.code == 0
  and got_build.stopped == false, 'NeowarBuildDone carries manifest/code/stopped')
check(commands._last_build_result[manifest_path] ~= nil
  and commands._last_build_result[manifest_path].code == 0,
  'last build result recorded for the hub')
check(neowar.status().last_build_result[manifest_path] ~= nil,
  'status() exposes the last build result')
local live = vim.wait(4000, function()
  return buf_text(hub_buf):find('Last build: ok', 1, true) ~= nil
end, 25)
check(live, 'hub refreshes live after NeowarBuildDone')

-- Test Map preparation failure emits NeowarTestDone (phase build).
local got_test = nil
local au_test = events.on(events.TEST_DONE, function(data) got_test = data end)
orig_system = vim.system
vim.system = function(cmd, opts, cb)
  _ = cmd
  _ = opts
  vim.schedule(function()
    cb({ code = 2, stdout = '', stderr = 'error: probe test preparation failed\n' })
  end)
  return fake_handle
end
commands.test_map(manifest_path)
local test_ok = vim.wait(4000, function() return got_test ~= nil end, 25)
vim.system = orig_system
vim.api.nvim_del_autocmd(au_test)
check(test_ok and got_test.manifest == manifest_path and got_test.phase == 'build'
  and got_test.started == false and got_test.failed == true and got_test.code == 2,
  'NeowarTestDone carries phase/failed/code for a preparation failure')
check(commands._last_test_result[manifest_path] ~= nil
  and commands._last_test_result[manifest_path].failed == true,
  'last test result recorded for the hub')

-- ------------------------------------------------------------ embedded object editor
-- Build/Test Map opened their log split in the hub tab; close it so the
-- hub tab is back to its single-window layout.
for _, w in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
  local b = vim.api.nvim_win_get_buf(w)
  if vim.api.nvim_buf_get_name(b):find('^wc3log://', 1) then
    pcall(vim.api.nvim_win_close, w, true)
  end
end
vim.api.nvim_set_current_win(win_of_buf(hub_buf))
local obj_path = dir .. '/root/war3map.w3u'
local obj_text = '[w3u]\nversion=2\n\n[h000]\n_parent=hfoo\n'
local conv = server.wait_for(function(cb)
  server.objects(protocol.OBJECTS_OP.TO_BYTES, obj_path, obj_text, cb)
end, 60000)
if conv and not conv[1] then
  util.write_file(obj_path, conv[2])
  hub.refresh(st, true)
  local got_objects = vim.wait(15000, function()
    return buf_text(hub_buf):find('h000', 1, true) ~= nil
  end, 25)
  check(got_objects, 'hub Objects section lists the map object h000')
  if got_objects then
    local oline = nil
    for i, l in ipairs(vim.api.nvim_buf_get_lines(hub_buf, 0, -1, false)) do
      if l:find('h000', 1, true) then oline = i break end
    end
    local hub_w = win_of_buf(hub_buf)
    vim.api.nvim_set_current_win(hub_w)
    local acted = ui.run(hub_buf, oline)
    check(acted, 'hub object row action runs')
    local pw, pb = nil, nil
    vim.wait(4000, function()
      pw, pb = win_with_prefix('wc3field://')
      return pw ~= nil
    end, 25)
    pw, pb = win_with_prefix('wc3field://')
    check(pb ~= nil, 'object field editor opens in the hub window')
    check(pw == hub_w and win_of_buf(hub_buf) == nil and current_tab_wins() == 1,
      'object editor replaces the hub buffer in the same single window')
    if pb then
      local ptext = buf_text(pb)
      check(ptext:find('_parent', 1, true) ~= nil and ptext:find('hfoo', 1, true) ~= nil,
        'object editor shows the field values')
      local pst = require('neowar.objeditor')._states[pb]
      check(pst and pst.src_buf and vim.api.nvim_buf_is_valid(pst.src_buf),
        'object editor keeps its hidden source buffer')
      check(vim.fn.bufwinid(pst.src_buf) == -1,
        'object source buffer stays hidden')
      vim.api.nvim_set_current_win(pw)
      check(press_buf_key(pb, 'q'), 'object editor q is mapped')
      check(vim.api.nvim_win_get_buf(hub_w) == hub_buf
        and win_of_buf(hub_buf) == hub_w and current_tab_wins() == 1,
        'q in the object editor restores the hub in the same single window')
      check(vim.wo[hub_w].winbar:find('WC3 Hub', 1, true) ~= nil,
        'hub winbar returns when the object editor closes')
    end
  end
else
  io.write('skip: object conversion unavailable in this fixture\n')
end

-- ------------------------------------------------------------ workspace switching
vim.api.nvim_set_current_win(win_of_buf(hub_buf))
hub.refresh(st, false)
local p2line = nil
for i, l in ipairs(vim.api.nvim_buf_get_lines(hub_buf, 0, -1, false)) do
  if l:find(dir2, 1, true) then p2line = i break end
end
check(p2line ~= nil, 'hub Projects section lists the workspace project proj2')
if p2line then
  local hw = win_of_buf(hub_buf)
  ui.run(hub_buf, p2line)
  local newbuf = hw and vim.api.nvim_win_get_buf(hw) or nil
  check(newbuf and vim.api.nvim_buf_get_name(newbuf) == 'wc3hub://' .. manifest2
    and hub._states[newbuf] and hub._states[newbuf].root == dir2,
    'picking another project switches the hub in place')
  if newbuf and hub._states[newbuf] then
    local back = find_line(newbuf, dir)
    if back then
      vim.api.nvim_set_current_win(hw)
      ui.run(newbuf, back)
    end
  end
end

-- A workspace hub when no project applies (empty folder, unnamed buffer).
local empty = vim.fn.tempname()
vim.fn.mkdir(empty, 'p')
vim.cmd.cd(vim.fn.fnameescape(empty))
vim.cmd('enew')
local wwin, wbuf = hub.open()
check(wbuf and vim.api.nvim_buf_get_name(wbuf) == 'wc3hub://-',
  'hub without a project opens the workspace view')
local wtext = buf_text(wbuf)
check(wtext:find('Projects', 1, true) ~= nil
  and wtext:find('No wc3.bni projects', 1, true) ~= nil
  and wtext:find('New project…', 1, true) ~= nil,
  'workspace hub shows an empty Projects section with new/open actions')
local wwinbar = wwin and vim.wo[wwin].winbar or ''
check(wwinbar:find('WC3 Hub — workspace', 1, true) ~= nil,
  'workspace hub winbar names the workspace')
ui.close_windows(wbuf)

project.settings_of = orig_settings_of
agent.call_tool = orig_call_tool
diagnostics.collect = orig_collect
finish()
