-- Project text search (`:Wc3Grep [query]`): scans the project's text
-- files (code, `.trg`, `.wts`, `.bni`, map root text files; skips
-- hidden dirs, build/, .wc3/, ujapi/), with a picker preview showing
-- surrounding lines and Enter jumping to the match. Loaded buffers are
-- searched as they are (unsaved edits included).

local util = require('neowar.util')
local project = require('neowar.project')
local pick = require('neowar.pick')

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
  local buf = vim.fn.bufnr(path)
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

local function scan_files(root)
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
          if TEXT_EXTS[util.ext_of(name)] then files[#files + 1] = full end
        elseif kind == nil then
          local st = vim.uv.fs_stat(full)
          if st then
            if st.type == 'directory' then
              if not skip_dir(name) then stack[#stack + 1] = full end
            elseif st.type == 'file' and TEXT_EXTS[util.ext_of(name)] then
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

--- Search `query` (literal, case-insensitive) under `root`. Returns
--- `matches, truncated`; each match is `{file, rel, lnum, col, text,
--- start, finish}` (col 1-based bytes).
function M.search(root, query)
  root = vim.fs.normalize(root)
  local needle = query:lower()
  if needle == '' then return {}, false end
  local out = {}
  local truncated = false
  for _, file in ipairs(scan_files(root)) do
    local lines = file_lines(file)
    if lines then
      for i, line in ipairs(lines) do
        local lower = line:lower()
        local at = 1
        while true do
          local s = lower:find(needle, at, true)
          if not s then break end
          out[#out + 1] = {
            file = file,
            rel = project.relative(root, file, true),
            lnum = i,
            col = s,
            text = line,
            start = s,
            finish = s + #needle - 1,
          }
          if #out >= LIMIT then
            truncated = true
            return out, truncated
          end
          at = s + math.max(1, #needle)
        end
      end
    end
  end
  return out, truncated
end

function M.preview(m, radius)
  local lines = {
    ('%s:%d:%d'):format(m.rel, m.lnum, m.col),
    '',
  }
  local all = file_lines(m.file) or { m.text }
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
  if vim.api.nvim_buf_get_name(0) ~= m.file then
    vim.cmd('edit ' .. vim.fn.fnameescape(m.file))
  end
  local buf = vim.api.nvim_get_current_buf()
  local n = vim.api.nvim_buf_line_count(buf)
  local lnum = math.max(1, math.min(m.lnum, n))
  pcall(vim.api.nvim_win_set_cursor, 0, { lnum, math.max(0, (m.start or m.col or 1) - 1) })
  pcall(vim.cmd, 'normal! zz')
end

local function run(root, query)
  local matches, truncated = M.search(root, query)
  if #matches == 0 then
    return util.info(('WC3: no matches for %s in %s.'):format(vim.inspect(query), root))
  end
  if truncated then
    util.notify(('WC3: grep: only the first %d matches shown'):format(#matches), vim.log.levels.WARN)
  end
  pick.select(matches, {
    prompt = ('WC3 grep %s in %s (%d%s)'):format(vim.inspect(query), util.basename(root),
      #matches, truncated and '+' or ''),
    format_item = M.format_item,
    preview = M.preview,
    preview_title = 'Grep',
  }, function(m)
    if m then open_match(m) end
  end)
end

--- `:Wc3Grep [query]`: case-insensitive literal search in the project.
function M.open(query)
  if type(query) == 'table' then query = table.concat(query, ' ') end
  query = trim(query)
  local manifest_path = project.manifest_of(nil)
  if not manifest_path then
    local m = util.manifest_of(vim.uv.cwd())
    manifest_path = m or nil
  end
  local root = manifest_path and util.dirname(manifest_path) or vim.uv.cwd()
  local function go(q)
    q = trim(q)
    if q == '' then return end
    run(root, q)
  end
  if query ~= '' then return go(query) end
  local word = vim.fn.expand('<cword>')
  vim.ui.input({ prompt = 'WC3 grep in ' .. root .. ': ', default = type(word) == 'string' and word or '' },
    function(v)
      if v ~= nil then go(v) end
    end)
end

M._scan_files = scan_files
M._open_match = open_match
M._run = run

return M
