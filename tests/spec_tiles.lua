-- TilesLost prompt (`tiles.lost`) and its KeepTiles answer. Env:
-- NEOWAR_TEST_BIN, NEOWAR_FIXTURE (from run.sh).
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

require('neowar').setup({ bin = bin, lazy = false, warraft_url = false })
local server = require('neowar.server')
local util = require('neowar.util')
local tiles = require('neowar.tiles')

local function finish()
  if failures > 0 then
    io.write(('spec_tiles: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_tiles: OK\n')
  io.flush()
  os.exit(0)
end

-- Stubs for the dialog, notifications, and the server call.
local pick
local prompts, kept, notices = {}, {}, {}
local orig_select, orig_notify = vim.ui.select, vim.notify
local orig_running, orig_keep = server.is_running, server.keep_tiles
vim.ui.select = function(items, opts, cb)
  prompts[#prompts + 1] = { items = items, prompt = opts.prompt }
  cb(pick)
end
vim.notify = function(msg, level)
  notices[#notices + 1] = { msg = msg, level = level }
end
server.is_running = function() return true end

-- Summary: 8 tiles, then "and N more".
local ten = {}
for i = 1, 10 do ten[i] = 'T' .. i .. '=0,0,1' end
local summary = tiles.summary(ten)
check(summary == 'T1=0,0,1; T2=0,0,1; T3=0,0,1; T4=0,0,1; T5=0,0,1; '
  .. 'T6=0,0,1; T7=0,0,1; T8=0,0,1; and 2 more', 'summary: 8 tiles and 2 more')
check(tiles.summary({ 'Oaby=0,0,1' }) == 'Oaby=0,0,1', 'summary: short list')

-- Keep in tiles.bni: sends KeepTiles with the root as asked.
pick = 'Keep in tiles.bni'
server.keep_tiles = function(root, cb)
  kept[#kept + 1] = root
  cb(nil)
end
tiles.lost({
  root = fixture .. '/root/',
  table = fixture .. '/root/TerrainArt/Terrain.slk',
  tiles = { 'Oaby=0,0,1', 'Ldrt=1,0,0' },
})
vim.wait(800, function() return #prompts > 0 and #kept > 0 end, 25, false)
check(#prompts == 1, 'prompt shown for lost tiles')
local p = prompts[1].prompt or ''
check(p:find('root: the map', 1, true) ~= nil, 'prompt names the project')
check(p:find('2 (walking, flying, building; 1 forbids)', 1, true) ~= nil, 'prompt counts the tiles')
check(p:find('Oaby=0,0,1; Ldrt=1,0,0', 1, true) ~= nil, 'prompt lists the tiles')
check(prompts[1].items[1] == 'Keep in tiles.bni'
  and prompts[1].items[2] == "Use the Game's", 'prompt choices')
check(#kept == 1 and kept[1] == fixture .. '/root/', 'KeepTiles sent with the root')
check(#notices == 0, 'no error notice on success')

-- Use the Game's: no KeepTiles request.
pick = "Use the Game's"
prompts, kept = {}, {}
tiles.lost({
  root = fixture .. '/root/',
  table = fixture .. '/root/TerrainArt/Terrain.slk',
  tiles = { 'Oaby=0,0,1' },
})
vim.wait(800, function() return #prompts > 0 end, 25, false)
check(#prompts == 1 and #kept == 0, 'Use the Game\'s sends nothing')

-- Terrain.slk back (saved again): no prompt.
local back = fixture .. '/root/TerrainArt/Terrain.slk'
util.write_file(back, '')
pick = 'Keep in tiles.bni'
prompts, kept = {}, {}
tiles.lost({
  root = fixture .. '/root/',
  table = back,
  tiles = { 'Oaby=0,0,1' },
})
vim.wait(800, function() return false end, 25, false)
check(#prompts == 0 and #kept == 0, 'Terrain.slk here again: not asked')
os.remove(back)

-- Server error answering KeepTiles: reported.
pick = 'Keep in tiles.bni'
prompts, kept, notices = {}, {}, {}
server.keep_tiles = function(root, cb)
  kept[#kept + 1] = root
  cb('disk full')
end
tiles.lost({
  root = fixture .. '/root/',
  table = fixture .. '/root/TerrainArt/Terrain.slk',
  tiles = { 'Oaby=0,0,1' },
})
vim.wait(800, function() return #notices > 0 end, 25, false)
check(#notices == 1 and notices[1].msg == 'WC3: disk full', 'KeepTiles error reported')

-- Server not running when accepted: reported, no call.
pick = 'Keep in tiles.bni'
prompts, kept, notices = {}, {}, {}
server.is_running = function() return false end
tiles.lost({
  root = fixture .. '/root/',
  table = fixture .. '/root/TerrainArt/Terrain.slk',
  tiles = { 'Oaby=0,0,1' },
})
vim.wait(800, function() return #notices > 0 end, 25, false)
check(#prompts == 1 and #kept == 0
  and notices[1].msg == "WC3: the server isn't running, tiles.bni isn't written.",
  'server stopped: refusal reported')

vim.ui.select, vim.notify = orig_select, orig_notify
server.is_running, server.keep_tiles = orig_running, orig_keep

-- Over the wire, when the binary speaks KeepTiles (newer binaries do):
-- a root with nothing lost still gets its Converted answer, with the
-- server's refusal.
local probe = vim.fn.system({ bin, 'transitions' })
if vim.v.shell_error == 0 then
  local ok, reason = server.ensure()
  check(ok, 'server starts for KeepTiles (' .. tostring(reason) .. ')')
  if ok then
    local err, done = nil, false
    server.keep_tiles(fixture, function(e) err = e; done = true end, 5000)
    vim.wait(6000, function() return done end, 25, false)
    check(done and type(err) == 'string' and err:find('nothing to keep', 1, true) ~= nil,
      'KeepTiles answered with the server error (' .. tostring(err) .. ')')
  end
else
  print('skip: wire KeepTiles check (binary predates it)')
end
finish()
