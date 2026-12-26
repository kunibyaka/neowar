-- Project-wide diagnostics (`:Wc3Diagnostics`): every diagnostic the
-- server pushed (including files never opened here), in a picker with
-- source preview, quickfix entries and Enter to jump to the location /
-- its quick fix.

local util = require('neowar.util')
local server = require('neowar.server')
local project = require('neowar.project')
local pick = require('neowar.pick')

local M = {}

local function target_of(id)
  local uri = util.uri_of(id)
  local _, path = util.id_and_path(uri)
  if path == '' then path = id end
  local open = uri:sub(1, 7) == 'file://' and path or uri
  return open, path, uri
end

local function under_root(path, root)
  if not root then return true end
  local r = vim.fs.normalize(root)
  local p = vim.fs.normalize(path)
  return p == r or p:sub(1, #r + 1) == r .. '/'
end

--- Collect the diagnostics in `server.state.diagnostics` under `root`
--- (nil: all), filtered by `filter` = 'all'|'errors'|'warnings'.
function M.collect(opts)
  opts = opts or {}
  local filter = opts.filter or 'all'
  local root = opts.root
  local out = {}
  for id, diags in pairs(server.state.diagnostics or {}) do
    if type(diags) == 'table' and #diags > 0 then
      local open, path = target_of(id)
      if under_root(path, root) then
        for _, d in ipairs(diags) do
          local sev = d.severity == 0 and 'error' or 'warn'
          if filter == 'all'
            or (filter == 'errors' and sev == 'error')
            or (filter == 'warnings' and sev == 'warn') then
            local r = d.range or { 0, 0, 0, 0 }
            out[#out + 1] = {
              id = id,
              open = open,
              path = path,
              severity = sev,
              message = d.message or '',
              rule = d.rule or '',
              lnum = r[1] + 1,
              col = r[2] + 1,
              char16 = r[2],
              range = r,
              fix = d.fix,
              related = d.related or {},
            }
          end
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.path ~= b.path then return a.path < b.path end
    if a.lnum ~= b.lnum then return a.lnum < b.lnum end
    if a.col ~= b.col then return a.col < b.col end
    return a.message < b.message
  end)
  return out
end

function M.counts(entries)
  local e, w = 0, 0
  for _, x in ipairs(entries or {}) do
    if x.severity == 'error' then e = e + 1 else w = w + 1 end
  end
  return e, w
end

local function rel_path(path, root)
  if not root then return path end
  local rel = project.relative(root, path)
  return rel ~= '' and rel or path
end

local function label_of(e, root)
  local msg = e.message:gsub('%s+', ' ')
  if #msg > 120 then msg = msg:sub(1, 120) .. '…' end
  local loc = ('%s:%d:%d'):format(rel_path(e.path, root), e.lnum, e.col)
  return ('[%s] %s  %s%s'):format(
    e.severity == 'error' and 'E' or 'W',
    loc,
    e.rule ~= '' and ('(' .. e.rule .. ') ') or '',
    msg) .. (e.fix and '  [fix]' or '')
end

local function context_lines(e, radius)
  local lines = nil
  local buf = vim.fn.bufnr(e.open)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  elseif not e.open:find('://', 1, true) then
    local text = util.read_file(e.path)
    if text then
      lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
    end
  end
  if not lines or #lines == 0 then return nil end
  local out = {}
  local from = math.max(1, e.lnum - (radius or 2))
  local to = math.min(#lines, e.lnum + (radius or 2))
  for i = from, to do
    out[#out + 1] = ('%s %4d %s'):format(i == e.lnum and '>' or ' ', i, lines[i])
  end
  return out
end

function M.preview(e, root)
  local lines = {
    ('%s%s'):format(e.severity == 'error' and 'Error' or 'Warning',
      e.rule ~= '' and (' — ' .. e.rule) or ''),
    '  file: ' .. e.path,
    ('  at:   line %d, column %d'):format(e.lnum, e.col),
    '',
    e.message,
  }
  if e.fix then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Fix: ' .. tostring(e.fix.title or '(quick fix)')
  end
  if #e.related > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Related:'
    for _, r in ipairs(e.related) do
      local _, rp = util.id_and_path(util.uri_of(r.id or ''))
      local rr = r.range or { 0 }
      lines[#lines + 1] = ('  %s:%d  %s'):format(rel_path(rp ~= '' and rp or tostring(r.id or ''), root),
        (rr[1] or 0) + 1, tostring(r.message or ''))
    end
  end
  local ctx = context_lines(e, 2)
  if ctx then
    lines[#lines + 1] = ''
    for _, l in ipairs(ctx) do lines[#lines + 1] = l end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = e.fix and 'Enter: open  ·  fix row: apply quick fix' or 'Enter: open at the location'
  return lines
end

local function jump_in_buf(buf, e)
  local n = vim.api.nvim_buf_line_count(buf)
  local lnum = math.max(1, math.min(e.lnum, n))
  local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ''
  local ok, col = pcall(vim.str_byteindex, line, 'utf-16', e.char16 or 0)
  if not ok or type(col) ~= 'number' then col = math.max(0, e.col - 1) end
  pcall(vim.api.nvim_win_set_cursor, 0, { lnum, math.max(0, col) })
end

function M.open_entry(e)
  local target = e.open or e.path
  if target == '' then return end
  vim.cmd('edit ' .. vim.fn.fnameescape(target))
  jump_in_buf(vim.api.nvim_get_current_buf(), e)
end

--- Apply `e.fix` to its file buffer (loaded by opening the location),
--- leaving the buffer modified (! `:w` writes it).
function M.apply_fix(e)
  local fix = e.fix
  if not fix or type(fix.edits) ~= 'table' or #fix.edits == 0 then
    return util.notify('WC3: this diagnostic has no quick fix.', vim.log.levels.WARN)
  end
  M.open_entry(e)
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local edits = {}
  for _, ed in ipairs(fix.edits) do
    local r = ed.range or { 0, 0, 0, 0 }
    edits[#edits + 1] = { r[1], r[2], r[3], r[4], ed.text or '' }
  end
  local new_lines = util.apply_range_edits(lines, edits)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, new_lines)
  vim.bo[buf].modified = true
  jump_in_buf(buf, e)
  util.info('WC3: applied fix: ' .. tostring(fix.title or '') .. ' (buffer modified; :w saves)')
end

function M.qf_items(entries)
  local out = {}
  for _, e in ipairs(entries or {}) do
    out[#out + 1] = {
      filename = e.open ~= e.path and e.open or e.path,
      lnum = e.lnum,
      col = e.col,
      text = (e.rule ~= '' and ('[' .. e.rule .. '] ') or '') .. e.message,
      type = e.severity == 'error' and 'E' or 'W',
    }
  end
  return out
end

--- `:Wc3Diagnostics [errors|warnings|all]`.
function M.open(args)
  local filter = 'all'
  if type(args) == 'string' then args = { args } end
  for _, a in ipairs(args or {}) do
    a = tostring(a):match('^%s*(.-)%s*$')
    if a == 'errors' or a == 'warnings' or a == 'all' then filter = a end
  end
  local manifest_path = project.manifest_of(nil)
  local root = manifest_path and util.dirname(manifest_path) or nil
  local entries = M.collect({ root = root, filter = filter })
  local ecount, wcount = M.counts(entries)
  if #entries == 0 then
    local where = root and (' in ' .. root) or ''
    return util.info(('WC3: no diagnostics%s%s.'):format(
      where, filter ~= 'all' and (' (' .. filter .. ')') or ''))
  end
  vim.fn.setqflist({}, 'r', {
    title = 'WC3 Diagnostics' .. (filter ~= 'all' and (' (' .. filter .. ')') or ''),
    items = M.qf_items(entries),
  })
  util.info(('WC3: diagnostics%s: %d error(s), %d warning(s); quickfix filled (:copen)')
    :format(root and (' in ' .. root) or '', ecount, wcount))
  local items = {}
  for _, e in ipairs(entries) do
    items[#items + 1] = {
      kind = 'diag',
      entry = e,
      label = label_of(e, root),
      preview = M.preview(e, root),
    }
    if e.fix then
      items[#items + 1] = {
        kind = 'fix',
        entry = e,
        label = '    ↳ fix: ' .. tostring(e.fix.title or '(quick fix)') .. '  @ ' .. rel_path(e.path, root) .. ':' .. e.lnum,
        preview = M.preview(e, root),
      }
    end
  end
  pick.select(items, {
    prompt = ('WC3 diagnostics — %d error(s), %d warning(s)'):format(ecount, wcount),
    format_item = function(it) return it.label end,
    preview = function(it) return it.preview end,
    preview_title = 'Diagnostic',
  }, function(it)
    if not it then return end
    if it.kind == 'fix' then
      M.apply_fix(it.entry)
    else
      M.open_entry(it.entry)
    end
  end)
end

return M
