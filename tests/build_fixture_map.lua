-- Make a new map's files in a fixture project's map root, via the
-- `wc3 mcp` tool `map_new` (the same code the World Editor's New Map
-- uses). run.sh uses this for the NEOWAR_TEST_BUILD=1 build fixture
-- and for the sample .w3x the commands spec maps against.
-- Env: NEOWAR_TEST_BIN (the wc3 CLI; a lone wc3-server has no mcp
-- mode and this fails), NEOWAR_MAP_PROJECT (the project folder).
-- Exit 0 only when the map files landed (war3map.w3i in the root the
-- tool made them in).
local bin = assert(os.getenv('NEOWAR_TEST_BIN'), 'NEOWAR_TEST_BIN not set')
local project = assert(os.getenv('NEOWAR_MAP_PROJECT'), 'NEOWAR_MAP_PROJECT not set')

local out_buf, err_buf = '', ''
local obj = vim.system({ bin, 'mcp' }, {
  stdin = true,
  text = true,
  stdout = function(_, data) if data then out_buf = out_buf .. data end end,
  stderr = function(_, data) if data then err_buf = err_buf .. data end end,
})

local function fail(msg)
  io.stderr:write('build_fixture_map: ' .. msg .. '\n')
  if err_buf ~= '' then io.stderr:write('wc3 mcp stderr: ' .. err_buf .. '\n') end
  pcall(function() obj:kill(15) end)
  os.exit(1)
end

local function response_for(id)
  for line in (out_buf .. '\n'):gmatch('([^\n]*)\n') do
    if line ~= '' then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok and type(decoded) == 'table' and decoded.id == id then return decoded end
    end
  end
  return nil
end

local function send(payload)
  obj:write(vim.json.encode(payload) .. '\n')
end

send({
  jsonrpc = '2.0', id = 1, method = 'initialize',
  params = {
    protocolVersion = '2025-06-18', capabilities = {},
    clientInfo = { name = 'neowar-tests', version = '1' },
  },
})
if not vim.wait(30000, function() return response_for(1) ~= nil end, 25, false) then
  fail('`wc3 mcp` did not answer initialize (a lone wc3-server has no mcp mode)')
end

send({ jsonrpc = '2.0', method = 'notifications/initialized' })
send({
  jsonrpc = '2.0', id = 2, method = 'tools/call',
  params = { name = 'map_new', arguments = { project = project } },
})
if not vim.wait(60000, function() return response_for(2) ~= nil end, 25, false) then
  fail('`wc3 mcp` did not answer map_new')
end

local resp = response_for(2)
local result = resp.result
if resp.error or not result or result.isError then
  local text = result and result.content and result.content[1] and result.content[1].text
  fail('map_new failed: ' .. tostring(text or (resp.error and resp.error.message) or vim.inspect(resp)))
end
local ok, made = pcall(vim.json.decode, result.content[1].text)
local into = ok and type(made) == 'table' and made.into or nil
if not into or not vim.uv.fs_stat(into .. '/war3map.w3i') then
  fail('map_new reported no war3map.w3i under ' .. tostring(into))
end

io.write('map_new: made a map in ' .. into .. '\n')
pcall(function() obj:kill(15) end)
os.exit(0)
