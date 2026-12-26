-- Test Map logs: the last game's output, saved in the project's
-- `.wc3/test-map.log` (or the state folder when no project), parsed
-- into quickfix entries and opened by `:Wc3TestLog`.
--
-- Entries are `file:line(:col): message` diagnostics (a path inside the
-- project is resolved against the manifest's folders and `[code]
-- sources=`; outside paths such as the game's DLLs or wc3-run's Rust
-- source stay at their log line), plus every ERROR/WARN/panic line.

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local pick = require('neowar.pick')

local M = {}

function M.test_map_log(root)
  return util.join(root, '.wc3', 'test-map.log')
end

function M.run_log(folder)
  local m = folder and util.manifest_of(folder) or nil
  if m then return util.join(util.dirname(m), '.wc3', 'run.log') end
  return util.join(vim.fn.stdpath('state'), 'neowar', 'run.log')
end

local function state_file()
  return util.join(vim.fn.stdpath('state'), 'neowar', 'last-log.txt')
end

function M.record_last(path)
  if not path or path == '' then return end
  util.write_file(state_file(), path .. '\n')
end

function M.last_log()
  local p = util.read_file(state_file())
  if not p then return nil end
  p = p:gsub('%s+$', '')
  return p ~= '' and p or nil
end

--- Keep a timestamped copy of a log beside it in
--- `<dir>/<stem>-logs/<YYYYMMDD-HHMMSS>.log`; returns the path or nil.
function M.archive(path, text)
  if not path or path == '' then return nil end
  text = text or util.read_file(path)
  if not text or text == '' then return nil end
  local stem = util.basename(path):gsub('%.log$', '')
  local dir = util.join(util.dirname(path), stem .. '-logs')
  vim.fn.mkdir(dir, 'p')
  local stamp = os.date('%Y%m%d-%H%M%S')
  local dest = util.join(dir, stamp .. '.log')
  local n = 2
  while vim.uv.fs_stat(dest) do
    dest = util.join(dir, stamp .. '-' .. tostring(n) .. '.log')
    n = n + 1
  end
  local ok = util.write_file(dest, text)
  return ok and dest or nil
end

function M.write(path, text)
  local ok, err = util.write_file(path, text or '')
  if ok then
    M.record_last(path)
    M.archive(path, text or '')
  end
  return ok, err
end

--- The log path for the current project (if its log exists) or the last
--- log written; nil when there is none.
function M.default_path()
  local name = vim.api.nvim_buf_get_name(0)
  local m = name ~= '' and util.manifest_of(name) or util.manifest_of(vim.uv.cwd())
  if m then
    local p = M.test_map_log(util.dirname(m))
    if vim.uv.fs_stat(p) then return p end
  end
  return M.last_log()
end

local function strip_ansi(line)
  if not line:find('\27', 1, true) then return line end
  return (line:gsub('\27%[[%d;?]*[%a]', ''))
end

local function severity_of(line)
  local lower = line:lower()
  if line:find('ERROR', 1, true) or line:find('Error', 1, true)
    or lower:find('error:', 1, true) or line:find('panicked at', 1, true)
    or lower:find('panicked', 1, true) then
    return 'error'
  end
  if line:find('WARN', 1, true) or line:find('Warning', 1, true)
    or lower:find('warning:', 1, true) then
    return 'warn'
  end
  return nil
end

--- Split `message` at `file:line:col:`, `file:line:` or `file(line):`.
--- Returns path, line, col (or nil), message; nil when it isn't a
--- location.
local function location_of(text)
  local function valid(path)
    if not path or path == '' or path:match('^%s*$') then return false end
    if path:find('[%[%]]') then return false end
    if path:match('^%d+$') then return false end
    return true
  end
  local p, l, c, msg = text:match('^(.-):(%d+):(%d+):%s*(.*)$')
  if valid(p) then return p, tonumber(l), tonumber(c), msg or '' end
  p, l, msg = text:match('^(.-):(%d+):%s*(.*)$')
  if valid(p) then return p, tonumber(l), nil, msg or '' end
  p, l, msg = text:match('^(.-)%((%d+)%)%s*:?%s*(.*)$')
  if valid(p) then return p, tonumber(l), nil, msg or '' end
  return nil
end

local function source_dirs(root)
  local dirs = { root, util.join(root, 'src'), util.join(root, 'root') }
  local text = util.read_file(util.join(root, 'wc3.bni'))
  if text then
    for _, raw in ipairs(manifest.get(text, 'code', 'sources')) do
      local f = manifest.unvalue(raw)
      local cut = f:find('[*?%[]')
      if cut then
        local head = f:sub(1, cut - 1)
        f = head:match('^(.*)[/\\]') or '.'
      end
      f = f:gsub('[/\\]+$', '')
      if f ~= '' and f ~= '.' and not f:match('%.[%w]+$') then
        dirs[#dirs + 1] = (f:sub(1, 1) == '/' and f) or util.join(root, f)
      end
    end
  end
  local out, seen = {}, {}
  for _, d in ipairs(dirs) do
    local n = vim.fs.normalize(d)
    if not seen[n] then
      seen[n] = true
      out[#out + 1] = n
    end
  end
  return out
end

local function resolve_path(root, dirs, path)
  if not root then return nil end
  local norm = path:gsub('\\', '/')
  local candidates = {}
  if norm:sub(1, 1) == '/' or norm:match('^%a:/') then
    candidates[1] = norm
  else
    norm = norm:gsub('^%./', '')
    if norm:sub(1, 3) == '../' then return nil end
    for _, d in ipairs(dirs) do
      candidates[#candidates + 1] = util.join(d, norm)
    end
  end
  local inside = function(p)
    return p == root or p:sub(1, #root + 1) == root .. '/'
  end
  for _, c in ipairs(candidates) do
    local n = vim.fs.normalize(c)
    if inside(n) then
      local st = vim.uv.fs_stat(n)
      if st and st.type == 'file' then return n end
    end
  end
  return nil
end

--- Parse a game log into entries:
--- `{log_line, filename, lnum, col, text, kind, source, log_text}`.
function M.parse(text, opts)
  opts = opts or {}
  local log_path = opts.log_path or ''
  local root = opts.root and vim.fs.normalize(opts.root) or nil
  local dirs = root and source_dirs(root) or nil
  local entries = {}
  local line_no = 0
  for line in ((text or ''):gsub('\r\n', '\n') .. '\n'):gmatch('([^\n]*)\n') do
    line_no = line_no + 1
    local clean = strip_ansi(line)
    local sev = severity_of(clean)
    local rest = clean
    local prefix = ''
    local pre, body = clean:match('^(%[[^%]]*%]%s*)(.*)$')
    if pre then
      prefix, rest = pre, body
    end
    _ = prefix
    local p, lnum, col, msg = location_of(rest)
    if p then
      local resolved = resolve_path(root, dirs or {}, p)
      local kind = sev or 'error'
      if resolved then
        entries[#entries + 1] = {
          log_line = line_no,
          filename = resolved,
          lnum = lnum or 1,
          col = col or 1,
          text = msg ~= '' and msg or clean,
          kind = kind,
          source = true,
          log_text = clean,
        }
      else
        entries[#entries + 1] = {
          log_line = line_no,
          filename = log_path,
          lnum = line_no,
          col = 1,
          text = clean,
          kind = kind,
          source = false,
          log_text = clean,
        }
      end
    elseif sev then
      entries[#entries + 1] = {
        log_line = line_no,
        filename = log_path,
        lnum = line_no,
        col = 1,
        text = clean,
        kind = sev,
        source = false,
        log_text = clean,
      }
    end
  end
  return entries
end

local function counts(entries)
  local e, w = 0, 0
  for _, x in ipairs(entries) do
    if x.kind == 'error' then e = e + 1
    elseif x.kind == 'warn' then w = w + 1 end
  end
  return e, w
end
M.counts = counts

local function qf_items(entries)
  local out = {}
  for _, e in ipairs(entries) do
    out[#out + 1] = {
      filename = e.filename,
      lnum = e.lnum,
      col = e.col,
      text = e.text,
      type = e.kind == 'error' and 'E' or 'W',
    }
  end
  return out
end
M.qf_items = qf_items

--- Parse a log and fill quickfix with its entries. Returns entries and
--- error/warning counts.
function M.quickfix(text, opts)
  opts = opts or {}
  local entries = M.parse(text or '', opts)
  vim.fn.setqflist({}, 'r', {
    title = opts.title or 'WC3 Test Map',
    items = qf_items(entries),
  })
  local e, w = counts(entries)
  return entries, e, w
end

local function history_dir(path)
  local stem = util.basename(path):gsub('%.log$', '')
  return util.join(util.dirname(path), stem .. '-logs')
end

--- Open a picker over the latest log and its timestamped history.
function M.open_history(base, filter)
  filter = filter or 'all'
  local items = {}
  if base and util.read_file(base) then
    items[#items + 1] = { path = base, label = 'latest ' .. util.basename(base) }
  end
  if base then
    local dir = history_dir(base)
    local handle = vim.uv.fs_scandir(dir)
    if handle then
      local files = {}
      while true do
        local name, kind = vim.uv.fs_scandir_next(handle)
        if not name then break end
        if kind == 'file' or kind == nil then
          local full = util.join(dir, name)
          local st = vim.uv.fs_stat(full)
          if st and st.type == 'file' then
            files[#files + 1] = { path = full, mtime = st.mtime and st.mtime.sec or 0, name = name }
          end
        end
      end
      table.sort(files, function(a, b)
        if a.mtime ~= b.mtime then return a.mtime > b.mtime end
        return a.name > b.name
      end)
      for _, f in ipairs(files) do
        items[#items + 1] = { path = f.path, label = f.name }
      end
    end
  end
  if #items == 0 then
    return util.notify('WC3: no Test Map logs yet: run :Wc3TestMap first.', vim.log.levels.WARN)
  end
  pick.select(items, {
    prompt = 'WC3 Test Map log history',
    format_item = function(it) return it.label .. '  —  ' .. it.path end,
    preview = function(it)
      local text = util.read_file(it.path) or ''
      local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
      local total = #lines
      if total > 80 then
        local head = {}
        for i = 1, 80 do head[i] = lines[i] end
        head[#head + 1] = ('… (%d more lines)'):format(total - 80)
        lines = head
      end
      return lines
    end,
    preview_title = 'Log',
  }, function(it)
    if it then M.open_path(it.path, filter) end
  end)
end

local function matches_filter(entry, filter)
  if filter == 'errors' then return entry.kind == 'error' end
  if filter == 'warnings' then return entry.kind == 'warn' end
  return true
end

--- Open `path` (or the default last Test Map log) in a split, with
--- `filter` = 'all'|'errors'|'warnings'; fill the quickfix list with
--- source diagnostics; `<CR>` on a line with a source jumps there.
function M.open_path(path, filter)
  filter = filter or 'all'
  path = path or M.default_path()
  if not path or path == '' then
    return util.notify('WC3: no Test Map log yet: run :Wc3TestMap first.', vim.log.levels.WARN)
  end
  local text, err = util.read_file(path)
  if not text then
    return util.error('WC3: ' .. tostring(err or ('cannot read ' .. path)))
  end
  local name = vim.api.nvim_buf_get_name(0)
  local m = util.manifest_of(path)
  if not m and name ~= '' then m = util.manifest_of(name) end
  if not m then m = util.manifest_of(vim.uv.cwd()) end
  local root = m and util.dirname(m) or nil
  local entries = M.parse(text, { root = root, log_path = path })
  local ecount, wcount = counts(entries)
  local raw_lines = {}
  for line in (text:gsub('\r\n', '\n') .. '\n'):gmatch('([^\n]*)\n') do
    raw_lines[#raw_lines + 1] = line
  end
  if raw_lines[#raw_lines] == '' then raw_lines[#raw_lines] = nil end

  local by_log = {}
  for _, e in ipairs(entries) do
    if matches_filter(e, filter) then
      by_log[e.log_line] = by_log[e.log_line] or e
    end
  end
  local display, entries_by_line = {}, {}
  if filter == 'all' then
    for i, l in ipairs(raw_lines) do
      display[i] = l
      local e = by_log[i]
      if e and e.source then entries_by_line[i] = e end
    end
  else
    local nums = {}
    for n in pairs(by_log) do nums[#nums + 1] = n end
    table.sort(nums)
    for _, n in ipairs(nums) do
      local idx = #display + 1
      display[idx] = raw_lines[n] or ''
      local e = by_log[n]
      if e and e.source then entries_by_line[idx] = e end
    end
    if #display == 0 then
      display = { filter == 'errors' and '(no errors in the log)' or '(no warnings in the log)' }
    end
  end

  local visible = {}
  for _, e in ipairs(entries) do
    if matches_filter(e, filter) then visible[#visible + 1] = e end
  end
  local title = 'WC3: Test Map log' .. (filter ~= 'all' and (' (' .. filter .. ')') or '')
  vim.fn.setqflist({}, 'r', { title = title, items = qf_items(visible) })

  local uri = 'wc3log://' .. path .. (filter ~= 'all' and ('?' .. filter) or '')
  local buf = util.scratch(uri, table.concat(display, '\n'), 'wclog', true)
  vim.bo[buf].buftype = 'nofile'
  vim.wo.wrap = false
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    vim.cmd('split')
    vim.api.nvim_win_set_buf(0, buf)
    win = vim.api.nvim_get_current_win()
  else
    vim.api.nvim_set_current_win(win)
  end
  vim.keymap.set('n', '<CR>', function()
    local l = vim.api.nvim_win_get_cursor(0)[1]
    local e = entries_by_line[l]
    if not e then
      util.info('WC3: this line has no source location.')
      return
    end
    vim.cmd('edit ' .. vim.fn.fnameescape(e.filename))
    pcall(vim.api.nvim_win_set_cursor, 0, { e.lnum, math.max((e.col or 1) - 1, 0) })
  end, { buffer = buf, silent = true, nowait = true, desc = 'jump to source' })

  util.info(('%s: %s — %d error(s), %d warning(s)')
    :format(title, path, ecount, wcount))
  return buf, { path = path, filter = filter, entries = entries, root = root, win = win }
end

--- `:Wc3TestLog [errors|warnings|all] [history] [path]`.
function M.open(args)
  local filter, path, history = 'all', nil, false
  if type(args) == 'string' then args = { args } end
  for _, a in ipairs(args or {}) do
    a = a:match('^%s*(.-)%s*$')
    if a == 'errors' or a == 'warnings' or a == 'all' then
      filter = a
    elseif a == 'history' then
      history = true
    elseif a ~= '' then
      path = vim.fn.expand(a)
      if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
        path = util.join(vim.uv.cwd(), path)
      end
    end
  end
  if history then
    local base = path
    if not base then
      local name = vim.api.nvim_buf_get_name(0)
      local m = name ~= '' and util.manifest_of(name) or nil
      if not m then m = util.manifest_of(vim.uv.cwd()) end
      if m then base = M.test_map_log(util.dirname(m)) else base = M.last_log() end
    end
    return M.open_history(base, filter)
  end
  return M.open_path(path, filter)
end

return M
