-- String table (`:Wc3Wts`): a map's war3map.wts as a picker over
-- `TRIGSTR_<n>` entries (number, comments/origin, text) via `wc3 tool
-- wts_list`; Enter opens the .wts buffer at that string's line.

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function abs_path(p)
  p = vim.fn.expand(p)
  if p:sub(1, 1) ~= '/' and not p:match('^%a:') then
    p = util.join(vim.uv.cwd(), p)
  end
  return vim.fs.normalize(p)
end

local function stat_file(p)
  local st = vim.uv.fs_stat(p)
  return st ~= nil and st.type == 'file'
end

local function tr(number, fmt)
  if fmt then return ('%03d'):format(tonumber(number) or 0) end
  return tostring(number)
end
M._trigstr = function(id) return 'TRIGSTR_' .. tr(id, true) end

local function entry_label(e)
  local comments = e.comments or {}
  local first_c = ''
  if type(comments) == 'table' and comments[1] then
    first_c = tostring(comments[1]):gsub('^%s*//%s*', ''):gsub('%s+', ' ')
    if #first_c > 32 then first_c = first_c:sub(1, 32) .. '…' end
  end
  local text = tostring(e.text or ''):gsub('%s+', ' ')
  if #text > 72 then text = text:sub(1, 72) .. '…' end
  return ('TRIGSTR_%s  %s%s'):format(tr(e.id, true),
    first_c ~= '' and ('[' .. first_c .. '] ') or '', text)
end

local function entry_preview(e)
  local lines = { ('TRIGSTR_%s  (STRING %d)'):format(tr(e.id, true), tonumber(e.id) or 0), '' }
  local comments = e.comments or {}
  if type(comments) == 'table' and #comments > 0 then
    lines[#lines + 1] = 'Comments / origin:'
    for _, c in ipairs(comments) do
      lines[#lines + 1] = '  ' .. tostring(c)
    end
    lines[#lines + 1] = ''
  end
  lines[#lines + 1] = ('Length: %d character(s)'):format(tonumber(e.length) or #tostring(e.text or ''))
  lines[#lines + 1] = ''
  for _, l in ipairs(vim.split(tostring(e.text or ''), '\n', { plain = true })) do
    lines[#lines + 1] = l
  end
  if (tonumber(e.length) or 0) > #tostring(e.text or '') then
    lines[#lines + 1] = '… (preview truncated; the full text is in the .wts)'
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: open the .wts at this STRING'
  return lines
end

--- Where a map/`.wts` is: `{path=wts}` or `{archive=map}`.
function M.target_from_current()
  local name = vim.api.nvim_buf_get_name(0)
  local _, path = util.id_and_path(name)
  if path ~= '' then
    if util.ext_of(path) == 'wts' then
      local map = util.map_of(path)
      if map and stat_file(map) then return { archive = map } end
      if stat_file(path) then return { path = path } end
    end
    if util.has_ext(path, 'w3x') or util.has_ext(path, 'w3m') then
      if stat_file(path) then return { archive = path } end
    end
    local map = util.map_of(path)
    if map and stat_file(map) then return { archive = map } end
  end
  local manifest_path = project.manifest_of(nil)
  if manifest_path then
    local root = util.dirname(manifest_path)
    local text = project.settings_text(manifest_path)
    local roots = manifest.get(text, 'map', 'root')
    for i = #roots, 1, -1 do
      local v = manifest.unvalue(roots[i])
      if v ~= '' then
        local p = v
        if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
        p = vim.fs.normalize(p)
        if (util.has_ext(p, 'w3x') or util.has_ext(p, 'w3m')) and stat_file(p) then
          return { archive = p }
        end
        local w = (util.ext_of(p) == 'wts') and p or util.join(p, 'war3map.wts')
        if stat_file(w) then return { path = w } end
      end
    end
    local w = util.join(root, 'war3map.wts')
    if stat_file(w) then return { path = w } end
  end
  return nil
end

function M.resolve_target(given)
  if given and given ~= '' then
    local p = abs_path(given)
    if util.has_ext(p, 'w3x') or util.has_ext(p, 'w3m') then
      return { archive = p }
    end
    if util.ext_of(p) == 'wts' then
      if not stat_file(p) then
        local map = util.map_of(p)
        if map and stat_file(map) then return { archive = map } end
      end
      return { path = p }
    end
    local st = vim.uv.fs_stat(p)
    if st and st.type == 'directory' then
      local w = util.join(p, 'war3map.wts')
      if stat_file(w) then return { path = w } end
    end
  end
  return M.target_from_current()
end

local function open_at_string(target, id)
  local uri
  if target.archive then
    uri = 'wc3map://' .. target.archive .. '/war3map.wts'
  else
    uri = target.path
  end
  vim.cmd('edit ' .. vim.fn.fnameescape(uri))
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local found = nil
  for i, l in ipairs(lines) do
    local n = l:match('^%s*STRING%s+(%d+)%s*$')
    if n and tonumber(n) == tonumber(id) then found = i break end
  end
  if found then
    pcall(vim.api.nvim_win_set_cursor, 0, { found, 0 })
    pcall(vim.cmd, 'normal! zz')
  else
    util.notify(('WC3: STRING %s not found in %s'):format(tostring(id), uri), vim.log.levels.WARN)
  end
end

--- `:Wc3Wts [path-or-map] [query...]`.
function M.open(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  args = args or {}
  local target_arg, query = nil, ''
  local first = args[1]
  if first and first ~= '' then
    local exp = vim.fn.expand(first)
    local looks_path = (util.ext_of(first) == 'wts' or util.ext_of(first) == 'w3x'
      or util.ext_of(first) == 'w3m' or stat_file(exp)
      or (vim.uv.fs_stat(exp) or {}).type == 'directory'
      or first:sub(1, 1) == '/' or first:sub(1, 2) == './' or first:sub(1, 3) == '../')
    if looks_path then
      target_arg = first
      query = table.concat(args, ' ', 2)
    else
      query = table.concat(args, ' ')
    end
  end
  query = trim(query)
  local target = M.resolve_target(target_arg)
  if not target then
    return vim.ui.input({ prompt = 'Map or war3map.wts: ' }, function(p)
      p = trim(p)
      if p == '' then return end
      local t = M.resolve_target(p)
      if not t then return util.error('WC3: no war3map.wts for ' .. p) end
      M._list(t, query)
    end)
  end
  M._list(target, query)
end

function M._list(target, query)
  local targs = { limit = 5000 }
  if target.archive then targs.archive = target.archive else targs.path = target.path end
  if query and query ~= '' then targs.contains = query end
  local label = target.archive or target.path
  local cwd = target.path and util.dirname(target.path)
    or (project.manifest_of(target.archive) and util.dirname(project.manifest_of(target.archive)))
  agent.call_tool('wts_list', targs, { cwd = cwd }, function(res, err)
    if err then return util.error('WC3: WTS: ' .. err) end
    if type(res) ~= 'table' or type(res.strings) ~= 'table' then
      return util.error('WC3: WTS: the tool gave no string list.')
    end
    if #res.strings == 0 then
      return util.info(('WC3: no strings%s in %s.'):format(
        query ~= '' and (' matching ' .. vim.inspect(query)) or '', label))
    end
    local items = res.strings
    pick.select(items, {
      prompt = ('WTS %s — %d string(s)%s'):format(util.basename(label), #items,
        query ~= '' and (' matching ' .. query) or ''),
      format_item = entry_label,
      preview = entry_preview,
      preview_title = 'war3map.wts',
    }, function(e)
      if e then open_at_string(target, e.id) end
    end)
  end)
end

M._entry_label = entry_label
M._entry_preview = entry_preview
M._open_at_string = open_at_string

return M
