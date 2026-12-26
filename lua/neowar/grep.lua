-- Project text search (`:Wc3Grep [options] [query]`): scans the
-- project's text files (code, `.trg`, `.wts`, `.bni`, map root text
-- files; skips hidden dirs, build/, .wc3/, ujapi/) and text members of
-- map-root archives (`.w3x`/`.w3m`: `war3map.j`, `war3map.wts`,
-- `Scripts\...`). Options: `--regex` (Vim regex, `\v` and case-insensitive
-- by default), `--ext=j,trg` (only these extensions), `--no-archives`
-- (disk files only). Loaded buffers are searched with unsaved edits.
-- Previews show context; Enter jumps to file/line/column.

local util = require('neowar.util')
local server = require('neowar.server')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local pick = require('neowar.pick')
local protocol = require('neowar.protocol')

local M = {}

local SKIP_DIRS = {
  build = true, node_modules = true, ujapi = true,
}

local TEXT_EXTS = {
  j = true, vj = true, zn = true, lua = true, ['as'] = true,
  bni = true, wts = true, trg = true, txt = true, md = true,
  json = true, fdf = true, toc = true, txt2 = true, mdl = true,
  slk = true, scenario = true, yml = true, yaml = true, toml = true,
  ini = true, cfg = true, xml = true, html = true, css = true,
  js = true, ts = true, sh = true, bat = true, cmd = true,
}

local MAX_FILE = 5 * 1024 * 1024
local LIMIT = 5000

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function skip_dir(name)
  if name:sub(1, 1) == '.' then return true end
  return SKIP_DIRS[name] == true
end

local function file_lines(path)
  local buf = util.buf_for_file(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  local st = vim.uv.fs_stat(path)
  if not st or st.type ~= 'file' or (st.size or 0) > MAX_FILE then return nil end
  local text = util.read_file(path)
  if not text then return nil end
  if text:find('\0', 1, true) then return nil end
  local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
  if lines[#lines] == '' then lines[#lines] = nil end
  return lines
end

local function scan_files(root, exts)
  local allowed = exts or TEXT_EXTS
  local files = {}
  local stack = { root }
  while #stack > 0 do
    local dir = table.remove(stack)
    local handle = vim.uv.fs_scandir(dir)
    if handle then
      while true do
        local name, kind = vim.uv.fs_scandir_next(handle)
        if not name then break end
        local full = util.join(dir, name)
        if kind == 'directory' then
          if not skip_dir(name) then stack[#stack + 1] = full end
        elseif kind == 'file' or kind == 'link' then
          if allowed[util.ext_of(name)] then files[#files + 1] = full end
        elseif kind == nil then
          local st = vim.uv.fs_stat(full)
          if st then
            if st.type == 'directory' then
              if not skip_dir(name) then stack[#stack + 1] = full end
            elseif st.type == 'file' and allowed[util.ext_of(name)] then
              files[#files + 1] = full
            end
          end
        end
      end
    end
  end
  table.sort(files)
  return files
end

local function normalize_regex(pattern)
  local pat = pattern
  if not pat:match('^\\[vVmM]') then pat = '\\v' .. pat end
  return '\\c' .. pat
end

local function find_literal(line, lower, needle)
  local out = {}
  local at = 1
  while true do
    local s = lower:find(needle, at, true)
    if not s then break end
    out[#out + 1] = { start = s, finish = s + #needle - 1 }
    at = s + math.max(1, #needle)
  end
  return out
end

local function find_regex(line, pattern)
  local out = {}
  local offset = 0
  local rest = line
  while offset < #line do
    local r = vim.fn.matchstrpos(rest, pattern)
    if not r or r[2] < 0 then break end
    local bstart = offset + r[2] -- 0-based byte start in the line
    local bend = offset + r[3] -- 0-based exclusive end
    if bend <= bstart then break end
    out[#out + 1] = { start = bstart + 1, finish = bend }
    offset = bend
    if offset >= #line then break end
    rest = line:sub(offset + 1)
  end
  return out
end

local function search_lines(lines, meta, matcher, out)
  for i, line in ipairs(lines) do
    local hits = matcher(line)
    for _, hit in ipairs(hits) do
      out[#out + 1] = {
        file = meta.file,
        rel = meta.rel,
        lnum = i,
        col = hit.start,
        text = line,
        start = hit.start,
        finish = hit.finish,
        archive = meta.archive,
        inner = meta.inner,
        uri = meta.uri,
        lines = meta.keep_lines and lines or nil,
      }
      if #out >= LIMIT then return true end
    end
  end
  return false
end

local function fs_sync(op, path, to, flags, data)
  local ok, reason = server.ensure()
  if not ok then return nil, reason or 'cannot start wc3 server' end
  local args = server.wait_for(function(cb)
    server.fs(op, path, to or '', flags or 0, data or '', function(ans, err)
      cb(ans, err)
    end)
  end, 10000)
  if not args then return nil, 'the language server did not answer' end
  if args[2] then return nil, args[2] end
  return args[1]
end

local function search_archive(map, root, matcher, exts, out, notes)
  local function visit(dir, inner)
    local ans, err = fs_sync(protocol.FS_OP.READ_DIR, dir, '', 0, '')
    if not ans then
      if not err then err = 'cannot read ' .. dir end
      notes[#notes + 1] = ('%s: %s'):format(util.basename(map), tostring(err))
      return false
    end
    if ans.error and ans.error ~= 0 then
      notes[#notes + 1] = ('%s: %s'):format(util.basename(map),
        tostring(ans.error_message ~= '' and ans.error_message or ans.error))
      return false
    end
    for _, e in ipairs(ans.entries or {}) do
      local full = dir .. '/' .. e.name
      local iname = inner == '' and e.name or (inner .. '/' .. e.name)
      if e.kind == 2 then
        if visit(full, iname) then return true end
      elseif exts[util.ext_of(e.name)] then
        local rd = fs_sync(protocol.FS_OP.READ, full, '', 0, '')
        if rd and not rd.error then
          local text = rd.data or ''
          if not text:find('\0', 1, true) then
            local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
            if lines[#lines] == '' then lines[#lines] = nil end
            local meta = {
              file = full,
              rel = project.relative(root, full, true),
              archive = map,
              inner = iname,
              uri = 'wc3map://' .. full,
              keep_lines = true,
            }
            if search_lines(lines, meta, matcher, out) then return true end
          end
        end
      end
    end
    return false
  end
  return visit(map, '')
end

--- Search `query` under `root`. `opts`: `{regex=bool, exts={ext=true},
--- archives={map paths}}`. Returns `matches, truncated, notes`; an
--- invalid regex returns `nil, nil, {error}`.
function M.search(root, query, opts)
  root = vim.fs.normalize(root)
  opts = opts or {}
  if query == '' then return {}, false, {} end
  local needle = query:lower()
  local matcher
  if opts.regex then
    local pattern = normalize_regex(query)
    local ok, err = pcall(vim.regex, pattern)
    if not ok then return nil, nil, { tostring(err) } end
    matcher = function(line) return find_regex(line, pattern) end
  else
    matcher = function(line) return find_literal(line, line:lower(), needle) end
  end
  local exts = opts.exts or TEXT_EXTS
  local out, notes = {}, {}
  for _, file in ipairs(scan_files(root, exts)) do
    local lines = file_lines(file)
    if lines then
      local meta = { file = file, rel = project.relative(root, file, true) }
      if search_lines(lines, meta, matcher, out) then
        return out, true, notes
      end
    end
  end
  for _, map in ipairs(opts.archives or {}) do
    if search_archive(map, root, matcher, exts, out, notes) then
      return out, true, notes
    end
  end
  return out, false, notes
end

function M.preview(m, radius)
  local lines = {
    ('%s:%d:%d'):format(m.rel, m.lnum, m.col),
    '',
  }
  local all = m.lines or file_lines(m.file) or { m.text }
  local r = radius or 4
  local from = math.max(1, m.lnum - r)
  local to = math.min(#all, m.lnum + r)
  for i = from, to do
    lines[#lines + 1] = ('%s %4d  %s'):format(i == m.lnum and '>' or ' ', i, all[i] or '')
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: open at the match'
  return lines
end

function M.format_item(m)
  local line = trim(m.text):gsub('%s+', ' ')
  if #line > 110 then line = line:sub(1, 110) .. '…' end
  return ('%s:%d:%d  %s'):format(m.rel, m.lnum, m.col, line)
end

local function open_match(m)
  local target = m.archive and ('wc3map://' .. m.file) or m.file
  if vim.api.nvim_buf_get_name(0) ~= target then
    vim.cmd('edit ' .. vim.fn.fnameescape(target))
  end
  local buf = vim.api.nvim_get_current_buf()
  local n = vim.api.nvim_buf_line_count(buf)
  local lnum = math.max(1, math.min(m.lnum, n))
  pcall(vim.api.nvim_win_set_cursor, 0, { lnum, math.max(0, (m.start or m.col or 1) - 1) })
  pcall(vim.cmd, 'normal! zz')
end

local function parse_exts(v)
  local set = {}
  for part in tostring(v or ''):gmatch('[^,]+') do
    part = trim(part):lower():gsub('^%.', '')
    if part ~= '' then set[part] = true end
  end
  if next(set) == nil then return nil end
  return set
end

local function parse_args(args)
  local tokens
  if type(args) == 'string' then
    tokens = vim.split(args, '%s+')
  elseif type(args) == 'table' then
    tokens = vim.deepcopy(args)
  else
    tokens = {}
  end
  local opts = {}
  local qparts = {}
  local i = 1
  while i <= #tokens do
    local t = tokens[i]
    if t == '--regex' or t == '-E' then
      opts.regex = true
    elseif t == '--no-archives' or t == '--disk-only' then
      opts.no_archives = true
    elseif t == '--ext' then
      opts.exts = parse_exts(tokens[i + 1]) or opts.exts
      i = i + 1
    elseif t:sub(1, 6) == '--ext=' then
      opts.exts = parse_exts(t:sub(7)) or opts.exts
    elseif t == '--' then
      for j = i + 1, #tokens do qparts[#qparts + 1] = tokens[j] end
      break
    else
      for j = i, #tokens do qparts[#qparts + 1] = tokens[j] end
      break
    end
    i = i + 1
  end
  local query = trim(table.concat(qparts, ' '))
  if #query >= 2 and query:sub(1, 1) == '"' and query:sub(-1) == '"' then
    query = trim(query:sub(2, -2))
  end
  return opts, query
end

local function collect_archives(root, manifest_path)
  local list, seen = {}, {}
  local function add(p)
    p = vim.fs.normalize(p)
    if not seen[p] and (util.has_ext(p, 'w3x') or util.has_ext(p, 'w3m'))
      and vim.uv.fs_stat(p) then
      seen[p] = true
      list[#list + 1] = p
    end
  end
  if manifest_path then
    local text = project.settings_text(manifest_path)
    for _, raw in ipairs(manifest.get(text, 'map', 'root')) do
      local v = manifest.unvalue(raw)
      if v ~= '' then
        local p = v
        if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
        add(p)
      end
    end
  end
  local name = vim.api.nvim_buf_get_name(0)
  local _, cp = util.id_and_path(name)
  if cp ~= '' then
    if util.has_ext(cp, 'w3x') or util.has_ext(cp, 'w3m') then add(cp) end
    local mp = util.map_of(cp)
    if mp then add(mp) end
  end
  return list
end

local function run(root, query, opts, manifest_path)
  local archives = nil
  if not opts.no_archives then
    archives = collect_archives(root, manifest_path)
  end
  local matches, truncated, notes = M.search(root, query, {
    regex = opts.regex,
    exts = opts.exts,
    archives = archives,
  })
  if not matches then
    return util.error('WC3: grep: invalid regex: ' .. tostring(notes and notes[1] or ''))
  end
  for _, note in ipairs(notes or {}) do
    util.notify('WC3: grep: map not searched: ' .. tostring(note), vim.log.levels.WARN)
  end
  if #matches == 0 then
    return util.info(('WC3: no matches for %s in %s.'):format(vim.inspect(query), root))
  end
  if truncated then
    util.notify(('WC3: grep: only the first %d matches shown'):format(#matches), vim.log.levels.WARN)
  end
  local flags = {}
  if opts.regex then flags[#flags + 1] = 'regex' end
  if opts.exts then
    local exts = {}
    for e in pairs(opts.exts) do exts[#exts + 1] = e end
    table.sort(exts)
    flags[#flags + 1] = 'ext=' .. table.concat(exts, ',')
  end
  pick.select(matches, {
    prompt = ('WC3 grep%s %s in %s (%d%s)'):format(
      #flags > 0 and (' [' .. table.concat(flags, ' ') .. ']') or '',
      vim.inspect(query), util.basename(root),
      #matches, truncated and '+' or ''),
    format_item = M.format_item,
    preview = M.preview,
    preview_title = 'Grep',
  }, function(m)
    if m then open_match(m) end
  end)
end

--- `:Wc3Grep [--regex] [--ext=...] [--no-archives] [query]`: search
--- project text files and map archives.
function M.open(args)
  local opts, query = parse_args(args)
  local manifest_path = project.manifest_of(nil)
  if not manifest_path then
    manifest_path = util.manifest_of(vim.uv.cwd()) or nil
  end
  local root = manifest_path and util.dirname(manifest_path) or vim.uv.cwd()
  if query ~= '' then return run(root, query, opts, manifest_path) end
  local word = vim.fn.expand('<cword>')
  vim.ui.input({ prompt = 'WC3 grep in ' .. root .. ': ', default = type(word) == 'string' and word or '' },
    function(v)
      if v ~= nil then
        local q = trim(v)
        if q ~= '' then run(root, q, opts, manifest_path) end
      end
    end)
end

M._scan_files = scan_files
M._open_match = open_match
M._run = run
M._parse_args = parse_args

return M
