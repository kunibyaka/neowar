-- Small shared helpers: logging, floating windows, scratch buffers,
-- URI <-> id conversions (mirroring `extension.js`: `idOf`/`uriOf`).

local M = {}

local function cfg()
  return require('neowar.config').get()
end

function M.notify(msg, level)
  level = level or cfg().log_level
  if level == nil then level = vim.log.levels.WARN end
  -- Notifications from autocmds (BufReadCmd) must never abort the
  -- command that triggered them, so fail soft and retry scheduled.
  local ok = pcall(vim.notify, msg, level, { title = 'neowar' })
  if not ok then
    vim.schedule(function() pcall(vim.notify, msg, level, { title = 'neowar' }) end)
  end
end

function M.error(msg)
  M.notify(msg, vim.log.levels.ERROR)
end

function M.info(msg)
  M.notify(msg, vim.log.levels.INFO)
end

--- Magic-free glob-ish suffix test (Lua patterns, case-insensitive ext).
function M.has_ext(path, ext)
  return path:sub(-(#ext + 1)):lower() == ('.' .. ext:lower())
end

function M.ext_of(path)
  local e = path:match('%.([^%.%/%\\]+)$')
  return e and e:lower() or ''
end

function M.basename(path)
  return (path:gsub('[\\/]+$', ''):match('[^\\/]*$'))
end

function M.dirname(path)
  local d = path:match('^(.*)[\\/][^\\/]*$')
  return d and d ~= '' and d or '/'
end

--- Join with `/` (paths in this plugin are POSIX on every platform the
--- server's protocol cares about; Windows paths pass through untouched
--- where a real filesystem call needs them).
function M.join(...)
  local parts = {}
  for _, p in ipairs({ ... }) do
    if p and p ~= '' then parts[#parts + 1] = p end
  end
  local out = table.concat(parts, '/')
  return (out:gsub('([^:/])//+', '%1/'))
end

--- Is `dir` a Warcraft III game folder (1.26a archives or Reforged)?
--- Mirrors `isGame` in `project-new.js`.
function M.is_game_dir(dir)
  if not dir or dir == '' then return false end
  local names = {}
  local ok, fs = pcall(vim.uv.fs_scandir, dir)
  if not ok or not fs then return false end
  while true do
    local name = vim.uv.fs_scandir_next(fs)
    if not name then break end
    names[name:lower()] = true
  end
  return names['war3.mpq'] or names['war3x.mpq'] or names['war3patch.mpq']
    or names['.build.info'] or names['war3.exe'] or names['game.dll']
end

--- The nearest `wc3.bni` in `start` (a file or folder) or above it.
function M.manifest_of(start)
  local dir = start
  local stat = vim.uv.fs_stat(dir)
  if not (stat and stat.type == 'directory') then
    dir = M.dirname(dir)
  end
  while dir and dir ~= '' do
    local candidate = M.join(dir, 'wc3.bni')
    if vim.uv.fs_stat(candidate) then return candidate end
    local parent = M.dirname(dir)
    if parent == dir then break end
    dir = parent
  end
  return nil
end

--- Archives a path can lead into: maps and the game's `.mpq`s.
local MAP_NAME = vim.regex('\\.(w3[xm]|mpq)$')

--- The map (or game `.mpq`) a path inside one is in: the nearest folder
--- above it named like an archive that's a file on disk. Nil if none.
function M.map_of(file)
  local dir = M.dirname(file)
  while dir ~= M.dirname(dir) do
    if MAP_NAME:match_str(dir) then
      local st = vim.uv.fs_stat(dir)
      if st and st.type == 'file' then return dir end
    end
    dir = M.dirname(dir)
  end
  return nil
end

function M.in_map(file)
  return M.map_of(file) ~= nil
end

--- A protocol document id for a buffer name (URI):
--- - `file:///abs/x.j`            -> `/abs/x.j`
--- - `wc3map:///abs/m.w3x/inner`  -> `/abs/m.w3x/inner` (a path in a map)
--- - `wc3obj:///abs/f.w3a`        -> `wc3obj:///abs/f.w3a` (the text form)
--- - anything else                -> the URI itself
--- The path the server finds the project through (`file` on Open):
--- the real path for file/wc3map/wc3obj, '' otherwise.
function M.id_and_path(uri)
  if uri:sub(1, 7) == 'file://' then
    local path = vim.uri_to_fname(uri)
    return path, path
  elseif not uri:find('://', 1, true) then
    -- A plain buffer name (Neovim names file buffers by path, not URI).
    return uri, uri
  elseif uri:sub(1, 9) == 'wc3map://' then
    local path = uri:sub(10) -- strip 'wc3map://', leaving '/abs/...'
    if path:sub(1, 2) == '//' then path = path:sub(2) end
    return path, path
  elseif uri:sub(1, 9) == 'wc3obj://' then
    local path = uri:sub(10)
    if path:sub(1, 2) == '//' then path = path:sub(2) end
    return uri, path
  elseif uri:sub(1, 9) == 'wc3hub://' then
    local path = uri:sub(10)
    if path:sub(1, 2) == '//' then path = path:sub(2) end
    if path == '-' then path = '' end
    return uri, path
  elseif uri:sub(1, 14) == 'wc3settings://' then
    local path = uri:sub(15)
    if path:sub(1, 2) == '//' then path = path:sub(2) end
    return uri, path
  end
  return uri, ''
end

--- The URI for a protocol id (reverse of `id_of`).
function M.uri_of(id)
  if id:sub(1, 9) == 'wc3obj://' or id:sub(1, 9) == 'wc3game://'
    or id:sub(1, 7) == 'wc3map://' then
    return id
  end
  if id:sub(1, 1) ~= '/' and not id:match('^%a:\\') and not id:match('^%a:/') then
    return id -- an untitled-style URI, never an absolute path
  end
  if M.in_map(id) then
    return 'wc3map://' .. id
  end
  return vim.uri_from_fname(id)
end

--- A buffer whose name is exactly `name`, or -1.
function M.find_buf_name(name)
  if not name or name == '' then return -1 end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b) == name then
      return b
    end
  end
  return -1
end

--- The loaded buffer for a real file path: its plain path or the
--- binary-as-text / map-member URI. Exact names only (unlike
--- `vim.fn.bufnr(path)`, which also matches UI URIs containing the
--- path such as `wc3hub://<manifest>`).
function M.buf_for_file(path)
  if not path or path == '' then return -1 end
  if path:find('://', 1, true) then return M.find_buf_name(path) end
  for _, want in ipairs({ path, 'wc3obj://' .. path, 'wc3map://' .. path }) do
    local b = M.find_buf_name(want)
    if b ~= -1 then return b end
  end
  return -1
end

--- A scratch (side) buffer showing `text`, named `name`, filetype `ft`.
--- Read-only when `readonly`. Returns the buffer number.
function M.scratch(name, text, ft, readonly)
  local buf = vim.fn.bufnr(name)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, name)
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true }))
  if ft then vim.bo[buf].filetype = ft end
  vim.bo[buf].modifiable = not readonly
  vim.bo[buf].readonly = readonly and true or false
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  return buf
end

--- Show `lines` in a floating window; returns the window id.
function M.float(lines, opts)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  if opts.filetype then vim.bo[buf].filetype = opts.filetype end
  local width = opts.width or 0
  if width == 0 then
    width = 0
    for _, l in ipairs(lines) do width = math.max(width, #l) end
    width = math.min(math.max(width + 2, 20), math.floor(vim.o.columns * 0.9))
  end
  local height = math.min(#lines, math.floor(vim.o.lines * 0.8))
  local win = vim.api.nvim_open_win(buf, opts.enter or false, {
    relative = 'editor',
    width = width,
    height = math.max(height, 1),
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    border = opts.border or 'rounded',
    title = opts.title,
    title_pos = 'left',
  })
  vim.keymap.set('n', 'q', function()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end, { buffer = buf, nowait = true, silent = true })
  return win, buf
end

--- Read a whole file as bytes. Nil + error message on failure.
function M.read_file(path)
  local f = io.open(path, 'rb')
  if not f then return nil, 'cannot open ' .. path end
  local data = f:read('*a')
  f:close()
  return data
end

--- Write bytes to a file (creating parent folders). True, or nil+error.
function M.write_file(path, data)
  local dir = M.dirname(path)
  vim.fn.mkdir(dir, 'p')
  local f = io.open(path, 'wb')
  if not f then return nil, 'cannot write ' .. path end
  f:write(data)
  f:close()
  return true
end

--- Debounce helper: returns a function that runs `fn` once, `ms` after
--- the last call (any arguments are dropped; capture via closure).
function M.debounce(ms, fn)
  local timer = vim.uv.new_timer()
  return function()
    timer:stop()
    timer:start(ms, 0, function()
      vim.schedule(fn)
    end)
  end
end

--- Apply range edits `{{l, c, el, ec, text}, ...}` (0-based lines,
--- UTF-16 columns, as the server sends them) to a lines array,
--- descending. Returns the new lines (pure).
function M.apply_range_edits(lines, edits)
  local sorted = vim.deepcopy(edits)
  table.sort(sorted, function(a, b)
    if a[1] ~= b[1] then return a[1] > b[1] end
    return a[2] > b[2]
  end)
  local out = vim.deepcopy(lines)
  for _, e in ipairs(sorted) do
    local sl, sc, el, ec, text = e[1], e[2], e[3], e[4], e[5]
    if sl == el then
      local line = out[sl + 1] or ''
      local bs = vim.str_byteindex(line, 'utf-16', sc, false)
      local be = vim.str_byteindex(line, 'utf-16', ec, false)
      out[sl + 1] = line:sub(1, bs) .. text .. line:sub(be + 1)
    else
      local first = (out[sl + 1] or ''):sub(1, vim.str_byteindex(out[sl + 1] or '', 'utf-16', sc, false))
      local last = (out[el + 1] or ''):sub(vim.str_byteindex(out[el + 1] or '', 'utf-16', ec, false) + 1)
      local repl = vim.split(text, '\n', { plain = true })
      repl[1] = first .. repl[1]
      repl[#repl] = repl[#repl] .. last
      local nl = {}
      for i = 1, sl do nl[#nl + 1] = out[i] end
      for _, l in ipairs(repl) do nl[#nl + 1] = l end
      for i = el + 2, #out do nl[#nl + 1] = out[i] end
      out = nl
    end
  end
  return out
end

--- Apply range edits to a buffer's lines.
function M.apply_edits_to_buffer(buf, edits)
  if not edits or #edits == 0 then return end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, M.apply_range_edits(lines, edits))
end

--- A terminal in a floating window, `cmd` run by `termopen`.
--- Returns `{job, buf, win, close(), stopped}`. When the job exits with
--- 0 (or was stopped) the window closes; a failure keeps it open with
--- its log, `Y` copies the log, `q` closes it. `opts`: {cwd, title,
--- log_path (written on exit), on_log(path, lines), on_exit(code, rec),
--- on_fail(code, rec), on_close(rec)}.
function M.terminal_window(cmd, opts)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor', width = math.floor(vim.o.columns * 0.9),
    height = math.floor(vim.o.lines * 0.8),
    row = math.floor(vim.o.lines * 0.1), col = math.floor(vim.o.columns * 0.05),
    border = 'rounded', title = opts.title or 'Terminal', title_pos = 'left',
  })
  local rec = { buf = buf, win = win, stopped = false }
  local function save_log()
    if rec.log_saved or not opts.log_path then return end
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local n = #all
    while n > 0 and all[n]:match('^%s*$') do n = n - 1 end
    local lines = {}
    for i = 1, n do lines[i] = all[i] end
    rec.log_saved = true
    local ok = M.write_file(opts.log_path, table.concat(lines, '\n') .. (#lines > 0 and '\n' or ''))
    if ok then
      rec.log_lines = lines
      if opts.on_log then pcall(opts.on_log, opts.log_path, lines) end
    end
  end
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    if opts.on_close then pcall(opts.on_close, rec) end
  end
  rec.close = close
  rec.job = vim.fn.termopen(cmd, {
    cwd = opts.cwd,
    on_exit = function(_, code)
      vim.schedule(function()
        -- A terminal left in Terminal-Job mode after its job ended wipes
        -- itself on the next key; leave it in Terminal-Normal mode.
        if vim.api.nvim_win_is_valid(win)
          and vim.api.nvim_get_current_win() == win then
          pcall(vim.cmd, 'stopinsert')
        end
        save_log()
        if opts.on_exit then pcall(opts.on_exit, code or -1, rec) end
        if rec.stopped then
          close()
          return
        end
        if not vim.api.nvim_win_is_valid(win) then
          if vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
          end
          if opts.on_close then pcall(opts.on_close, rec) end
          return
        end
        if code == 0 then
          close()
          return
        end
        rec.failed = true
        if opts.on_fail then pcall(opts.on_fail, code or -1, rec) end
        -- Keep the log readable: normal mode already works in a dead
        -- terminal; Y copies the whole log, q closes the window.
        pcall(vim.keymap.set, 'n', 'q', close, {
          buffer = buf, silent = true, nowait = true, desc = 'close log',
        })
        pcall(vim.keymap.set, 'n', 'Y', function()
          local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
          while #lines > 0 and lines[#lines]:match('^%s*$') do lines[#lines] = nil end
          local text = table.concat(lines, '\n')
          if vim.fn.has('clipboard') == 1 then vim.fn.setreg('+', text) end
          M.info('WC3: log copied (' .. #text .. ' bytes)')
        end, { buffer = buf, silent = true, nowait = true, desc = 'copy log' })
        local w = vim.fn.bufwinid(buf)
        if w ~= -1 then
          pcall(vim.api.nvim_set_current_win, w)
        end
        local n = vim.api.nvim_buf_line_count(buf)
        if n > 0 then
          pcall(vim.api.nvim_win_set_cursor, win, { n, 0 })
        end
      end)
    end,
  })
  -- Terminal-Job mode: follow output as it comes in (otherwise the
  -- cursor sits on the first line and the log runs off below).
  if opts.insert ~= false then
    pcall(vim.cmd, 'startinsert')
  end
  return rec
end

--- JSON value (as `vim.json.decode` gives it: nulls are `vim.NIL`) laid
--- out with two spaces a level. `nil` is null. Returns lines.
function M.pretty_json(value)
  local out = {}
  local function emit(v, level)
    local pad = string.rep('  ', level)
    if v == nil or v == vim.NIL then
      out[#out + 1] = 'null'
    elseif type(v) == 'string' then
      out[#out + 1] = vim.json.encode(v)
    elseif type(v) == 'number' or type(v) == 'boolean' then
      out[#out + 1] = tostring(v)
    elseif type(v) == 'table' then
      local n = #v
      if n > 0 then
        out[#out + 1] = '['
        for i = 1, n do
          if i > 1 then out[#out + 1] = ',' end
          out[#out + 1] = '\n' .. pad .. '  '
          emit(v[i], level + 1)
        end
        out[#out + 1] = '\n' .. pad .. ']'
      else
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        if #keys == 0 then
          out[#out + 1] = '{}'
          return
        end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        out[#out + 1] = '{'
        for i, k in ipairs(keys) do
          if i > 1 then out[#out + 1] = ',' end
          out[#out + 1] = '\n' .. pad .. '  ' .. vim.json.encode(tostring(k)) .. ': '
          emit(v[k], level + 1)
        end
        out[#out + 1] = '\n' .. pad .. '}'
      end
    else
      out[#out + 1] = vim.json.encode(tostring(v))
    end
  end
  emit(value, 0)
  return vim.split(table.concat(out), '\n', { plain = true })
end

--- Apply range edits to a file on disk (no buffer). True, or nil+error.
function M.apply_edits_to_file(path, edits)
  if not edits or #edits == 0 then return true end
  local text, err = M.read_file(path)
  if not text then return nil, err end
  local trailing = text:sub(-1) == '\n'
  local lines = vim.split(text, '\n', { plain = true })
  if trailing and lines[#lines] == '' then lines[#lines] = nil end
  local new = M.apply_range_edits(lines, edits)
  return M.write_file(path, table.concat(new, '\n') .. (trailing and '\n' or ''))
end

return M
