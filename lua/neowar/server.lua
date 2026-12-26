-- The `wc3 server` client: one process, spawned over stdio pipes,
-- speaking the binary protocol (`protocol.lua`).
--
-- The server keeps every file of every project in memory, watches the
-- disk itself, and *pushes* one `File` message per changed file
-- (diagnostics for all of them, semantic tokens for open ones,
-- including files never opened here). Only cursor questions are asked
-- (`Query` kinds) and answered after everything before them was
-- analyzed, so an answer is never stale. This module owns the process
-- and that traffic; `lsp.lua` turns it into LSP for Neovim's client.

local protocol = require('neowar.protocol')
local util = require('neowar.util')
local events = require('neowar.events')

local M = {}

M.state = {
  proc = nil,
  stdin = nil,
  stdout = nil,
  stderr = nil,
  buf = '', -- unparsed stdout bytes
  pending = {}, -- request id -> {cb=fn, timer=uv_timer}
  next_request = 1,
  tracked = {}, -- id -> lang (documents the server knows are open)
  tokens = {}, -- id -> {version=integer, data=integer[]}
  diagnostics = {}, -- id -> File diagnostics (last word)
  legend = nil, -- {types=string[], modifiers=string[]}
  generated = {}, -- id -> true (scripts a build made)
  status = {}, -- server busy steps, outermost first
  log = {}, -- stderr lines (for :Wc3ServerLog)
  bin = nil, -- resolved binary info {path=string, mode='cli'|'server'}
}

-- Hooks set by lsp.lua / declarations.lua.
M.on_file = nil
M.on_legend = nil
M.on_status = nil
M.on_wanted = nil
M.on_tiles_lost = nil
M.on_exit = nil

local function plugin_root()
  local source = debug.getinfo(1, 'S').source:sub(2)
  -- <root>/lua/neowar/server.lua
  return util.dirname(util.dirname(util.dirname(source)))
end
M.plugin_root = plugin_root

--- Resolve the server binary. Order: config.bin, $WC3_BIN,
--- <plugin>/bin/{wc3,wc3-server}, `wc3`/`wc3-server` on PATH.
--- Returns {path, mode} or nil + reason. A `wc3-server` binary is the
--- same backend without the `server` subcommand (and without the
--- build/test CLI).
function M.find_bin()
  local cfg = require('neowar.config').get()
  local root = plugin_root()
  local candidates = {}
  local function add(p)
    if p and p ~= '' then candidates[#candidates + 1] = p end
  end
  add(cfg.bin)
  add(vim.env.WC3_BIN)
  add(util.join(root, 'bin', 'wc3'))
  add(util.join(root, 'bin', 'wc3-server'))
  add(vim.fn.exepath('wc3'))
  add(vim.fn.exepath('wc3-server'))
  for _, path in ipairs(candidates) do
    if vim.uv.fs_stat(path) then
      local base = util.basename(path)
      local mode = (base == 'wc3-server' or base == 'wc3-server.exe') and 'server' or 'cli'
      -- Absolutize: spawns run with cwd=<project>, where a relative
      -- bin (from setup) would not resolve.
      return { path = vim.fn.fnamemodify(path, ':p'), mode = mode }
    end
  end
  return nil, 'no wc3 binary found (config.bin, $WC3_BIN, ' .. root
    .. '/bin/, or PATH); see :Wc3BuildServer or README'
end

--- The full `wc3` CLI binary (build/test/settings/split/asset-plan),
--- when one is around. Nil + reason otherwise (a lone `wc3-server`
--- cannot build).
function M.find_cli()
  local cfg = require('neowar.config').get()
  local root = plugin_root()
  local candidates = {}
  local function add(p)
    if p and p ~= '' then candidates[#candidates + 1] = p end
  end
  add(cfg.cli_bin)
  add(vim.env.WC3_CLI)
  if cfg.bin and util.basename(cfg.bin) ~= 'wc3-server' and not cfg.bin:match('wc3%-server%.exe$') then
    add(cfg.bin)
  end
  add(util.join(root, 'bin', 'wc3'))
  add(vim.fn.exepath('wc3'))
  for _, path in ipairs(candidates) do
    -- Absolutize, as in find_bin: CLI runs use cwd=<project>.
    if vim.uv.fs_stat(path) then return vim.fn.fnamemodify(path, ':p') end
  end
  return nil, 'no full `wc3` CLI binary found (only the language server); '
    .. 'build one with :Wc3BuildServer'
end

function M.is_running()
  return M.state.proc ~= nil
end

local function log_line(line)
  local log = M.state.log
  log[#log + 1] = line
  if #log > 200 then table.remove(log, 1) end
end

local function resolve_pending(request, value)
  local entry = M.state.pending[request]
  if not entry then return end
  M.state.pending[request] = nil
  if entry.timer then
    pcall(function() entry.timer:stop() end)
    pcall(function() entry.timer:close() end)
  end
  entry.cb(value)
end

local function fail_pending(reason)
  for request in pairs(M.state.pending) do
    resolve_pending(request, nil)
  end
  log_line('server ended: ' .. reason)
end

local function dispatch(kind, body)
  local ok, msg = pcall(protocol.decode, kind, body)
  if not ok then
    log_line(('decode error (kind %d): %s'):format(kind, msg))
    return
  end
  if not msg then return end
  if msg.kind == 'file' then
    M.state.diagnostics[msg.id] = msg.diagnostics
    if msg.generated then M.state.generated[msg.id] = true
    else M.state.generated[msg.id] = nil end
    -- Tokens are only sent for open documents; keep the last ones.
    if M.state.tracked[msg.id] ~= nil then
      M.state.tokens[msg.id] = { version = msg.version, data = msg.tokens }
    end
    if M.on_file then M.on_file(msg) end
  elseif msg.kind == 'legend' then
    M.state.legend = { types = msg.types, modifiers = msg.modifiers }
    if M.on_legend then M.on_legend(msg) end
  elseif msg.kind == 'status' then
    M.state.status = msg.steps
    if M.on_status then M.on_status(msg.steps) end
    events.emit(events.STATUS, { steps = msg.steps })
  elseif msg.kind == 'wanted' then
    if M.on_wanted then M.on_wanted(msg.names) end
  elseif msg.kind == 'tiles_lost' then
    if M.on_tiles_lost then M.on_tiles_lost(msg) end
  else
    -- answer / fs / texture / objects / converted / icons
    resolve_pending(msg.request, msg)
  end
end

local function on_stdout(err, chunk)
  if err then
    log_line('stdout: ' .. tostring(err))
    return
  end
  if not chunk then return end
  local buf = M.state.buf .. chunk
  while #buf >= 5 do
    local len = protocol.frame_body_length(buf, 1)
    if #buf < 5 + len then break end
    local kind = buf:byte(5)
    local body = buf:sub(6, 5 + len)
    buf = buf:sub(6 + len)
    -- Decode on the main loop: handlers touch buffers/diagnostics.
    vim.schedule(function() dispatch(kind, body) end)
  end
  M.state.buf = buf
end

local function on_stderr(err, chunk)
  if err or not chunk then return end
  for line in (chunk .. '\n'):gmatch('([^\n]*)\n') do
    if line ~= '' then log_line(line) end
  end
end

--- Start the server if it is not running. Returns true, or nil+reason.
function M.ensure()
  if M.is_running() then return true end
  local bin, reason = M.find_bin()
  if not bin then return nil, reason end
  local stdin = vim.uv.new_pipe(false)
  local stdout = vim.uv.new_pipe(false)
  local stderr = vim.uv.new_pipe(false)
  local args = bin.mode == 'cli' and { 'server' } or {}
  local proc
  proc = vim.uv.spawn(bin.path, {
    args = args,
    stdio = { stdin, stdout, stderr },
    cwd = vim.uv.cwd(),
  }, function(code, signal)
    vim.schedule(function()
      if M.state.proc == proc then
        M.state.proc = nil
        M.state.stdin, M.state.stdout, M.state.stderr = nil, nil, nil
        M.state.tracked = {}
        fail_pending(('exit code %s signal %s'):format(code or '?', signal or '?'))
        util.error(('wc3 server ended (code %s). See :Wc3ServerLog'):format(code or '?'))
        if M.on_exit then M.on_exit(code, signal) end
      end
    end)
  end)
  if not proc then
    stdin:close(); stdout:close(); stderr:close()
    return nil, 'cannot start ' .. bin.path
  end
  M.state.proc, M.state.stdin, M.state.stdout, M.state.stderr = proc, stdin, stdout, stderr
  M.state.bin = bin
  M.state.buf = ''
  stdout:read_start(on_stdout)
  stderr:read_start(on_stderr)
  log_line('started ' .. bin.path .. ' ' .. table.concat(args, ' '))
  return true
end

function M.stop()
  local state = M.state
  if state.stdin then
    pcall(function() state.stdin:close() end)
  end
  if state.proc then
    local proc = state.proc
    state.proc = nil
    pcall(function() proc:close() end)
  end
  fail_pending('stopped')
end

function M.send(frame)
  local stdin = M.state.stdin
  if not stdin then return false end
  stdin:write(frame)
  return true
end

--- Send the workspace roots (`Init`): the server loads every project
--- under them and watches them.
function M.send_roots(roots)
  if not M.is_running() then return end
  M.send(protocol.encode.init(roots))
end

function M.open_doc(id, path, lang, version, text)
  if not M.send(protocol.encode.open(id, path, lang, version, text)) then return end
  M.state.tracked[id] = lang
end

function M.edit_doc(id, version, changes)
  M.send(protocol.encode.edit(id, version, changes))
end

function M.lang_doc(id, lang)
  if M.send(protocol.encode.lang(id, lang)) then
    M.state.tracked[id] = lang
  end
end

function M.close_doc(id)
  M.state.tracked[id] = nil
  M.state.tokens[id] = nil
  M.send(protocol.encode.close(id))
end

local function next_request()
  local r = M.state.next_request
  M.state.next_request = (r + 1) % 4294967296
  if M.state.next_request == 0 then M.state.next_request = 1 end
  return r
end

--- Ask a question; `cb(answer|nil)` (nil on timeout / server gone).
--- `kind` is a `protocol.QUERY` value, `text` the query's text
--- (workspace-symbol search, rename's new name, format's indent unit).
function M.query(kind, id, line, character, text, timeout_ms, cb)
  if cb == nil then cb = timeout_ms; timeout_ms = nil end
  timeout_ms = timeout_ms or require('neowar.config').get().query_timeout_ms
  if not M.is_running() then
    if cb then cb(nil) end
    return
  end
  local request = next_request()
  local timer = vim.uv.new_timer()
  local entry = { cb = cb }
  entry.timer = timer
  M.state.pending[request] = entry
  timer:start(timeout_ms, 0, function()
    pcall(function() timer:close() end)
    vim.schedule(function()
      if M.state.pending[request] == entry then
        M.state.pending[request] = nil
        log_line(('query kind %d timed out after %d ms'):format(kind, timeout_ms))
        if cb then cb(nil) end
      end
    end)
  end)
  M.send(protocol.encode.query(request, kind, id, line, character, text or ''))
  return request
end

--- Ask until the server has loaded/project-analyzed what was sent
--- before (the `LOADED` pseudo-query, kind 255).
function M.loaded(cb)
  M.query(protocol.QUERY.LOADED, '', 0, 0, '', 120000, cb)
end

local function request_answer(frame_fn, timeout_ms, cb)
  -- frame_fn(request) -> frame; the answer kind differs per request,
  -- all of them resolve through `pending` by request id.
  if not M.is_running() then
    if cb then cb(nil, 'server not running') end
    return
  end
  local request = next_request()
  local timer = vim.uv.new_timer()
  local entry = {
    cb = function(msg)
      if cb then cb(msg) end
    end,
  }
  entry.timer = timer
  M.state.pending[request] = entry
  timer:start(timeout_ms or 60000, 0, function()
    pcall(function() timer:close() end)
    vim.schedule(function()
      if M.state.pending[request] == entry then
        M.state.pending[request] = nil
        if cb then cb(nil) end
      end
    end)
  end)
  M.send(frame_fn(request))
end

--- Object/binary-as-text conversion. `cb(error_string|nil, data)`;
--- error is '' converted... on success error is nil and data the bytes;
--- on failure error is the server's message.
function M.objects(op, name, data, cb)
  request_answer(function(req)
    return protocol.encode.objects(req, op, name, data)
  end, 60000, function(msg)
    if not msg then return cb('the language server did not answer', nil) end
    if msg.error and msg.error ~= '' then return cb(msg.error, nil) end
    cb(nil, msg.data)
  end)
end

--- A filesystem operation inside a map (`protocol.FS_OP`).
--- `cb(answer)` where answer.error is a wire code (1 notfound, 2 exists,
--- 3 not-a-dir, 4 is-a-dir, 5 no-permission, 6 other) or nil.
function M.fs(op, path, to, flags, data, cb)
  request_answer(function(req)
    return protocol.encode.fs(req, op, path, to or '', flags or 0, data or '')
  end, 60000, function(msg)
    if not msg then return cb(nil, 'the language server did not answer') end
    cb(msg, nil)
  end)
end

--- Decode a picture. `cb(error|nil, texture)` (texture table as decoded).
function M.texture(name, data, cb)
  request_answer(function(req)
    return protocol.encode.texture(req, name, data)
  end, 60000, function(msg)
    if not msg then return cb('the language server did not answer', nil) end
    if msg.error and msg.error ~= '' then return cb(msg.error, nil) end
    cb(nil, msg)
  end)
end

--- Write a picture as another format. `cb(error|nil, bytes)`.
function M.convert(name, to, quality, side, data, cb)
  request_answer(function(req)
    return protocol.encode.convert(req, name, to, quality, side, data)
  end, 60000, function(msg)
    if not msg then return cb('the language server did not answer', nil) end
    if msg.error and msg.error ~= '' then return cb(msg.error, nil) end
    cb(nil, msg.data)
  end)
end

--- A picture shown as an icon set. `cb(error|nil, json_string)`.
function M.icons(name, settings, data, cb)
  request_answer(function(req)
    return protocol.encode.icons(req, name, settings, data)
  end, 60000, function(msg)
    if not msg then return cb('the language server did not answer', nil) end
    cb(nil, msg.json)
  end)
end

function M.send_declarations(site, json)
  M.send(protocol.encode.declarations(site, json))
end

--- Answer `TilesLost` yes: keep the lost tiles' pathing in the
--- project's `tiles.bni` (`root` as asked). `cb(error|nil)`; empty on
--- success (the server answers with `Converted` and no data).
function M.keep_tiles(root, cb, timeout_ms)
  request_answer(function(req)
    return protocol.encode.keep_tiles(req, root)
  end, timeout_ms or 60000, function(msg)
    if not msg then return cb('the language server did not answer') end
    if msg.error and msg.error ~= '' then return cb(msg.error) end
    cb(nil)
  end)
end

--- Synchronous-flavoured helpers for BufReadCmd/BufWriteCmd and other
--- main-loop-only callers: run `fn(cb)`, wait for `cb` with
--- `vim.wait`. Returns all callback arguments.
function M.wait_for(fn, timeout_ms)
  local done, args = false, nil
  fn(function(...)
    args = { ... }
    done = true
  end)
  if done then return args end
  vim.wait(timeout_ms or 60000, function() return done end, 10, false)
  return args
end

return M
