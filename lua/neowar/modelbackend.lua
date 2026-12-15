-- The model viewer's backend process (`wc3 model`), for the storage
-- explorer only: list the game's files and read one (`editor/src/viewer.rs`,
-- kinds LIST 11 / READ 13; a model's MDL text with the `mdl` flag).
--
-- Framing is the shared one (`u32 len | u8 kind | body`); a body is a
-- sequence of length-prefixed byte strings. One process, requests
-- answered by their string id. Needs the full `wc3` CLI binary (a lone
-- `wc3-server` has no `model` mode).

local protocol = require('neowar.protocol')
local util = require('neowar.util')

local M = {}

local LIST, LISTED = 11, 12
local READ, READ_ANSWER = 13, 14

M.state = {
  proc = nil,
  stdin = nil,
  buf = '',
  pending = {}, -- id string -> {cb, timer}
  seq = 0,
  log = {},
}

local function next_id()
  M.state.seq = M.state.seq + 1
  return tostring(M.state.seq)
end

local function parts_of(body)
  local r = protocol.reader(body)
  local out = {}
  while r.at <= #body do
    local ok, s = pcall(function() return r:string() end)
    if not ok then break end
    out[#out + 1] = s
  end
  return out
end

local function frame(kind, parts)
  local w = protocol.writer()
  for _, p in ipairs(parts) do w:string(p) end
  return w:frame(kind)
end

local function fail_all(reason)
  for id, entry in pairs(M.state.pending) do
    M.state.pending[id] = nil
    if entry.timer then
      pcall(function() entry.timer:stop() end)
      pcall(function() entry.timer:close() end)
    end
    entry.cb(nil, reason)
  end
end

local function dispatch(kind, body)
  local parts = parts_of(body)
  local id = parts[1]
  if not id then return end
  local entry = M.state.pending[id]
  if not entry then return end
  M.state.pending[id] = nil
  if entry.timer then
    pcall(function() entry.timer:stop() end)
    pcall(function() entry.timer:close() end)
  end
  entry.cb(parts)
end

local function on_stdout(_, chunk)
  if not chunk then return end
  local buf = M.state.buf .. chunk
  while #buf >= 5 do
    local len = protocol.frame_body_length(buf, 1)
    if #buf < 5 + len then break end
    local kind = buf:byte(5)
    local body = buf:sub(6, 5 + len)
    buf = buf:sub(6 + len)
    vim.schedule(function() dispatch(kind, body) end)
  end
  M.state.buf = buf
end

function M.ensure()
  if M.state.proc then return true end
  local server = require('neowar.server')
  local cli, reason = server.find_cli()
  if not cli then return nil, reason end
  local stdin = vim.uv.new_pipe(false)
  local stdout = vim.uv.new_pipe(false)
  local stderr = vim.uv.new_pipe(false)
  local proc = vim.uv.spawn(cli, {
    args = { 'model' },
    stdio = { stdin, stdout, stderr },
    cwd = vim.uv.cwd(),
  }, function(code)
    vim.schedule(function()
      if M.state.proc == proc then
        M.state.proc = nil
        M.state.stdin = nil
        fail_all(('wc3 model ended (code %s)'):format(code or '?'))
      end
    end)
  end)
  if not proc then
    stdin:close(); stdout:close(); stderr:close()
    return nil, 'cannot start ' .. cli .. ' model'
  end
  M.state.proc, M.state.stdin = proc, stdin
  M.state.buf = ''
  stdout:read_start(on_stdout)
  stderr:read_start(function(_, chunk)
    if chunk then
      for line in (chunk .. '\n'):gmatch('([^\n]*)\n') do
        if line ~= '' then M.state.log[#M.state.log + 1] = line end
      end
    end
  end)
  return true
end

function M.stop()
  if M.state.stdin then pcall(function() M.state.stdin:close() end) end
  if M.state.proc then
    local proc = M.state.proc
    M.state.proc = nil
    pcall(function() proc:close() end)
  end
  fail_all('stopped')
end

local function request(kind, parts, cb)
  local ok, reason = M.ensure()
  if not ok then return cb(nil, reason) end
  local id = next_id()
  local all = { id }
  for _, p in ipairs(parts) do all[#all + 1] = p end
  local timer = vim.uv.new_timer()
  M.state.pending[id] = { cb = cb, timer = timer }
  timer:start(120000, 0, function()
    pcall(function() timer:close() end)
    vim.schedule(function()
      local entry = M.state.pending[id]
      if entry then
        M.state.pending[id] = nil
        entry.cb(nil, 'wc3 model did not answer')
      end
    end)
  end)
  M.state.stdin:write(frame(kind, all))
end

--- Every file name of the project's game (backslash-separated).
--- `cb(names|nil, error)`.
function M.list(manifest_path, graphics, cb)
  request(LIST, { manifest_path, graphics or '' }, function(parts, err)
    if not parts then return cb(nil, err) end
    local joined = parts[2] or ''
    local names = {}
    if joined ~= '' then
      for name in joined:gmatch('[^\n]+') do names[#names + 1] = name end
    end
    cb(names, nil)
  end)
end

--- One game file's bytes (a model's MDL text when `as_mdl`).
--- `cb(bytes|nil, error)`.
function M.read(manifest_path, graphics, name, as_mdl, cb)
  request(READ, { manifest_path, graphics or '', name, as_mdl and 'mdl' or '' }, function(parts, err)
    if not parts then return cb(nil, err) end
    if parts[2] ~= '1' then return cb(nil, parts[3] or 'not read') end
    cb(parts[3] or '', nil)
  end)
end

return M
