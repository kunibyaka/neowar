-- The game's declarations from warraft.org: descriptions, `@pure` and
-- post links for the game's natives, which hover shows. A port of
-- `extension/declarations.js`.
--
--   - The server says which names it looked up and hasn't (`Wanted`,
--     kind 137, each once): those kept are given at the start already;
--     the rest are asked for together (POST /api/declarations/lookup,
--     500 names a request), kept, and sent back. A name no post says
--     is kept as none: not asked again.
--   - A hover that wanted one waits for it (3 s at most) and asks again.
--   - In the background, at the start and each hour: check the site's
--     version; when it changed, re-ask the kept names whose `rev`
--     moved.
--   - Kept in `stdpath('state')/neowar/declarations.json`, so
--     `wc3 mcp` finds it too (extenion: `WC3_DECLARATIONS`).

local M = {}

local BATCH = 500
local HOUR_MS = 60 * 60 * 1000

M.state = {
  site = nil,
  file = nil,
  kept = nil, -- {site, version, names={name->row|nil}}
  queue = {}, -- set of wanted names awaiting a fetch
  queue_set = {},
  timer = nil,
  fetching = false,
  waiters = {}, -- callbacks run when the current fetch finishes
  started = false,
  hourly = nil,
}

local function site()
  local cfg = require('neowar.config').get()
  local url = cfg.warraft_url
  if url == false or url == nil or url == '' then return nil end
  return (url:gsub('/+$', ''))
end

local function cache_file()
  local dir = vim.fn.stdpath('state') .. '/neowar'
  return dir .. '/declarations.json'
end
M.cache_file = cache_file

local function load()
  local st = M.state
  st.site = site()
  st.file = cache_file()
  st.kept = { site = st.site, version = -1, names = {} }
  if not st.site then return end
  local f = io.open(st.file, 'r')
  if not f then return end
  local text = f:read('*a') or ''
  f:close()
  local ok, decoded = pcall(vim.json.decode, text)
  if ok and type(decoded) == 'table' and decoded.site == st.site
    and type(decoded.names) == 'table' then
    st.kept = decoded
  end
end

local save_timer = nil
local function save()
  local st = M.state
  if save_timer then pcall(function() save_timer:stop() end) end
  save_timer = vim.uv.new_timer()
  local t = save_timer
  t:start(1000, 0, function()
    pcall(function() t:close() end)
    vim.schedule(function()
      local dir = vim.fn.stdpath('state') .. '/neowar'
      vim.fn.mkdir(dir, 'p')
      local tmp = st.file .. '.tmp'
      local f = io.open(tmp, 'w')
      if not f then return end
      local ok, text = pcall(vim.json.encode, st.kept)
      if ok then f:write(text) end
      f:close()
      pcall(os.rename, tmp, st.file)
    end)
  end)
end

local function give(rows)
  if #rows == 0 then return end
  local server = require('neowar.server')
  local ok, json = pcall(vim.json.encode, rows)
  if ok then server.send_declarations(M.state.site, json) end
end

--- HTTP via curl (always present where this is useful, no plugin
--- dependency). `cb(error|nil, decoded_json)`.
local function http_json(method, url, body, cb)
  local args = {
    'curl', '-sS', '--max-time', '30',
    '-H', 'User-Agent: neowar (wc3-rs)',
    '-X', method,
  }
  if body ~= nil then
    args[#args + 1] = '-H'
    args[#args + 1] = 'Content-Type: application/json'
    args[#args + 1] = '--data-binary'
    args[#args + 1] = '@-'
  end
  args[#args + 1] = url
  local sys = vim.system(args, {
    stdin = body,
    text = false,
  }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        return cb(('curl failed (%s): %s'):format(out.code, (out.stderr or ''):gsub('%s+$', '')))
      end
      local text = out.stdout or ''
      local ok, decoded = pcall(vim.json.decode, text)
      if not ok then return cb('bad JSON from ' .. url) end
      cb(nil, decoded)
    end)
  end)
  return sys
end

local function finish_fetch()
  local st = M.state
  st.fetching = false
  local waiters = st.waiters
  st.waiters = {}
  for _, w in ipairs(waiters) do w() end
  if next(st.queue_set) then M.flush() end
end

local function fetch_names(names, done)
  local st = M.state
  local rows_all = {}
  local i = 1
  local function batch()
    if i > #names then return done(nil, rows_all) end
    local chunk = {}
    for j = i, math.min(i + BATCH - 1, #names) do chunk[#chunk + 1] = names[j] end
    i = i + #chunk
    local body = vim.json.encode({ names = chunk, text = true })
    http_json('POST', st.site .. '/api/declarations/lookup', body, function(err, rows)
      if err then return done(err) end
      for _, r in ipairs(rows or {}) do rows_all[#rows_all + 1] = r end
      batch()
    end)
  end
  batch()
end

local function keep_rows(names, rows)
  local st = M.state
  local found = {}
  for _, r in ipairs(rows) do
    st.kept.names[r.name] = r
    found[r.name] = true
  end
  local gone = {}
  for _, name in ipairs(names) do
    if not found[name] then
      if st.kept.names[name] then
        gone[#gone + 1] = { name = name, declaration = nil }
      end
      st.kept.names[name] = vim.NIL -- kept as none: not asked again
    end
  end
  save()
  local send_rows = {}
  for _, r in ipairs(rows) do send_rows[#send_rows + 1] = r end
  for _, g in ipairs(gone) do send_rows[#send_rows + 1] = g end
  give(send_rows)
end

function M.flush()
  local st = M.state
  if st.timer then
    pcall(function() st.timer:stop() end); pcall(function() st.timer:close() end); st.timer = nil
  end
  if st.fetching then return end
  local names = {}
  for name in pairs(st.queue_set) do names[#names + 1] = name end
  st.queue_set = {}
  if #names == 0 then return end
  st.fetching = true
  fetch_names(names, function(err, rows)
    if err then
      require('neowar.util').notify(
        ("the game's declarations couldn't be asked for at %s (%s)"):format(st.site, err),
        vim.log.levels.WARN)
    else
      keep_rows(names, rows)
    end
    finish_fetch()
  end)
end

--- The server's `Wanted` names.
function M.wanted(names)
  local st = M.state
  if not st.site then return end
  local added = false
  for _, name in ipairs(names) do
    if st.kept.names[name] == nil and not st.queue_set[name] then
      st.queue_set[name] = true
      added = true
    end
  end
  if added and not st.timer then
    st.timer = vim.uv.new_timer()
    local t = st.timer
    t:start(50, 0, function()
      pcall(function() t:close() end)
      vim.schedule(M.flush)
    end)
  end
end

--- Is a fetch running (or queued)? Hover waits for it (3 s at most).
function M.busy()
  local st = M.state
  return st.fetching or st.timer ~= nil or next(st.queue_set) ~= nil
end

--- Run `cb` once the current fetch (if any) finishes; flushes a
--- queued one first, as the extension's `busy()` does.
function M.when_idle(cb)
  local st = M.state
  if st.timer then M.flush() end
  if not st.fetching then return cb() end
  st.waiters[#st.waiters + 1] = cb
end

--- Check the site's version; re-ask what changed. `cb(changed|error)`.
function M.check(force, cb)
  local st = M.state
  if not st.site then
    if cb then cb('no site configured (neowar.warraft_url)') end
    return
  end
  http_json('GET', st.site .. '/api/declarations/version', nil, function(err, decoded)
    if err then
      if cb then return cb(err) end
      return
    end
    local version = decoded and decoded.version
    if not force and version == st.kept.version then
      if cb then cb(0) end
      return
    end
    local names = {}
    for name in pairs(st.kept.names) do names[#names + 1] = name end
    -- revs first (no text), then fetch the changed ones with text.
    local revs = {}
    local i = 1
    local function lookup_revs(done)
      if i > #names then return done() end
      local chunk = {}
      for j = i, math.min(i + BATCH - 1, #names) do chunk[#chunk + 1] = names[j] end
      i = i + #chunk
      local body = vim.json.encode({ names = chunk, text = false })
      http_json('POST', st.site .. '/api/declarations/lookup', body, function(e2, rows)
        if e2 then return done(e2) end
        for _, r in ipairs(rows or {}) do revs[r.name] = r.rev end
        lookup_revs(done)
      end)
    end
    lookup_revs(function(e2)
      if e2 then
        if cb then return cb(e2) end
        return
      end
      local changed = {}
      for _, name in ipairs(names) do
        local kept = st.kept.names[name]
        if kept ~= vim.NIL and kept ~= nil then
          if revs[name] ~= kept.rev then changed[#changed + 1] = name end
        elseif revs[name] ~= nil then
          changed[#changed + 1] = name
        end
      end
      local function done()
        st.kept.version = version
        save()
        if cb then cb(#changed) end
      end
      if #changed == 0 then return done() end
      st.fetching = true
      fetch_names(changed, function(e3, rows)
        if not e3 then keep_rows(changed, rows) end
        st.fetching = false
        done()
      end)
    end)
  end)
end

--- Start: load kept rows, give them to the server, check the version
--- now and hourly. Called once the server is started.
function M.start()
  local st = M.state
  if st.started then return end
  st.started = true
  load()
  if not st.site then return end
  local rows = {}
  for _, row in pairs(st.kept.names) do
    if row ~= vim.NIL and row ~= nil then rows[#rows + 1] = row end
  end
  give(rows)
  M.check(false, nil)
  st.hourly = vim.uv.new_timer()
  st.hourly:start(HOUR_MS, HOUR_MS, function()
    vim.schedule(function() M.check(false, nil) end)
  end)
end

return M
