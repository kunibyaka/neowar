-- Commands spec: the one-shot :Wc3* commands (commands.lua) against
-- the fixture in $NEOWAR_FIXTURE, headless. Env: NEOWAR_TEST_BIN
-- (required), NEOWAR_TEST_GAME (optional; show-*/choose-game checks
-- need it), NEOWAR_TEST_MAP (optional sample .w3x made by run.sh;
-- the map checks need it). Dialogs are stubbed (input/select/open/
-- notify captured); :Wc3TestMap (launches the game), :Wc3BuildServer
-- (clones + cargo-builds) and :Wc3DeclarationsCheck (network) are
-- deliberately not exercised here.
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
local game = os.getenv('NEOWAR_TEST_GAME')
local has_game = game ~= nil and game ~= ''
local sample_map = os.getenv('NEOWAR_TEST_MAP')
local has_map = sample_map ~= nil and sample_map ~= ''

-- Stubs for the dialogs (the spec owns the session).
local notifications = {}
local function notified(pat)
  for _, n in ipairs(notifications) do
    if n.msg:find(pat, 1, true) then return true end
  end
  return false
end
vim.notify = function(msg, level)
  notifications[#notifications + 1] = { msg = tostring(msg), level = level }
end
local input_answer = nil
vim.ui.input = function(opts, cb)
  if input_answer ~= nil then
    local v = input_answer
    input_answer = nil
    return cb(v)
  end
  cb(opts.default)
end
local select_log = {}
local select_pick = nil
vim.ui.select = function(items, opts, cb)
  select_log[#select_log + 1] = { items = items, prompt = opts and opts.prompt or '' }
  if select_pick then
    for _, it in ipairs(items) do
      local label = type(it) == 'string' and it or it.label or ''
      if label == select_pick or label:find(select_pick, 1, true) then
        return cb(it)
      end
    end
  end
  cb(items[1])
end
local opened = {}
vim.ui.open = function(url)
  opened[#opened + 1] = url
end

require('neowar').setup({
  bin = bin,
  lazy = false,
  warraft_url = false, -- no network in tests
  rename_warn_in_maps = false,
})

local util = require('neowar.util')
local server = require('neowar.server')
local commands = require('neowar.commands')
local has_cli = server.find_cli() ~= nil

local cmd_dir = fixture .. '/cmd'
vim.fn.mkdir(cmd_dir, 'p')

local function write(path, data)
  assert(util.write_file(path, data), 'cannot write ' .. path)
end
local function read(path) return util.read_file(path) end
local function buf_text_of(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end
local function text_of_named(prefix)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local n = vim.api.nvim_buf_get_name(b)
    if n:sub(1, #prefix) == prefix then return buf_text_of(b) end
  end
  return ''
end
local function float_bufs()
  local out = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      out[#out + 1] = vim.api.nvim_win_get_buf(win)
    end
  end
  return out
end
local function floats_text()
  local parts = {}
  for _, b in ipairs(float_bufs()) do parts[#parts + 1] = buf_text_of(b) end
  return table.concat(parts, '\n')
end
local function close_floats()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
end
local function wait_until(fn, timeout)
  return vim.wait(timeout or 30000, fn, 50, false)
end
local function wait_float(needle, timeout)
  return wait_until(function()
    return floats_text():find(needle, 1, true) ~= nil
  end, timeout or 30000)
end
local function focus(path)
  local b = vim.fn.bufnr(path)
  if b ~= -1 then
    local win = vim.fn.bufwinid(b)
    if win ~= -1 then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
  vim.cmd.edit(vim.fn.fnameescape(path))
end

-- Warm the server + LSP client on the fixture project.
vim.cmd.edit(vim.fn.fnameescape(fixture .. '/src/demo.j'))
check(wait_until(function()
  return #vim.lsp.get_clients({ name = 'neowar' }) > 0
end, 20000), 'LSP client attached (commands spec)')

-- ------------------------------------------------------------ build_on_external_change
check(require('neowar.config').defaults.build_on_external_change == false,
  'build_on_external_change defaults off')
if has_cli then
  -- The fixture project itself (a root here): an outside write to
  -- its main.j pushes, and the watch builds it (the build fails --
  -- no map files in root/ -- but the attempt is the behaviour).
  local wmain = fixture .. '/src/main.j'
  vim.cmd.edit(vim.fn.fnameescape(wmain))
  local wloaded = false
  server.loaded(function() wloaded = true end)
  wait_until(function() return wloaded end, 30000)
  commands.register_watch_build()
  local watch_hook = require('neowar.lsp').on_file_hook
  local watch_pushes = 0
  require('neowar.lsp').on_file_hook = function(msg)
    local _, pth = util.id_and_path(msg.id or '')
    if pth == wmain then watch_pushes = watch_pushes + 1 end
    if watch_hook then watch_hook(msg) end
  end
  write(wmain, (read(wmain) or '') .. '// external change\n')
  local watch_built = wait_until(function()
    return text_of_named('wc3log://WC3-Build'):find(
      'build --project ' .. fixture, 1, true) ~= nil
  end, 60000)
  check(watch_built, 'build_on_external_change builds after an outside write'
    .. ' (main.j pushes=' .. watch_pushes .. ')')
  require('neowar.lsp').on_file_hook = nil
  vim.cmd('bwipeout!')
else
  io.write('skip: CLI-dependent watch-build checks\n')
end

-- ------------------------------------------------------------ :Wc3Hex
if vim.fn.executable('xxd') == 1 then
  local blob = cmd_dir .. '/blob.bin'
  write(blob, string.char(0, 1) .. 'HiPP' .. string.char(255, 0))
  commands.hex({ path = blob })
  local hex_buf = vim.api.nvim_get_current_buf()
  check(vim.api.nvim_buf_get_name(hex_buf) == 'xxd://' .. blob, ':Wc3Hex opens an xxd buffer')
  check(buf_text_of(hex_buf):find('4869', 1, true) ~= nil, ':Wc3Hex dump shows the bytes (4869 = "Hi")')
  local lines = vim.api.nvim_buf_get_lines(hex_buf, 0, -1, false)
  lines[1] = lines[1]:gsub('4869', '486a', 1)
  vim.api.nvim_buf_set_lines(hex_buf, 0, -1, false, lines)
  vim.api.nvim_buf_call(hex_buf, function() vim.cmd.write() end)
  local bytes = read(blob) or ''
  check(bytes:sub(3, 4) == 'Hj', ':Wc3Hex edit writes back the edited byte')
  check(bytes:sub(1, 2) == string.char(0, 1)
    and bytes:sub(5, 8) == 'PP' .. string.char(255, 0),
    ':Wc3Hex round-trip keeps the other bytes')
  vim.cmd('bwipeout!')
else
  io.write('skip: xxd not found (:Wc3Hex checks)\n')
end

-- ------------------------------------------------------------ :Wc3SaveAs
do
  local src_copy = cmd_dir .. '/saveas-src.bin'
  local payload = string.char(1, 2, 3) .. 'payload' .. string.char(0, 255)
  write(src_copy, payload)
  vim.cmd.edit(vim.fn.fnameescape(src_copy))
  local dest_copy = cmd_dir .. '/saveas-out.bin'
  commands.save_as(dest_copy)
  check(read(dest_copy) == payload, ':Wc3SaveAs copies a file to the picked place')
  commands.save_as(src_copy)
  check(notified('that is the file itself'), ':Wc3SaveAs refuses the file itself')
  vim.cmd('bwipeout!')

  if has_map then
    local save_map = cmd_dir .. '/maps/saveas.w3x'
    write(save_map, assert(read(sample_map), 'cannot read the sample map'))
    vim.cmd.edit('wc3map://' .. save_map .. '/war3map.w3i')
    local dest_w3i = cmd_dir .. '/maps/out.w3i'
    commands.save_as(dest_w3i)
    local copied = read(dest_w3i) or ''
    check(#copied > 20 and copied:sub(1, 1) ~= '[',
      ':Wc3SaveAs copies an in-map file out as its saved bytes')
    vim.cmd('bwipeout!')
  end
end

-- ------------------------------------------------------------ :Wc3RevealFolder
do
  local rf_file = cmd_dir .. '/reveal-me.txt'
  write(rf_file, 'reveal me\n')
  vim.cmd.edit(vim.fn.fnameescape(rf_file))
  opened = {}
  commands.reveal_folder(nil)
  check(opened[#opened] == 'file://' .. cmd_dir,
    ":Wc3RevealFolder opens the current file's folder")
  commands.reveal_folder(fixture .. '/src')
  check(opened[#opened] == 'file://' .. fixture .. '/src',
    ':Wc3RevealFolder opens a named folder')
  vim.cmd('bwipeout!')
end

-- ------------------------------------------------------------ images
-- A 1x1 transparent PNG (base64; the server rejects bad CRCs).
local PNG = vim.base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
local png = cmd_dir .. '/pic.png'
write(png, PNG)
vim.cmd.edit(vim.fn.fnameescape(png))
commands.image_info()
check(wait_float('pic.png', 20000), ':Wc3ImageInfo float names the image')
check(floats_text():find('1\195\1511', 1, true) ~= nil, ':Wc3ImageInfo reports 1x1')
close_floats()

commands.image_convert({ files = { png } }) -- format via the pick (blp)
local saw_format_pick = false
for _, s in ipairs(select_log) do
  if s.prompt == 'Convert images to:' then saw_format_pick = true end
end
check(saw_format_pick, ':Wc3ImageConvert asks for the format')
local blp = read(cmd_dir .. '/pic.blp') or ''
check(blp:sub(1, 4) == 'BLP1', ':Wc3ImageConvert writes a BLP beside the png')

opened = {}
commands.preview_image()
check(wait_until(function() return #opened > 0 end, 20000),
  ':Wc3PreviewImage opens a converted PNG')
if #opened > 0 then
  local prev = opened[#opened]:gsub('^file://', '')
  check(prev:sub(-4) == '.png' and (read(prev) or ''):sub(1, 4) == '\137PNG',
    ':Wc3PreviewImage PNG has PNG magic')
end
vim.cmd('bwipeout!')

-- ------------------------------------------------------------ :Wc3ImageGridCut
do
  local grid_dir = cmd_dir .. '/grid'
  local function make_sheet(path, w, h, pixel)
    local parts = { string.char(0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      w % 256, math.floor(w / 256) % 256, h % 256, math.floor(h / 256) % 256, 32, 40) }
    for y = 0, h - 1 do
      for x = 0, w - 1 do
        local r, g, b, a = pixel(x, y)
        parts[#parts + 1] = string.char(b, g, r, a)
      end
    end
    local a = server.wait_for(function(cb)
      server.convert('sheet.tga', 'png', 90, 0, table.concat(parts), cb)
    end, 60000)
    assert(a and a[2], 'sheet convert: ' .. tostring(a and a[1]))
    write(path, a[2])
  end
  local function tex_pixel(path, byte_off)
    local bytes = read(path)
    if not bytes then return nil end
    local a = server.wait_for(function(cb)
      server.texture(path, bytes, cb)
    end, 60000)
    local m = a and a[2] and a[2].mips and a[2].mips[1]
    return m and m.rgba and { m.rgba:byte(byte_off or 1, (byte_off or 1) + 3) } or nil
  end

  -- Typed grid over a two-cell sheet.
  local sheet = grid_dir .. '/sheet.png'
  make_sheet(sheet, 128, 64, function(x, y)
    -- A transparent corner pixel: the background colour is the
    -- corner's, and an all-corner-coloured cell counts as empty.
    if x == 0 and y == 0 then return 0, 0, 0, 0 end
    if x < 64 then return 255, 0, 0, 255 else return 0, 0, 255, 255 end
  end)
  commands.grid_cut({ sheet }, { grid = { ox = 0, cw = 64, oy = 0, ch = 64 }, format = 'png', overwrite = true })
  local cell1, cell2 = grid_dir .. '/sheet_cells/sheet_1_1.png', grid_dir .. '/sheet_cells/sheet_1_2.png'
  check(vim.uv.fs_stat(cell1) ~= nil and vim.uv.fs_stat(cell2) ~= nil,
    ':Wc3ImageGridCut writes the typed-grid cells')
  -- Cell 1's first pixel is the sheet's transparent corner; sample (1,0).
  local p1 = tex_pixel(cell1, 5)
  local p2 = tex_pixel(cell2, 1)
  check(p1 ~= nil and p1[1] == 255 and p1[2] == 0 and p1[3] == 0,
    ':Wc3ImageGridCut cell 1 has the left colour')
  check(p2 ~= nil and p2[3] == 255 and p2[1] == 0,
    ':Wc3ImageGridCut cell 2 has the right colour')

  -- Empty cells skipped unless asked.
  local sheet2 = grid_dir .. '/sheet2.png'
  make_sheet(sheet2, 192, 64, function(x, y)
    if x == 0 and y == 0 then return 0, 0, 0, 0 end
    if x < 64 then return 255, 0, 0, 255 elseif x < 128 then return 0, 0, 255, 255
    else return 0, 0, 0, 0 end
  end)
  commands.grid_cut({ sheet2 }, { grid = { ox = 0, cw = 64, oy = 0, ch = 64 }, format = 'png', overwrite = true })
  check(vim.uv.fs_stat(grid_dir .. '/sheet2_cells/sheet2_1_3.png') == nil,
    ':Wc3ImageGridCut skips empty cells')
  commands.grid_cut({ sheet2 },
    { grid = { ox = 0, cw = 64, oy = 0, ch = 64 }, format = 'png', skip = false, overwrite = true })
  check(vim.uv.fs_stat(grid_dir .. '/sheet2_cells/sheet2_1_3.png') ~= nil,
    ':Wc3ImageGridCut writes empty cells when asked')

  -- Guessed grid: two squares split by a clear gap.
  local sheet3 = grid_dir .. '/sheet3.png'
  make_sheet(sheet3, 130, 64, function(x, y)
    if x == 0 and y == 0 then return 0, 0, 0, 0 end
    if x >= 64 and x < 66 then return 0, 0, 0, 0 end
    if x < 64 then return 255, 0, 0, 255 else return 0, 0, 255, 255 end
  end)
  commands.grid_cut({ sheet3 }, { grid = 'guess', format = 'png', overwrite = true })
  check(vim.uv.fs_stat(grid_dir .. '/sheet3_cells/sheet3_1_1.png') ~= nil
    and vim.uv.fs_stat(grid_dir .. '/sheet3_cells/sheet3_1_2.png') ~= nil,
    ':Wc3ImageGridCut guesses the grid from the background runs')

  -- The dialog path: type the grid, take PNG.
  local sheet4 = grid_dir .. '/sheet4.png'
  make_sheet(sheet4, 128, 64, function(x, y)
    if x == 0 and y == 0 then return 0, 0, 0, 0 end
    if x < 64 then return 255, 0, 0, 255 else return 0, 0, 255, 255 end
  end)
  select_pick = 'Type'
  input_answer = '0, 64, 0, 64'
  commands.grid_cut({ sheet4 })
  select_pick = nil
  check(vim.uv.fs_stat(grid_dir .. '/sheet4_cells/sheet4_1_2.png') ~= nil,
    ':Wc3ImageGridCut dialog path (typed grid) writes cells')
end

-- ------------------------------------------------------------ :Wc3ModelConvert
local mdl = cmd_dir .. '/min.mdl'
write(mdl, 'Version {\n\tFormatVersion 800,\n}\n')
vim.cmd.edit(vim.fn.fnameescape(mdl))
commands.model_convert()
local mdx = read(cmd_dir .. '/min.mdx') or ''
check(mdx:sub(1, 4) == 'MDLX', ':Wc3ModelConvert mdl->mdx writes an MDX')
vim.cmd.edit(vim.fn.fnameescape(cmd_dir .. '/min.mdx'))
commands.model_convert()
check((read(mdl) or ''):find('Version', 1, true) ~= nil,
  ':Wc3ModelConvert mdx->mdl writes MDL text')
vim.cmd('bwipeout!')

-- ------------------------------------------------------------ new projects
local newproj = cmd_dir .. '/newproj'
select_pick = 'Later'
commands.new_project({ path = newproj })
select_pick = nil
local nbni = read(newproj .. '/wc3.bni') or ''
check(nbni:find('[project]', 1, true) ~= nil and nbni:find('root=root', 1, true) ~= nil,
  ':Wc3NewProject writes wc3.bni from the template')
check(vim.uv.fs_stat(newproj .. '/root') ~= nil, ':Wc3NewProject makes root/')
check(((read(newproj .. '/.gitignore') or ''):find('build/', 1, true) ~= nil),
  ':Wc3NewProject adds .gitignore lines')
check(vim.api.nvim_buf_get_name(0) == newproj .. '/wc3.bni',
  ':Wc3NewProject opens the wc3.bni')

local frommap = cmd_dir .. '/frommap'
local orig = frommap .. '/orig.w3x'
write(orig, 'fake map bytes for the copy test')
select_pick = 'Later'
commands.new_project_from_map({ path = orig })
select_pick = nil
check(read(frommap .. '/map.w3x') == 'fake map bytes for the copy test',
  ':Wc3NewProjectFromMap copies the map to map.w3x')
check(vim.uv.fs_stat(orig) == nil, ':Wc3NewProjectFromMap removes the original name')
check(#vim.fn.glob(frommap .. '/.backup/*orig.w3x', false, true) > 0,
  ':Wc3NewProjectFromMap keeps the original in .backup/')
check(wait_until(function()
  return ((read(frommap .. '/wc3.bni') or ''):find('root=map.w3x', 1, true)) ~= nil
end, 30000), ':Wc3NewProjectFromMap roots the map')
check(((read(frommap .. '/wc3.bni') or ''):find('out=build/map.w3x', 1, true)) ~= nil,
  ':Wc3NewProjectFromMap keeps the map its build writes (out=build/map.w3x)')
check(((read(frommap .. '/wc3.bni') or ''):find('ujapi=1', 1, true)) == nil,
  ':Wc3NewProjectFromMap: no AngelScript for a JASS map')

-- ------------------------------------------------------------ :Wc3Fix
local fixme = fixture .. '/src/fixme.j'
write(fixme, 'function main takes nothing returns nothing\n'
  .. '    local integer x = 5\nendfunction\n')
vim.cmd.edit(vim.fn.fnameescape(fixme))
commands.fix()
check(wait_until(function()
  return not ((read(fixme) or ''):find('local integer x', 1, true))
end, 60000), ':Wc3Fix removes the unused local')
check(notified('WC3 Fix:'), ':Wc3Fix reports what it did')

-- ------------------------------------------------------------ :Wc3ExpandMacros
write(fixture .. '/src/macros.j', table.concat({
  '//! textmacro Getter takes NAME, TYPE',
  'function Get$NAME$ takes nothing returns $TYPE$',
  '    return Nope$NAME$',
  'endfunction',
  '//! endtextmacro', '',
}, '\n'))
local exp = fixture .. '/src/gold.j'
write(exp, table.concat({
  'globals', '    integer Gold = 0', 'endglobals',
  '//! runtextmacro Getter("Gold", "integer")', '',
}, '\n'))
vim.cmd.edit(vim.fn.fnameescape(exp))
commands.expand_macros()
check(text_of_named('wc3expanded://') ~= '',
  ':Wc3ExpandMacros opens the expanded view')
check(wait_until(function()
  local t = text_of_named('wc3expanded://')
  return t:find('function GetGold', 1, true) ~= nil
    and t:find('runtextmacro', 1, true) == nil
end, 30000), ':Wc3ExpandMacros expands the textmacro (GetGold made)')

-- ------------------------------------------------------------ show code views
if has_game then
  local trig = fixture .. '/src/showtrig.trg'
  write(trig, table.concat({
    '[trigger]', 'name="Spawn"', 'event=MapInitializationEvent()',
    'action=ForLoopAMultiple("1", "10")',
    '>action:0=DisplayTextToForce(GetPlayersAll(), "Hello")', '',
    '[variable]', 'name="i"', 'type="integer"', 'scope=local', 'size=1',
    'initial="0"', '',
  }, '\n'))
  vim.cmd.edit(vim.fn.fnameescape(trig))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  commands.show_jass()
  local jass_text = ''
  local jass_ok = wait_until(function()
    jass_text = text_of_named('wc3jass://')
    return jass_text:find('Trig_Spawn_Actions', 1, true) ~= nil
  end, 30000)
  check(jass_ok, ':Wc3ShowJass shows the trigger as JASS (got: ' .. jass_text:sub(1, 80) .. ')')
  focus(trig)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  commands.show_lua()
  check(wait_until(function()
    return text_of_named('wc3lua://'):find('Spawn', 1, true) ~= nil
  end, 30000), ':Wc3ShowLua shows the trigger as Lua')
  focus(trig)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  commands.show_angelscript()
  check(wait_until(function()
    return text_of_named('wc3as://'):find('Spawn', 1, true) ~= nil
  end, 30000), ':Wc3ShowAngelScript shows the trigger as AngelScript')
else
  io.write('skip: game-dependent show-code checks (NEOWAR_TEST_GAME unset)\n')
end

-- ------------------------------------------------------------ :Wc3Txt2Preview
local txt2 = fixture .. '/src/note.txt2'
write(txt2, 'h1. Hello\n\nSome *bold* text.\n')
vim.cmd.edit(vim.fn.fnameescape(txt2))
opened = {}
commands.txt2_preview()
check(wait_until(function() return #opened > 0 end, 30000), ':Wc3Txt2Preview answers')
if #opened > 0 then
  local f = opened[#opened]:gsub('^file://', '')
  check(f:sub(-5) == '.html' and ((read(f) or ''):find('<p', 1, true) ~= nil),
    ':Wc3Txt2Preview writes HTML and opens it')
end

-- ------------------------------------------------------------ :Wc3Split
if has_cli then
  local splitme = fixture .. '/src/splitme.j'
  write(splitme, table.concat({
    '//! zinc', 'library BigLib {',
    '    public function helper() {', '    }', '}', '//! endzinc', '',
    'function main takes nothing returns nothing', 'endfunction', '',
    'function config takes nothing returns nothing', 'endfunction', '',
    'globals', '    integer myGlobal = 0', 'endglobals', '',
  }, '\n'))
  vim.cmd.edit(vim.fn.fnameescape(splitme))
  select_pick = 'Split'
  commands.split()
  select_pick = nil
  check(wait_until(function()
    return vim.uv.fs_stat(fixture .. '/src/splitme/map.j') ~= nil
      and vim.uv.fs_stat(splitme) == nil
  end, 60000), ':Wc3Split (confirm) writes splitme/map.j and removes splitme.j')
  check(vim.uv.fs_stat(fixture .. '/src/splitme/globals.j') ~= nil,
    ':Wc3Split writes globals.j')
else
  io.write('skip: wc3 CLI not found (:Wc3Split checks)\n')
end

-- ------------------------------------------------------------ floats: asset plan, project info, all settings
if has_cli then
  close_floats()
  commands.asset_plan({ path = cmd_dir .. '/pic.blp' })
  check(wait_float('pic.blp', 30000), ':Wc3AssetPlan float lists the asset')
  close_floats()

  commands.project_info(fixture .. '/wc3.bni')
  check(wait_float('Sections (wc3 settings)', 30000),
    ':Wc3ProjectInfo float shows the settings sections')
  check(floats_text():find('Project: ' .. fixture, 1, true) ~= nil,
    ':Wc3ProjectInfo float names the project')
  check(floats_text():find('userdata', 1, true) == nil,
    ':Wc3ProjectInfo float shows no null-decoded (vim.NIL) fields')
  close_floats()

  commands.all_settings(fixture .. '/wc3.bni')
  check(wait_until(function()
    return text_of_named('wc3allsettings://'):find('[project]', 1, true) ~= nil
  end, 30000), ':Wc3AllSettings view shows the full settings')
  check(text_of_named('wc3allsettings://'):find('[code]', 1, true) ~= nil,
    ':Wc3AllSettings view includes the code section')
else
  io.write('skip: wc3 CLI not found (asset-plan/project-info/all-settings checks)\n')
end

-- ------------------------------------------------------------ :Wc3ChooseGame
if has_game and has_cli then
  local cg1 = cmd_dir .. '/cg1'
  local cg1_bni = '[code]\nsources=src\n\n[map]\nroot=root\n'
  write(cg1 .. '/wc3.bni', cg1_bni)
  input_answer = '/tmp' -- not a game folder: settings must refuse it
  select_pick = 'Cancel'
  local selects_before = #select_log
  commands.choose_game(cg1 .. '/wc3.bni')
  check(wait_until(function()
    for i = selects_before + 1, #select_log do
      if select_log[i].prompt:sub(1, 5) == 'WC3: ' then return true end
    end
    return false
  end, 60000), ':Wc3ChooseGame refuses a folder that is not a game')
  select_pick = nil
  check(read(cg1 .. '/wc3.bni') == cg1_bni,
    ':Wc3ChooseGame writes nothing for a refused folder')

  local cg2 = cmd_dir .. '/cg2'
  write(cg2 .. '/wc3.bni', cg1_bni)
  input_answer = game
  commands.choose_game(cg2 .. '/wc3.bni')
  check(wait_until(function()
    return ((read(cg2 .. '/wc3.bni') or ''):find('game=', 1, true) ~= nil)
  end, 60000), ':Wc3ChooseGame writes a checked game= into wc3.bni')
  check(((read(cg2 .. '/wc3.bni') or ''):find('game=' .. game, 1, true) ~= nil),
    ':Wc3ChooseGame writes the chosen folder')
else
  io.write('skip: game/CLI-dependent choose-game checks\n')
end

-- ------------------------------------------------------------ map commands
if has_map then
  local maps_dir = cmd_dir .. '/maps'
  local function copy_map(name)
    local dest = maps_dir .. '/' .. name
    write(dest, assert(read(sample_map), 'cannot read the sample map'))
    return dest
  end

  close_floats()
  local info_map = copy_map('info.w3x')
  commands.map_info({ path = info_map })
  check(wait_float('Map:', 30000), ':Wc3MapInfo float shows the map')
  check(floats_text():find(info_map, 1, true) ~= nil,
    ':Wc3MapInfo float names the map file')
  close_floats()

  local files_map = copy_map('files.w3x')
  select_pick = 'war3map.w3i'
  commands.map_files({ path = files_map })
  select_pick = nil
  local listed_w3i = false
  for _, it in ipairs(select_log[#select_log].items) do
    if type(it) == 'string' and it:sub(-12) == '/war3map.w3i' then listed_w3i = true end
  end
  check(listed_w3i, ':Wc3MapFiles lists the map files (incl. war3map.w3i)')
  check(vim.api.nvim_buf_get_name(0):sub(1, 9) == 'wc3map://',
    ':Wc3MapFiles opens the picked file in the map')
  vim.cmd('bwipeout!')

  local folder_map = copy_map('folder.w3x')
  local out_root = maps_dir .. '/outroot'
  select_pick = 'Convert (overwrite)'
  commands.map_to_folder({ path = folder_map, to = out_root })
  select_pick = nil
  check(vim.uv.fs_stat(out_root .. '/war3map.w3i') ~= nil,
    ':Wc3MapToFolder extracts the map files to the folder')
  close_floats()

  local names_map = copy_map('names.w3x')
  commands.map_restore_names({ path = names_map })
  check(notified('names restored'),
    ':Wc3MapRestoreNames restores (listfile) names')
  close_floats()

  vim.cmd.cd(fixture)
  commands.maps()
  local found_bni = false
  for _, it in ipairs(select_log[#select_log].items) do
    if it == fixture .. '/wc3.bni' then found_bni = true end
  end
  check(found_bni, ':Wc3Maps lists the projects/maps under here')
else
  io.write('skip: no sample map fixture (run.sh builds one when it can)\n')
end

-- ------------------------------------------------------------ build_on_save
check(require('neowar.config').defaults.build_on_save == false,
  'build_on_save defaults off')
if has_cli and has_map then
  local mb = fixture .. '/mapbuild'
  local mb_stat = assert(vim.uv.fs_stat(mb .. '/build/map.w3x'), 'mapbuild map missing')
  local before = mb_stat.mtime
  -- As setup() registers it when the option is on; the default-off
  -- wiring is the three lines in init.lua's setup().
  commands.register_build_on_save()
  vim.cmd.edit(vim.fn.fnameescape(mb .. '/src/main.j'))
  local mb_lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  mb_lines[#mb_lines + 1] = '// build_on_save probe'
  vim.api.nvim_buf_set_lines(0, 0, -1, false, mb_lines)
  vim.cmd.write()
  check(wait_until(function()
    local st = vim.uv.fs_stat(mb .. '/build/map.w3x')
    return st ~= nil and (st.mtime.sec ~= before.sec or st.mtime.nsec ~= before.nsec)
  end, 30000), 'build_on_save rebuilds the map after a write')
  pcall(vim.api.nvim_del_augroup_by_name, 'neowar-build-on-save')
  vim.cmd('bwipeout!')
else
  io.write('skip: CLI/sample-map-dependent build_on_save checks\n')
end


-- ------------------------------------------------------------ object browser + info
do
  local proto = require('neowar.protocol')
  local function obj_to_bytes(name, text)
    local args = server.wait_for(function(cb) server.objects(1, name, text, cb) end)
    return args and args[2], args and args[1]
  end
  local objproj = cmd_dir .. '/objproj'
  write(objproj .. '/wc3.bni', '[project]\n'
    .. (has_game and ('game=' .. game .. '\n') or '') .. '\n[map]\nroot=root\n')
  local w3u_text = '[w3u]\nversion=2\n\n[h000]\n_parent=hfoo\n\n[h001]\n_parent=ogru\n'
  local w3u_bin, w3u_err = obj_to_bytes(objproj .. '/root/war3map.w3u', w3u_text)
  check(w3u_bin ~= nil, 'object fixture built (' .. tostring(w3u_err) .. ')')
  if w3u_bin then write(objproj .. '/root/war3map.w3u', w3u_bin) end

  if has_game then
    vim.cmd.edit(vim.fn.fnameescape(objproj .. '/wc3.bni'))
    close_floats()
    commands.object_info({ 'h000', 'zzzz' })
    check(wait_float('h000:', 30000), ':Wc3ObjectInfo resolves a rawcode')
    check(floats_text():find('(unit)', 1, true) ~= nil,
      ':Wc3ObjectInfo shows the object kind')
    check(floats_text():find('zzzz: (unknown)', 1, true) ~= nil,
      ':Wc3ObjectInfo marks unknown rawcodes')
    close_floats()
  else
    io.write('skip: game-dependent object-info checks (NEOWAR_TEST_GAME unset)\n')
  end

  if w3u_bin then
    -- select_pick stays set until the (async) picker consumes it.
    select_pick = 'h000'
    commands.object_browser(objproj .. '/wc3.bni')
    local listed_both = wait_until(function()
      local last = select_log[#select_log]
      if not last or last.prompt ~= 'WC3 Objects — open:' then return false end
      for _, it in ipairs(last.items) do
        local label = type(it) == 'string' and it
          or (type(it) == 'table' and type(it.label) == 'string' and it.label) or ''
        if label:find('h001', 1, true) then return true end
      end
      return false
    end, 30000)
    check(listed_both, ':Wc3ObjectBrowser lists the project objects')
    local has_custom = false
    for _, it in ipairs(select_log[#select_log].items) do
      if type(it) == 'table' and type(it.label) == 'string'
        and it.label:find('Custom only (2)', 1, true) then
        has_custom = true
      end
    end
    check(has_custom, ':Wc3ObjectBrowser has a Custom only switch with count')
    local opened_obj = wait_until(function()
      return vim.api.nvim_buf_get_name(0):find('war3map.w3u', 1, true) ~= nil
    end, 30000)
    select_pick = nil
    check(opened_obj, ':Wc3ObjectBrowser opens the object file')
    check(vim.api.nvim_get_current_line() == '[h000]',
      ':Wc3ObjectBrowser jumps to the object section')
    vim.cmd('bwipeout!')
  end

  if has_map and w3u_bin then
    local map_copy = cmd_dir .. '/maps/objmap.w3x'
    write(map_copy, assert(read(sample_map), 'cannot read the sample map'))
    local wargs = server.wait_for(function(cb)
      server.fs(proto.FS_OP.WRITE, map_copy .. '/war3map.w3u', '',
        proto.FS_FLAG.CREATE + proto.FS_FLAG.OVERWRITE, w3u_bin,
        function(ans, err) cb(ans, err) end)
    end, 30000)
    local wans = wargs and wargs[1]
    check(wans ~= nil and not wans.error,
      'object fixture: war3map.w3u written into the map copy')
    select_pick = 'h001'
    commands.object_browser(map_copy)
    local opened_in_map = wait_until(function()
      local n = vim.api.nvim_buf_get_name(0)
      return n:sub(1, 9) == 'wc3map://' and n:find('war3map.w3u', 1, true) ~= nil
    end, 30000)
    select_pick = nil
    check(opened_in_map, ':Wc3ObjectBrowser opens an in-map object file')
    check(vim.api.nvim_get_current_line() == '[h001]',
      ':Wc3ObjectBrowser jumps to the in-map object section')
    vim.cmd('bwipeout!')
  end

  -- Direct jump by rawcode (no picker).
  do
    vim.cmd.edit(vim.fn.fnameescape(objproj .. '/wc3.bni'))
    commands.object_browser('h001')
    local jumped = wait_until(function()
      return vim.api.nvim_buf_get_name(0):find('war3map.w3u', 1, true) ~= nil
        and vim.api.nvim_get_current_line() == '[h001]'
    end, 30000)
    check(jumped, ':Wc3ObjectBrowser <rawcode> jumps straight to the object')
    vim.cmd('bwipeout!')
    vim.cmd.edit(vim.fn.fnameescape(objproj .. '/wc3.bni'))
    commands.object_browser('zzzz')
    check(notified('no object zzzz'),
      ':Wc3ObjectBrowser <rawcode> says when the rawcode is not in the project')
  end

  if has_game and w3u_bin then
    local objbrowser = require('neowar.objbrowser')
    local objproj_bni = objproj .. '/wc3.bni'
    vim.cmd.edit(vim.fn.fnameescape(objproj_bni))
    local answers = { 'h002', 'hfoo' }
    local orig_input = vim.ui.input
    vim.ui.input = function(opts, cb)
      local v = table.remove(answers, 1)
      cb(v or opts.default)
    end
    commands.object_new(objproj_bni)
    vim.ui.input = orig_input
    local created_buf = wait_until(function()
      return vim.api.nvim_buf_get_name(0):find('war3map.w3u', 1, true) ~= nil
        and vim.api.nvim_get_current_line() == '[h002]'
    end, 30000)
    check(created_buf, ':Wc3ObjectNew adds the object and opens it at its section')
    vim.cmd('bwipeout!')

    local dup_err = nil
    objbrowser.create({ file = objproj .. '/root/war3map.w3u' }, 'h002', 'hfoo', objproj_bni,
      function(_, err) dup_err = err end)
    wait_until(function() return dup_err ~= nil end, 30000)
    check(dup_err ~= nil and dup_err:find('already', 1, true) ~= nil,
      ':Wc3ObjectNew refuses a duplicate rawcode')

    local base_err = nil
    objbrowser.create({ file = objproj .. '/root/war3map.w3u' }, 'h003', 'zzzz', objproj_bni,
      function(_, err) base_err = err end)
    wait_until(function() return base_err ~= nil end, 30000)
    check(base_err ~= nil and base_err:find('not a known object', 1, true) ~= nil,
      ':Wc3ObjectNew refuses an unknown base')

    if has_map then
      local created, cerr = nil, nil
      objbrowser.create({ inner = cmd_dir .. '/maps/objmap.w3x/war3map.w3u' },
        'h009', 'hfoo', objproj_bni,
        function(entry, err) created, cerr = entry, err end)
      local made = wait_until(function() return created ~= nil or cerr ~= nil end, 30000)
      check(made and created ~= nil and created.code == 'h009',
        ':Wc3ObjectNew adds an object inside a map (' .. tostring(cerr) .. ')')
    end

    -- Standards: list, info float, changed copy. (Listing reads the
    -- game's SLK through the model backend: needs the full CLI.)
    if has_cli then
      vim.cmd.edit(vim.fn.fnameescape(objproj_bni))
      close_floats()
      select_pick = 'hfoo'
      commands.object_standards('unit')
      local std_ok = wait_float('hfoo:', 120000)
      select_pick = nil
      check(std_ok, ':Wc3ObjectStandards lists standards and shows info')
      close_floats()
      require('neowar.modelbackend').stop()
    else
      io.write('skip: CLI-dependent standards listing checks\n')
    end
    commands.object_standards('bogus')
    check(notified('unknown kind bogus'), ':Wc3ObjectStandards refuses an unknown kind')

    objbrowser._create_changed_copy(objproj_bni, 'unit', 'ogru')
    local copied = wait_until(function()
      return vim.api.nvim_buf_get_name(0):find('war3map.w3u', 1, true) ~= nil
        and vim.api.nvim_get_current_line() == '[ogru]'
    end, 60000)
    check(copied, ':Wc3ObjectStandards changed copy opens at the new section')
    local ogre_row = vim.api.nvim_win_get_cursor(0)[1]
    local after = vim.api.nvim_buf_get_lines(0, ogre_row, ogre_row + 1, false)[1] or ''
    check(after:find('_parent', 1, true) == nil,
      ':Wc3ObjectStandards changed copy has no _parent')
    vim.cmd('bwipeout!')

    -- Every kind's SLK yields ids (paths + first-column format).
    if has_cli then
      local backend = require('neowar.modelbackend')
      for kind, info in pairs(objbrowser._standard_kinds) do
        local sbytes, sdone = nil, false
        backend.read(objproj_bni, '', info.slk, false,
          function(b) sbytes = b; sdone = true end)
        wait_until(function() return sdone end, 60000)
        local sids = sbytes and objbrowser._slk_ids(sbytes) or {}
        check(#sids > 0, ':Wc3ObjectStandards SLK for ' .. kind .. ' yields ids')
      end
      backend.stop()
    else
      io.write('skip: CLI-dependent SLK coverage checks\n')
    end

    -- Command-line completion: kinds and project rawcodes.
    vim.cmd.edit(vim.fn.fnameescape(objproj_bni))
    local kind_hits = objbrowser.complete_kind('u')
    check(vim.tbl_contains(kind_hits, 'unit') and vim.tbl_contains(kind_hits, 'upgrade'),
      'kind completion offers matching kinds')
    check(#objbrowser.complete_kind('zzz') == 0, 'kind completion filters by prefix')
    local raw_hits = objbrowser.complete_rawcode('h00')
    check(vim.tbl_contains(raw_hits, 'h000') and vim.tbl_contains(raw_hits, 'h001'),
      "rawcode completion lists the project's objects")
    check(#objbrowser.complete_rawcode('zzzz') == 0, 'rawcode completion filters by prefix')
  end
end

-- ------------------------------------------------------------ :Wc3AiCondition
if has_game then
  local ai_path = cmd_dir .. '/objproj/root/test.wai'
  local one_skills = 'skills=' .. string.rep('AOmi,', 9) .. 'AOmi'
  local ai_text = '[wai]\nversion=2\nname="Test AI"\nrace=2\n'
    .. string.rep(one_skills .. '\n', 9)
    .. '\n[condition]\nindex=0\nname="Test"\n'
    .. 'test=GetBooleanAnd(condition:OperatorCompareBoolean("true", OperatorEqualENE, "true") ~"", '
    .. 'condition:OperatorCompareBoolean("true", OperatorEqualENE, "true") ~"")\n'
  local ai_args = server.wait_for(function(cb)
    server.objects(1, ai_path, ai_text, cb)
  end, 30000)
  local ai_bin, ai_err = ai_args and ai_args[2], ai_args and ai_args[1]
  check(ai_bin ~= nil, 'ai fixture built (' .. tostring(ai_err) .. ')')
  if ai_bin then
    write(ai_path, ai_bin)
    vim.cmd.edit(vim.fn.fnameescape(ai_path))
    for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if l:sub(1, 5) == 'test=' then
        vim.api.nvim_win_set_cursor(0, { i, 0 })
        break
      end
    end
    close_floats()
    commands.ai_condition(nil)
    check(wait_float('GetBooleanAnd', 30000),
      ':Wc3AiCondition parses the condition at the cursor (float: '
        .. floats_text():gsub('\n', ' | '):sub(1, 200) .. ')')
    check(floats_text():find(', known)', 1, true) ~= nil,
      ':Wc3AiCondition reports a known condition')
    check(floats_text():find(' and ', 1, true) ~= nil,
      ':Wc3AiCondition shows the condition phrase')
    close_floats()
    commands.ai_condition('NoSuchCondition()')
    check(wait_float('unknown', 30000), ':Wc3AiCondition marks an unknown condition')
    check(floats_text():find('Errors:', 1, true) ~= nil,
      ':Wc3AiCondition lists validation errors')
    close_floats()
    vim.cmd('bwipeout!')
  end
else
  io.write('skip: game-dependent ai-condition checks (NEOWAR_TEST_GAME unset)\n')
end

-- ------------------------------------------------------------ merge made/apply/discard (+ move)
if has_map then
  local mb = fixture .. '/mapbuild'
  local script_text = table.concat({
    'globals', '    integer MyVar = 0', 'endglobals', '',
    'function InitGlobals takes nothing returns nothing',
    '    set MyVar = 5', 'endfunction', '',
    'function MyFunc takes nothing returns nothing', 'endfunction', '',
    'function main takes nothing returns nothing',
    '    call InitGlobals()', '    call MyFunc()', 'endfunction', '',
    'function config takes nothing returns nothing', 'endfunction', '',
  }, '\n')
  local script = mb .. '/src/script.j'
  write(script, script_text)
  vim.cmd.edit(vim.fn.fnameescape(script))
  wait_until(function() return server.state.tokens[script] ~= nil end, 30000)
  local suri = vim.uri_from_fname(script)
  local lname = 'wc3merge://script.j?' .. suri
  local rname = 'wc3made://script.j?' .. suri
  commands.merge_made(nil)
  check(wait_until(function() return vim.fn.bufnr(lname) ~= -1 end, 60000),
    ':Wc3MergeMade opens the merge (left)')
  local lbuf = vim.fn.bufnr(lname)
  local ltext = lbuf ~= -1 and buf_text_of(lbuf) or ''
  check(ltext:find('set MyVar = 5', 1, true) ~= nil
    and ltext:find('call InitGlobals()', 1, true) == nil,
    ':Wc3MergeMade left inlines what main calls')
  local rbuf = vim.fn.bufnr(rname)
  check(rbuf ~= -1 and buf_text_of(rbuf):find('SetCameraBounds', 1, true) ~= nil,
    ":Wc3MergeMade right is the build's script")
  local mns = vim.api.nvim_create_namespace('neowar-merge')
  check(lbuf ~= -1 and #vim.api.nvim_buf_get_extmarks(lbuf, mns, 0, -1, {}) > 0,
    ':Wc3MergeMade marks lines the build also makes')
  if lbuf ~= -1 then
    local lwin = vim.fn.bufwinid(lbuf)
    if lwin ~= -1 then vim.api.nvim_set_current_win(lwin) end
    local llines = vim.api.nvim_buf_get_lines(lbuf, 0, -1, false)
    for i, l in ipairs(llines) do llines[i] = l:gsub('set MyVar = 5', 'set MyVar = 7') end
    vim.api.nvim_buf_set_lines(lbuf, 0, -1, false, llines)
  end
  commands.merge_apply()
  local sbuf = vim.fn.bufnr(script)
  check(wait_until(function()
    return sbuf ~= -1 and buf_text_of(sbuf):find('set MyVar = 7', 1, true) ~= nil
  end, 60000), ':Wc3MergeApply puts the merged main/config back')
  check(sbuf ~= -1 and buf_text_of(sbuf):find('function InitGlobals', 1, true) ~= nil,
    ":Wc3MergeApply keeps the file's own functions")
  check(vim.fn.bufnr(lname) == -1, ':Wc3MergeApply closes the merge')

  if sbuf ~= -1 then
    local swin = vim.fn.bufwinid(sbuf)
    if swin ~= -1 then vim.api.nvim_set_current_win(swin) end
  end
  commands.merge_made(nil)
  check(wait_until(function() return vim.fn.bufnr(lname) ~= -1 end, 60000),
    ':Wc3MergeMade reopens the merge')
  local lb2 = vim.fn.bufnr(lname)
  local lw = lb2 ~= -1 and vim.fn.bufwinid(lb2) or -1
  if lw ~= -1 then vim.api.nvim_set_current_win(lw) end
  commands.merge_discard()
  check(vim.fn.bufnr(lname) == -1, ':Wc3MergeDiscard closes the merge without applying')

  -- A root's own war3map.j (its project's only script): moved into
  -- the code first, then merged.
  local mv = cmd_dir .. '/moveme'
  write(mv .. '/wc3.bni', '[project]\n'
    .. (has_game and ('game=' .. game .. '\n') or '') .. '\n[map]\nroot=root\n')
  for _, f in ipairs({ 'war3map.w3i', 'war3map.w3e', 'war3map.doo', 'war3mapUnits.doo', 'war3map.wts' }) do
    local bytes = read(mb .. '/root/' .. f)
    if bytes then write(mv .. '/root/' .. f, bytes) end
  end
  local root_script = mv .. '/root/war3map.j'
  write(root_script, script_text)
  vim.cmd.edit(vim.fn.fnameescape(root_script))
  wait_until(function() return server.state.tokens[root_script] ~= nil end, 30000)
  local moved = mv .. '/src/war3map.j'
  local m_lname = 'wc3merge://war3map.j?' .. vim.uri_from_fname(moved)
  select_pick = 'Move and Merge'
  commands.merge_made(nil)
  local moved_ok = wait_until(function() return vim.uv.fs_stat(moved) ~= nil end, 60000)
  select_pick = nil
  check(moved_ok and vim.uv.fs_stat(root_script) == nil,
    ':Wc3MergeMade moves a root war3map.j into the code')
  check(((read(mv .. '/wc3.bni') or ''):find('sources=src', 1, true) ~= nil),
    ':Wc3MergeMade adds sources=src to wc3.bni')
  check(wait_until(function() return vim.fn.bufnr(m_lname) ~= -1 end, 60000),
    ':Wc3MergeMade merges after the move')
  local mlb = vim.fn.bufnr(m_lname)
  local mw = mlb ~= -1 and vim.fn.bufwinid(mlb) or -1
  if mw ~= -1 then vim.api.nvim_set_current_win(mw) end
  commands.merge_discard()
else
  io.write('skip: sample-map-dependent merge checks\n')
end

-- ------------------------------------------------------------ server floats + roots
close_floats()
commands.server_status()
check(wait_float('binary:', 20000), ':Wc3ServerStatus float shows the binary')
close_floats()

commands.mcp_config()
check(wait_float('mcpServers', 20000), ':Wc3McpConfig float shows the .mcp.json snippet')
check(floats_text():find('"args": ["mcp"]', 1, true) ~= nil,
  ':Wc3McpConfig float names the mcp command')
close_floats()

commands.server_log()
check(wait_until(function()
  for _, b in ipairs(float_bufs()) do
    if #buf_text_of(b) > 0 then return true end
  end
  return false
end, 20000), ':Wc3ServerLog float opens with the log')
close_floats()

focus(fixture .. '/src/demo.j')
commands.roots_changed()
check(notified('roots sent:'), ':Wc3RootsChanged re-sends the roots')

-- ------------------------------------------------------------ :Wc3StopBuild
local function count_notified(pat)
  local n = 0
  for _, m in ipairs(notifications) do
    if m.msg:find(pat, 1, true) then n = n + 1 end
  end
  return n
end
if has_cli and has_map then
  -- The build_on_save build's map lands before its exit callback
  -- clears the running state; wait for its completion notice.
  wait_until(function() return notified('WC3: built') end, 30000)
end
commands.stop_build()
check(notified('no build is running'), ':Wc3StopBuild says when nothing is running')
if has_cli and has_map then
  -- Same tick: the build cannot have exited before the stop lands.
  commands.build(fixture .. '/mapbuild/wc3.bni')
  commands.stop_build()
  check(wait_until(function() return notified('build stopped') end, 30000),
    ':Wc3StopBuild stops a running build')
  local idle_before = count_notified('no build is running')
  commands.stop_build()
  check(count_notified('no build is running') > idle_before,
    ':Wc3StopBuild clears the running state once stopped')
else
  io.write('skip: CLI/sample-map-dependent stop-build checks\n')
end

-- ------------------------------------------------------------ :Wc3StopTestMap
commands.stop_test_map()
check(notified('no game is running'), ':Wc3StopTestMap says when no game is running')
do
  -- No runner exists on this box to run a real game; a stand-in job
  -- exercises the same stop path (jobstop + state clearing).
  local fake_job = vim.fn.jobstart('sleep 30')
  commands._test_job = { job = fake_job }
  commands.stop_test_map()
  check(notified('stopping the game') and commands._test_job == nil,
    ':Wc3StopTestMap stops and clears the game job')
  check(wait_until(function()
    return vim.fn.jobwait({ fake_job }, 0)[1] ~= -1
  end, 10000), ':Wc3StopTestMap\'s job actually exited')
end

-- ------------------------------------------------------------ :checkhealth wc3-run
do
  vim.cmd('checkhealth neowar')
  local health_ok = wait_until(function()
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(b):sub(1, 9) == 'health://' then
        local t = buf_text_of(b)
        if t:find('wc3 server binary', 1, true) and t:find('wc3-run', 1, true) then
          return true
        end
      end
    end
    return false
  end, 30000)
  check(health_ok, ':checkhealth reports the wc3-run (Test Map) state')
end

-- ------------------------------------------------------------ restart (last: it replaces the session's server)
commands.restart_server()
check(notified('server restarted'), ':Wc3RestartServer reports the restart')
check(wait_until(function()
  return #vim.lsp.get_clients({ name = 'neowar' }) > 0
end, 30000), ':Wc3RestartServer re-attaches a client')

server.stop()
if failures > 0 then
  io.write(('spec_commands: %d failure(s)\n'):format(failures))
  io.flush()
  os.exit(1)
end
io.write('spec_commands: OK\n')
io.flush()
os.exit(0)
