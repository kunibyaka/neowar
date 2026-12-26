-- Trigger search (`:Wc3TriggerSearch`): triggers and variables of the
-- project's `.trg` files and the map's `war3map.wtg` (a `wtg_text` tool
-- call for its text form), a picker with the trigger's lines as
-- preview; Enter opens it in `:Wc3TriggerView` (or the source line for
-- a variable in a `.trg`).

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function lower(s)
  return (s or ''):lower()
end

--- Parse the BNI-like text form of triggers (`.trg` files and
--- `wtg_text`) into entries. `source`: {file, archive, label}.
function M.parse(text, source)
  source = source or {}
  local label = source.label or source.file or source.archive or '?'
  local entries = {}
  local cur = nil
  local trigger_count, variable_count = 0, 0
  local function flush()
    if not cur then return end
    if cur.kind == 'trigger' then
      local name = cur.name ~= '' and cur.name or ('(trigger #' .. cur.index .. ')')
      local details = cur.details
      local hay = lower(name .. '\n' .. table.concat(details, '\n'))
      entries[#entries + 1] = {
        kind = 'trigger',
        name = name,
        file = source.file,
        archive = source.archive,
        source_label = label,
        line = cur.name_line or cur.start_line,
        start_line = cur.start_line,
        index = cur.index,
        description = cur.description or '',
        category = cur.category or '',
        events = cur.events,
        conditions = cur.conditions,
        actions = cur.actions,
        details = details,
        haystack = hay,
      }
    elseif cur.kind == 'variable' then
      local name = cur.name ~= '' and cur.name or ('(variable #' .. cur.index .. ')')
      local details = cur.details
      local hay = lower(name .. '\n' .. table.concat(details, '\n'))
      entries[#entries + 1] = {
        kind = 'variable',
        name = name,
        file = source.file,
        archive = source.archive,
        source_label = label,
        line = cur.name_line or cur.start_line,
        start_line = cur.start_line,
        index = cur.index,
        details = details,
        haystack = hay,
      }
    end
    cur = nil
  end
  local line_no = 0
  for line in ((text or ''):gsub('\r\n', '\n') .. '\n'):gmatch('([^\n]*)\n') do
    line_no = line_no + 1
    local head = line:match('^%s*%[([^%]]+)%]%s*$')
    if head then
      flush()
      local kind = lower(trim(head))
      if kind == 'trigger' then
        trigger_count = trigger_count + 1
        cur = {
          kind = 'trigger', index = trigger_count, start_line = line_no,
          name = '', details = {}, events = {}, conditions = {}, actions = {},
        }
      elseif kind == 'variable' then
        variable_count = variable_count + 1
        cur = {
          kind = 'variable', index = variable_count, start_line = line_no,
          name = '', details = {},
        }
      else
        cur = { kind = 'other', name = head }
      end
    elseif cur then
      cur.details[#cur.details + 1] = line
      if cur.kind == 'trigger' or cur.kind == 'variable' then
        local k, v = line:match('^%s*([^=]-)%s*=%s*(.*)$')
        if k then
          local kl = lower(trim(k))
          if kl == 'name' then
            cur.name = manifest.unvalue(trim(v))
            cur.name_line = line_no
          elseif kl == 'description' then
            cur.description = manifest.unvalue(trim(v))
          elseif kl == 'category' then
            cur.category = trim(v)
          elseif cur.kind == 'trigger' then
            if kl:find('event', 1, true) then
              cur.events[#cur.events + 1] = trim(v)
            elseif kl:find('condition', 1, true) then
              cur.conditions[#cur.conditions + 1] = trim(v)
            elseif kl:find('action', 1, true) then
              cur.actions[#cur.actions + 1] = trim(v)
            end
          end
        end
      end
    end
  end
  flush()
  return entries
end

local function excluded(rel)
  for part in rel:gmatch('[^/]+') do
    if part == '.git' or part == '.wc3' or part == '.backup'
      or part == '.generated' or part == 'build' or part == 'node_modules' then
      return true
    end
  end
  return false
end

--- Collect `.trg` entries and the candidates whose text comes from the
--- `wtg_text` tool: loaded `.wtg` buffers, `.wtg` files on disk, and
--- map roots (`war3map.wtg` inside a `.w3x`/`.w3m`).
function M.collect_sources(root)
  local entries, candidates, seen = {}, {}, {}
  local function add_text(text, source)
    for _, e in ipairs(M.parse(text, source)) do entries[#entries + 1] = e end
  end
  -- A loaded .trg/.wtg buffer (including unsaved edits, and a wc3map://
  -- text form of a map's war3map.wtg).
  local name = vim.api.nvim_buf_get_name(0)
  local _, cur_path = util.id_and_path(name)
  if cur_path ~= '' and (util.ext_of(cur_path) == 'trg' or util.ext_of(cur_path) == 'wtg')
    and vim.api.nvim_buf_is_loaded(0) then
    local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    if text:find('%[trigger%]', 1, false) then
      add_text(text, { file = cur_path, label = cur_path })
      local n = vim.fs.normalize(cur_path)
      seen[n] = true
      local map = util.map_of(cur_path)
      if map then seen[vim.fs.normalize(map)] = true end
    end
  end
  -- Project .trg files.
  local trgs = vim.fs.find(function(n) return n:match('%.trg$') end,
    { path = root, type = 'file', limit = 500 })
  table.sort(trgs)
  for _, p in ipairs(trgs) do
    local rel = project.relative(root, p, true)
    local n = vim.fs.normalize(p)
    if not excluded(rel) and not seen[n] then
      seen[n] = true
      add_text(project.text_of(p), { file = p, label = p })
    end
  end
  -- .wtg files on disk.
  local wtgs = vim.fs.find(function(n) return n:match('%.wtg$') end,
    { path = root, type = 'file', limit = 100 })
  table.sort(wtgs)
  for _, p in ipairs(wtgs) do
    local rel = project.relative(root, p, true)
    local n = vim.fs.normalize(p)
    if not excluded(rel) and not seen[n] then
      seen[n] = true
      candidates[#candidates + 1] = { file = p, label = p }
    end
  end
  -- A map root (its war3map.wtg is inside the archive).
  local manifest_path = util.join(root, 'wc3.bni')
  if vim.uv.fs_stat(manifest_path) then
    local text = project.settings_text(manifest_path)
    for _, raw in ipairs(manifest.get(text, 'map', 'root')) do
      local v = manifest.unvalue(raw)
      if v ~= '' then
        local p = v
        if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
        p = vim.fs.normalize(p)
        if (util.has_ext(p, 'w3x') or util.has_ext(p, 'w3m'))
          and not seen[p] and vim.uv.fs_stat(p) then
          seen[p] = true
          candidates[#candidates + 1] = {
            archive = p,
            label = p .. ' :: war3map.wtg',
          }
        end
      end
    end
  end
  return entries, candidates
end

local function fetch_candidates(candidates, root, cb)
  local entries = {}
  local skipped = {}
  local i = 0
  local function step()
    i = i + 1
    local c = candidates[i]
    if not c then return cb(entries, skipped) end
    local args
    if c.archive then
      args = { archive = c.archive, project = root }
    else
      args = { path = c.file, project = root }
    end
    agent.call_tool('wtg_text', args, { cwd = root }, function(text, err)
      if err then
        skipped[#skipped + 1] = (c.label or c.file or c.archive) .. ': ' .. tostring(err)
      elseif type(text) == 'string' then
        for _, e in ipairs(M.parse(text, c)) do entries[#entries + 1] = e end
      end
      step()
    end)
  end
  step()
end

local function open_file_line(path, line)
  if not path or path == '' then return end
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  if line and line > 0 then
    pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
    pcall(vim.cmd, 'normal! zz')
  end
end

local function open_entry(e)
  local triggers = require('neowar.triggers')
  if e.kind == 'variable' and e.file and not e.archive then
    return open_file_line(e.file, e.line)
  end
  if e.archive then
    local path = e.archive .. '/war3map.wtg'
    local uri = 'wc3map://' .. path
    if vim.fn.bufnr(uri) == -1 then
      vim.cmd('edit ' .. vim.fn.fnameescape(uri))
    end
    local pick_index = e.kind == 'trigger' and (e.index or 1) or 1
    return triggers.open({ path = path, pick = pick_index })
  end
  if e.file then
    return triggers.open({ path = e.file, pick = e.kind == 'trigger' and (e.index or 1) or 1 })
  end
end

local function summary_of(e)
  local list = e.kind == 'trigger' and (e.events or {}) or {}
  if #list == 0 then list = e.kind == 'trigger' and (e.actions or {}) or {} end
  local s = list[1]
  if not s then
    for _, l in ipairs(e.details or {}) do
      local t = trim(l)
      if t ~= '' and not t:match('^name%s*=') then s = t break end
    end
  end
  s = trim(s or '')
  if #s > 80 then s = s:sub(1, 80) .. '…' end
  return s
end

local function preview_of(e)
  local lines = {
    (e.kind == 'variable' and 'Variable: ' or 'Trigger: ') .. e.name,
    'Source:   ' .. e.source_label,
  }
  if e.kind == 'trigger' then
    lines[#lines + 1] = ('Index:    %d'):format(e.index)
    if e.description and e.description ~= '' then
      lines[#lines + 1] = 'Description: ' .. e.description
    end
    if e.category and e.category ~= '' then
      lines[#lines + 1] = 'Category: ' .. e.category
    end
  end
  lines[#lines + 1] = ''
  local count = 0
  for _, l in ipairs(e.details or {}) do
    count = count + 1
    if count > 250 then
      lines[#lines + 1] = '… (' .. (#e.details - 250) .. ' more lines)'
      break
    end
    lines[#lines + 1] = l
  end
  return lines
end

--- Search entries whose name/details include every word of `query`.
function M.filter(entries, query)
  local terms = {}
  for w in lower(query or ''):gmatch('%S+') do terms[#terms + 1] = w end
  if #terms == 0 then return entries end
  local out = {}
  for _, e in ipairs(entries) do
    local h = e.haystack or lower((e.name or '') .. '\n' .. table.concat(e.details or {}, '\n'))
    local ok = true
    for _, w in ipairs(terms) do
      if not h:find(w, 1, true) then ok = false break end
    end
    if ok then out[#out + 1] = e end
  end
  return out
end

local function show(entries, query, skipped)
  local matched = M.filter(entries, query)
  if #entries == 0 and skipped and #skipped > 0 then
    return util.notify('WC3: trigger search: ' .. table.concat(skipped, '; '), vim.log.levels.WARN)
  end
  if #matched == 0 then
    local extra = query and (' for ' .. vim.inspect(query)) or ''
    return util.notify('WC3: no triggers found' .. extra .. '.', vim.log.levels.WARN)
  end
  pick.select(matched, {
    prompt = ('WC3 triggers (%d)%s'):format(#matched,
      query and (' — ' .. query) or ''),
    format_item = function(e)
      local s = summary_of(e)
      return e.name
        .. (e.kind == 'variable' and '  [variable]' or '')
        .. (s ~= '' and (' — ' .. s) or '')
    end,
    preview = preview_of,
    preview_title = 'Trigger',
    preview_filetype = 'bni',
  }, function(chosen)
    if chosen then open_entry(chosen) end
  end)
end

--- `:Wc3TriggerSearch [query]`.
function M.search(query)
  local manifest_path = project.manifest_of(nil)
  local root = manifest_path and util.dirname(manifest_path)
    or (util.manifest_of(vim.uv.cwd()) and util.dirname(util.manifest_of(vim.uv.cwd())))
    or nil
  if not root then
    return util.notify('WC3: open a project file first (wc3.bni).', vim.log.levels.WARN)
  end
  local entries, candidates = M.collect_sources(root)
  if #candidates == 0 then
    return show(entries, query)
  end
  fetch_candidates(candidates, root, function(more, skipped)
    for _, e in ipairs(more) do entries[#entries + 1] = e end
    show(entries, query, skipped)
  end)
end

M._open_entry = open_entry
M._summary_of = summary_of
M._preview_of = preview_of

return M
