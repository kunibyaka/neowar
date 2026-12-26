-- LSP symbols picker (`:Wc3Symbols [workspace] [query]`): the current
-- file's document symbols or the project's workspace symbols from the
-- server, with kind/context preview and jump to the symbol.

local util = require('neowar.util')
local pick = require('neowar.pick')

local M = {}

local KIND_NAMES = {
  [1] = 'File', [2] = 'Module', [3] = 'Namespace', [4] = 'Package',
  [5] = 'Class', [6] = 'Method', [7] = 'Property', [8] = 'Field',
  [9] = 'Constructor', [10] = 'Enum', [11] = 'Interface', [12] = 'Function',
  [13] = 'Variable', [14] = 'Constant', [15] = 'String', [16] = 'Number',
  [17] = 'Boolean', [18] = 'Array', [19] = 'Object', [20] = 'Key',
  [21] = 'Null', [22] = 'EnumMember', [23] = 'Struct', [24] = 'Event',
  [25] = 'Operator', [26] = 'TypeParameter',
}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function kind_name(k)
  if type(k) == 'string' then return k end
  return KIND_NAMES[tonumber(k) or 0] or tostring(k or '?')
end
M._kind_name = kind_name

local function client_for(buf)
  local list = vim.lsp.get_clients({ name = 'neowar', bufnr = buf })
  if #list > 0 then return list[1] end
  list = vim.lsp.get_clients({ name = 'neowar' })
  if #list > 0 then return list[1] end
  pcall(function() require('neowar.lsp').ensure_attached(buf) end)
  list = vim.lsp.get_clients({ name = 'neowar', bufnr = buf })
  return list[1]
end

local function flatten_doc(list, uri, out, depth, parents)
  for _, s in ipairs(list or {}) do
    local label = s.name or '?'
    local detail = s.detail or (s.children and ('(' .. #s.children .. ')') or '')
    out[#out + 1] = {
      name = label,
      detail = detail,
      kind = kind_name(s.kind),
      kind_num = s.kind,
      range = s.selectionRange or s.range,
      full_range = s.range,
      uri = uri,
      depth = depth,
      parents = parents,
      container = detail ~= '' and detail or nil,
    }
    if s.children and #s.children > 0 then
      local next_parents = vim.deepcopy(parents or {})
      next_parents[#next_parents + 1] = label
      flatten_doc(s.children, uri, out, depth + 1, next_parents)
    end
  end
  return out
end

--- Flatten a DocumentSymbol tree (or flat SymbolInformation list) for
--- the picker.
function M.flatten_document(list, uri)
  return flatten_doc(list, uri, {}, 0, {})
end

function M.flatten_workspace(list)
  local out = {}
  for _, s in ipairs(list or {}) do
    local loc = s.location or {}
    local container = s.container
    if type(container) == 'table' then container = nil end
    out[#out + 1] = {
      name = s.name or '?',
      detail = container or '',
      kind = kind_name(s.kind),
      kind_num = s.kind,
      range = loc.range,
      uri = loc.uri,
      depth = 0,
      parents = {},
      container = container,
    }
  end
  return out
end

local function item_label(it)
  local prefix = it.depth and it.depth > 0 and string.rep('  ', it.depth) or ''
  local s = prefix .. it.name
  if it.detail and it.detail ~= '' then s = s .. '  ' .. it.detail end
  if it.kind and it.kind ~= '' then s = s .. '  [' .. it.kind .. ']' end
  return s
end

local function context_lines(it)
  local utf16 = it.range and it.range.start and it.range.start.character or 0
  _ = utf16
  local line_no = it.range and it.range.start and (it.range.start.line + 1) or nil
  if not line_no then return nil end
  local lines = nil
  local uri = it.uri or ''
  local path = select(2, util.id_and_path(uri))
  if path ~= '' then
    local b = util.buf_for_file(path)
    if b ~= -1 and vim.api.nvim_buf_is_loaded(b) then
      lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
    else
      local text = util.read_file(path)
      if text then lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true }) end
    end
  end
  if not lines then return nil end
  local from = math.max(1, line_no - 2)
  local to = math.min(#lines, line_no + 2)
  local out = {}
  for i = from, to do
    out[#out + 1] = ('%s %4d  %s'):format(i == line_no and '>' or ' ', i, lines[i])
  end
  return out
end

local function preview(it)
  local lines = {
    it.name .. (it.depth and it.depth > 0 and ('  (' .. it.depth .. ' deep)') or ''),
    'kind:    ' .. tostring(it.kind),
  }
  if it.detail and it.detail ~= '' then lines[#lines + 1] = 'detail:  ' .. tostring(it.detail) end
  if it.parents and #it.parents > 0 then
    lines[#lines + 1] = 'inside:  ' .. table.concat(it.parents, ' > ')
  end
  if it.uri then
    local path = select(2, util.id_and_path(it.uri))
    lines[#lines + 1] = 'file:    ' .. (path ~= '' and path or tostring(it.uri))
  end
  if it.range then
    lines[#lines + 1] = ('line:    %d, column %d'):format(
      (it.range.start and it.range.start.line or 0) + 1,
      (it.range.start and it.range.start.character or 0) + 1)
  end
  local ctx = context_lines(it)
  if ctx then
    lines[#lines + 1] = ''
    for _, l in ipairs(ctx) do lines[#lines + 1] = l end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: jump to the symbol'
  return lines
end

local function jump_to(it)
  if not it or not it.range then return end
  local target = it.uri
  if target and target ~= '' then
    local _, path = util.id_and_path(target)
    if target:sub(1, 7) == 'file://' then target = path end
    if target ~= vim.api.nvim_buf_get_name(0) then
      vim.cmd('edit ' .. vim.fn.fnameescape(target))
    end
  end
  local buf = vim.api.nvim_get_current_buf()
  local n = vim.api.nvim_buf_line_count(buf)
  local lnum = math.min(math.max(1, (it.range.start and it.range.start.line or 0) + 1), n)
  local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ''
  local ch = it.range.start and it.range.start.character or 0
  local ok, col = pcall(vim.str_byteindex, line, 'utf-16', ch)
  if not ok or type(col) ~= 'number' then col = ch end
  pcall(vim.api.nvim_win_set_cursor, 0, { lnum, math.max(0, col) })
  pcall(vim.cmd, 'normal! zz')
end

local function filter_items(items, query)
  local terms = {}
  for w in query:lower():gmatch('%S+') do terms[#terms + 1] = w end
  if #terms == 0 then return items end
  local out = {}
  for _, it in ipairs(items) do
    local hay = ((it.name or '') .. '\n' .. (it.detail or '') .. '\n'
      .. table.concat(it.parents or {}, '\n')):lower()
    local ok = true
    for _, w in ipairs(terms) do
      if not hay:find(w, 1, true) then ok = false break end
    end
    if ok then out[#out + 1] = it end
  end
  return out
end

--- `:Wc3Symbols [workspace] [query]`.
function M.open(args)
  if args == nil then args = {} end
  if type(args) == 'string' then
    args = vim.split(trim(args), '%s+')
    if #args == 1 and args[1] == '' then args = {} end
  end
  local workspace, qparts = false, {}
  for _, t in ipairs(args or {}) do
    if t == 'workspace' or t == '--workspace' or t == 'all' then
      workspace = true
    elseif t ~= '' then
      qparts[#qparts + 1] = t
    end
  end
  local query = trim(table.concat(qparts, ' '))
  local buf = vim.api.nvim_get_current_buf()
  local client = client_for(buf)
  if not client then
    return util.notify('WC3: no language server attached to this buffer.', vim.log.levels.WARN)
  end
  local uri = vim.uri_from_bufnr(buf)
  local method, params
  if workspace then
    method = 'workspace/symbol'
    params = { query = query }
  else
    if not require('neowar.lang').supported(vim.bo[buf].filetype) then
      return util.notify('WC3: open a code/map file first (or use :Wc3Symbols workspace).',
        vim.log.levels.WARN)
    end
    method = 'textDocument/documentSymbol'
    params = { textDocument = { uri = uri } }
  end
  client:request(method, params, function(err, result)
    if err then
      return util.error('WC3: symbols: ' .. tostring(type(err) == 'table' and err.message or err))
    end
    local items
    if workspace then
      items = M.flatten_workspace(result)
    else
      items = M.flatten_document(result, uri)
      if query ~= '' then items = filter_items(items, query) end
    end
    if #items == 0 then
      return util.info(workspace
        and ('WC3: no workspace symbols' .. (query ~= '' and (' matching ' .. vim.inspect(query)) or '') .. '.')
        or ('WC3: no document symbols' .. (query ~= '' and (' matching ' .. vim.inspect(query)) or '') .. '.'))
    end
    pick.select(items, {
      prompt = workspace and ('WC3 workspace symbols' .. (query ~= '' and (' — ' .. query) or ''))
        or ('WC3 document symbols — ' .. util.basename(vim.api.nvim_buf_get_name(buf))),
      format_item = item_label,
      preview = preview,
      preview_title = 'Symbol',
    }, function(it)
      if it then jump_to(it) end
    end)
  end, buf)
end

M._preview = preview
M._jump_to = jump_to
M._filter = filter_items

return M
