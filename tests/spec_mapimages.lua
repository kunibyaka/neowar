-- :Wc3MapImage (MCP picture content written to PNG) and :Wc3MapDerive.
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
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end
local function notified_since(idx, pat)
  for i = idx + 1, #notifications do
    if notifications[i]:find(pat, 1, true) then return true, notifications[i] end
  end
  return false
end
local function wait_notify(idx, pat, ms)
  local ok, line
  local done = vim.wait(ms or 20000, function()
    ok, line = notified_since(idx, pat)
    return ok
  end, 20, false)
  return done, line
end

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local agent = require('neowar.agent')
local mapimages = require('neowar.mapimages')

local function finish()
  if failures > 0 then
    io.write(('spec_mapimages: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_mapimages: OK\n')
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

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/src', 'p')
vim.fn.mkdir(dir .. '/root', 'p')
local manifest_path = dir .. '/wc3.bni'
util.write_file(manifest_path, '[code]\nsources=src\n\n[map]\nroot=root\n')
local main_path = dir .. '/src/main.j'
util.write_file(main_path, 'function main takes nothing returns nothing\nendfunction\n')
call_tool('map_new', { project = dir })
vim.cmd.edit(vim.fn.fnameescape(main_path))
local wpm_path = dir .. '/root/war3map.wpm'
util.write_file(wpm_path, 'dummy')

check(mapimages._auto_into(manifest_path) == 'root',
  'map derive: auto_into picks the directory map root')

-- Argument parsing.
local o1, m1 = mapimages._parse_args({ 'pathing', '--scale=4', '--show=no-walk',
  '--region=0,0,2,2', '--out=x.png', '--map=map.w3x', '--no-open' })
check(o1.kind == 'pathing' and o1.scale == 4 and o1.show == 'no-walk'
  and #o1.region == 4 and o1.out == 'x.png' and m1 == 'map.w3x' and o1.no_open,
  'map image: parses kind and options')

-- Mocked MCP content: pathing and terrain tool arguments + PNG write.
local orig_content = agent.call_tool_content
local orig_open = agent.open_external
local calls, opened = {}, {}
local fake_png = 'PNG-BYTES'
agent.open_external = function(path) opened[#opened + 1] = path end
agent.call_tool_content = function(name, args, opts, cb)
  calls[#calls + 1] = { name = name, args = vim.deepcopy(args), opts = opts }
  cb({ content = {
    { type = 'text', text = 'Pathing, columns 0..64 of 64x64, north up.\nsecond note' },
    { type = 'image', mimeType = 'image/png', data = vim.base64.encode(fake_png) },
  } }, nil)
end

local out1 = dir .. '/out_pathing.png'
notifications = {}
local n0 = #notifications
mapimages.map_image({ 'pathing', '--scale=4', '--show=no-walk', '--region=0,0,2,2',
  '--out=' .. out1 })
check(#calls == 1 and calls[1].name == 'wpm_image'
  and calls[1].args.path == wpm_path and calls[1].args.archive == nil
  and calls[1].args.project == nil and calls[1].args.scale == 4
  and calls[1].args.show == 'no-walk' and calls[1].args.x == 0
  and calls[1].args.y == 0 and calls[1].args.width == 2 and calls[1].args.height == 2,
  'map image: pathing sends wpm_image args (no project)')
check(util.read_file(out1) == fake_png, 'map image: decoded PNG bytes written to --out')
check(opened[1] == out1, 'map image: external viewer opened with the written PNG')
check(notified_since(n0, 'pathing image written to ' .. out1),
  'map image: notification names the written file')

calls = {}
local out2 = dir .. '/out_terrain.png'
n0 = #notifications
mapimages.map_image({ 'terrain', '--show=regions,units', '--scale=2',
  '--out=' .. out2, '--no-open' })
check(#calls == 1 and calls[1].name == 'w3e_image'
  and calls[1].args.path == dir .. '/root/war3map.w3e'
  and calls[1].args.project == manifest_path and calls[1].args.scale == 2
  and type(calls[1].args.show) == 'table' and #calls[1].args.show == 2
  and calls[1].args.show[1] == 'regions' and calls[1].args.show[2] == 'units',
  'map image: terrain sends w3e_image args with project and show marks')
check(util.read_file(out2) == fake_png and #opened == 1,
  'map image: --no-open writes the PNG without opening a viewer')

-- Real MCP picture call (the CLI drops images; this exercises wc3 mcp).
agent.call_tool_content = orig_content
local out3 = dir .. '/out_real.png'
n0 = #notifications
mapimages.map_image({ 'terrain', '--scale=1', '--out=' .. out3 })
check(wait_notify(n0, 'terrain image written to ' .. out3, 20000),
  'map image: real w3e_image through wc3 mcp writes the picture')
local png = util.read_file(out3) or ''
check(png:sub(1, 8) == '\137PNG\r\n\26\n', 'map image: real output is a PNG file')
check(opened[#opened] == out3, 'map image: real picture opened externally')

-- Real map_derive into the project's directory root automatically.
notifications = {}
n0 = #notifications
vim.fn.delete(wpm_path)
mapimages.map_derive({ '--what=pathing' })
local ok, line = wait_notify(n0, 'derived 1 file(s)', 20000)
check(ok and util.read_file(wpm_path) ~= nil,
  'map derive: generates war3map.wpm into root automatically (' .. tostring(line) .. ')')

-- Missing project target notice (no project context): use a pathless bad project.
notifications = {}
n0 = #notifications
mapimages.map_image({ 'terrain', '--map=' .. dir .. '/missing.w3x', '--out=' .. dir .. '/none.png' })
check(wait_notify(n0, 'terrain image', 15000),
  'map image: nonexistent archive reports a tool error')

agent.call_tool_content = orig_content
agent.open_external = orig_open
vim.fn.delete(dir, 'rf')
finish()
