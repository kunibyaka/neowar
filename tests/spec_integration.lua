-- Integration spec against a real `wc3` binary + fixture project.
-- Env: NEOWAR_TEST_BIN (required), NEOWAR_TEST_GAME (optional game
-- folder; name checks need it), NEOWAR_FIXTURE (required, made by
-- run.sh), NEOWAR_TEST_BUILD=1 (opt-in: also run :Wc3Build).
local failures = 0
local function check(cond, msg)
  if not cond then
    failures = failures + 1
    io.write('FAIL: ' .. msg .. '\n')
    io.flush()
  else
    io.write('ok: ' .. msg .. '\n')
  end
end

local fixture = assert(os.getenv('NEOWAR_FIXTURE'), 'NEOWAR_FIXTURE not set')
local bin = assert(os.getenv('NEOWAR_TEST_BIN'), 'NEOWAR_TEST_BIN not set')
local game = os.getenv('NEOWAR_TEST_GAME')

require('neowar').setup({
  bin = bin,
  lazy = false,
  warraft_url = false, -- no network in tests
  rename_warn_in_maps = false,
})

local server = require('neowar.server')
local util = require('neowar.util')

local demo = fixture .. '/src/demo.j'
local main = fixture .. '/src/main.j'
local manifest_path = fixture .. '/wc3.bni'

-- Open the demo (Zinc library) and wait for the client + tokens.
vim.cmd.edit(vim.fn.fnameescape(demo))
local attached = vim.wait(15000, function()
  return #vim.lsp.get_clients({ name = 'neowar' }) > 0
end, 25, false)
check(attached, 'LSP client attached')

local got_tokens = vim.wait(15000, function()
  local t = server.state.tokens[demo]
  return t ~= nil and #t.data > 0
end, 25, false)
check(got_tokens, 'semantic tokens received for demo.j')
check(server.state.legend ~= nil and #server.state.legend.types > 0, 'legend received')

local function client()
  return vim.lsp.get_clients({ name = 'neowar' })[1]
end

local function request(method, params, timeout)
  local c = client()
  if not c then return nil, 'no client' end
  local bufnr = vim.uri_to_bufnr(params.textDocument and params.textDocument.uri or '')
  local ok, result = pcall(c.request_sync, c, method, params, timeout or 10000, bufnr)
  if not ok then return nil, tostring(result) end
  return result
end

local demo_uri = vim.uri_from_fname(demo)

-- Semantic tokens via LSP.
local st = request('textDocument/semanticTokens/full', {
  textDocument = { uri = demo_uri },
})
check(st ~= nil and st.result ~= nil and #((st.result or {}).data or {}) >= 5
  and #((st.result or {}).data or {}) % 5 == 0,
  'semanticTokens/full returns token data')

-- Hover on onInit (demo.j line 5, 1-based; 0-based line 4). Retry
-- until a deadline: the first hover can race the project's load.
-- (A fixed retry count with 10s requests could outlast run.sh's
-- per-spec timeout when the server is slow to answer without a game.)
local hover_text = ''
local hover_deadline = vim.uv.now() + 60000
while vim.uv.now() < hover_deadline do
  local hov = request('textDocument/hover', {
    textDocument = { uri = demo_uri },
    position = { line = 4, character = 14 },
  }, 5000)
  local contents = nil
  if hov and type(hov.result) == 'table' and type(hov.result.contents) == 'table' then
    contents = hov.result.contents
  end
  if contents and type(contents.value) == 'string' then
    hover_text = contents.value
  end
  if hover_text:find('onInit', 1, true) then break end
  vim.wait(500, function() return false end, 50, false)
end
check(hover_text:find('onInit', 1, true) ~= nil, 'hover on onInit mentions it: ' .. hover_text:sub(1, 80))

-- main.j: definition of a native (only meaningful with the game) and
-- an unknown-name diagnostic.
vim.cmd.edit(vim.fn.fnameescape(main))
local main_uri = vim.uri_from_fname(main)
vim.wait(15000, function()
  return server.state.tokens[main] ~= nil
end, 25, false)

local main_buf = vim.api.nvim_get_current_buf()
if game and game ~= '' then
  local def = request('textDocument/definition', {
    textDocument = { uri = main_uri },
    position = { line = 1, character = 30 }, -- inside CreateUnit(
  })
  check(def ~= nil and def.result ~= nil and #def.result > 0,
    'definition of CreateUnit resolves (game common.j)')

  local got_diag = vim.wait(15000, function()
    for _, d in ipairs(vim.diagnostic.get(main_buf)) do
      if d.message:find('UndefinedThing', 1, true) then return true end
    end
    return false
  end, 25, false)
  check(got_diag, 'unknown-name diagnostic for UndefinedThing')
else
  io.write('skip: game-dependent checks (NEOWAR_TEST_GAME unset)\n')
end

-- wc3.bni itself: the fixture's unknown `dialect` key is a warning.
vim.cmd.edit(vim.fn.fnameescape(manifest_path))
local bni_buf = vim.api.nvim_get_current_buf()
local got_bni = vim.wait(15000, function()
  for _, d in ipairs(vim.diagnostic.get(bni_buf)) do
    if d.message:find('dialect', 1, true) then return true end
  end
  return false
end, 25, false)
check(got_bni, 'wc3.bni unknown-setting diagnostic')

-- Formatting query roundtrip (no crash; edits may be empty).
local fmt = request('textDocument/formatting', {
  textDocument = { uri = main_uri },
  options = { tabSize = 4, insertSpaces = true },
})
check(fmt ~= nil and fmt.err == nil, 'formatting request answered')

-- Objects conversion wiring: garbage .w3a shows the read-error page.
local bad = fixture .. '/src/bad.w3a'
local f = assert(io.open(bad, 'wb'))
f:write('not a w3a file at all, just garbage bytes......... ..........')
f:close()
vim.cmd.edit(vim.fn.fnameescape(bad))
local lines = vim.api.nvim_buf_get_lines(0, 0, 3, false)
check(lines[1] and lines[1]:find('cannot read', 1, true) ~= nil,
  'bad .w3a shows read error (got: ' .. tostring(lines[1]) .. ')')
check(vim.bo.filetype == 'text', 'bad .w3a falls back to text filetype')

-- Health module loads.
local ok_health = pcall(require('neowar.health').check)
check(ok_health, ':checkhealth neowar runs')

-- Optional: a real build of the fixture (root/ must hold a map's files;
-- run.sh prepares it only when NEOWAR_TEST_BUILD=1 with a game folder).
if os.getenv('NEOWAR_TEST_BUILD') == '1' then
  vim.cmd.edit(vim.fn.fnameescape(main))
  vim.cmd('Wc3Build')
  local built = vim.wait(180000, function()
    return vim.uv.fs_stat(fixture .. '/build/map.w3x') ~= nil
  end, 500, false)
  check(built, ':Wc3Build produced build/map.w3x')
end

require('neowar.server').stop()
local _ = util
if failures > 0 then
  io.write(('spec_integration: %d failure(s)\n'):format(failures))
  io.flush()
  os.exit(1)
end
io.write('spec_integration: OK\n')
io.flush()
os.exit(0)
