-- LSP code actions picker (`:Wc3CodeActions`): the fixes and
-- refactorings available at the cursor/selection (plus diagnostic
-- quick fixes in the buffer), previewed and run from Telescope.

local util = require('neowar.util')
local pick = require('neowar.pick')

local M = {}

local function client_for(buf)
  local list = vim.lsp.get_clients({ name = 'neowar', bufnr = buf })
  if #list > 0 then return list[1] end
  list = vim.lsp.get_clients({ name = 'neowar' })
  if #list > 0 then return list[1] end
  pcall(function() require('neowar.lsp').ensure_attached(buf) end)
  list = vim.lsp.get_clients({ name = 'neowar', bufnr = buf })
  return list[1]
end

local function buffer_range(buf, opts)
  opts = opts or {}
  local cur = vim.api.nvim_win_get_cursor(0)
  local cur_line = vim.api.nvim_get_current_buf() == buf and (cur[1] - 1) or 0
  local cur_col = vim.api.nvim_get_current_buf() == buf and cur[2] or 0
  if not opts.range or opts.range == 0 then
    return {
      start = { line = cur_line, character = cur_col },
      ['end'] = { line = cur_line, character = cur_col },
    }
  end
  local l1 = math.max(1, (opts.line1 or (cur_line + 1))) - 1
  local l2 = math.max(1, (opts.line2 or (cur_line + 1))) - 1
  if l2 < l1 then l1, l2 = l2, l1 end
  local sc, ec = 0, nil
  local p1 = vim.fn.getpos("'<")
  local p2 = vim.fn.getpos("'>")
  if p1[2] and p2[2] and (p1[2] - 1) == l1 and (p2[2] - 1) == l2 then
    sc = math.max(0, (p1[3] or 1) - 1)
    ec = math.max(0, (p2[3] or 1) - 1)
  end
  if ec == nil then
    local line = vim.api.nvim_buf_get_lines(buf, l2, l2 + 1, false)[1] or ''
    ec = #line
  end
  if l1 == l2 and ec < sc then sc, ec = ec, sc end
  if l1 < l2 and sc == 0 and ec == 0 then
    -- A linewise selection includes the whole last line.
    local last_line = vim.api.nvim_buf_get_lines(buf, l2, l2 + 1, false)[1] or ''
    ec = #last_line
  end
  return {
    start = { line = l1, character = sc },
    ['end'] = { line = l2, character = ec },
  }
end

M._buffer_range = buffer_range

local function context_diagnostics(buf)
  local out = {}
  for _, d in ipairs(vim.diagnostic.get(buf)) do
    local sl = d.lnum or 0
    local el = (d.end_lnum and d.end_lnum >= 0) and d.end_lnum or sl
    local sc = d.col or 0
    local ec = (d.end_col and d.end_col >= 0) and d.end_col or sc
    out[#out + 1] = {
      range = {
        start = { line = sl, character = sc },
        ['end'] = { line = el, character = ec },
      },
      message = d.message or '',
      severity = d.severity == vim.diagnostic.severity.ERROR and 1 or 2,
      source = d.source,
    }
  end
  return out
end

local function uri_label(uri)
  local _, path = util.id_and_path(uri)
  return path ~= '' and path or tostring(uri)
end

local function action_label(a)
  local s = tostring(a.title or '(untitled)')
  if a.kind and a.kind ~= '' then
    s = s .. '  [' .. tostring(a.kind) .. ']'
  end
  if a.isPreferred then s = s .. '  ★' end
  if a.disabled then
    local why = type(a.disabled) == 'table' and a.disabled.reason or nil
    s = s .. '  (unavailable' .. (why and (' — ' .. tostring(why)) or '') .. ')'
  end
  return s
end

local function action_preview(a)
  local lines = {
    tostring(a.title or '(untitled)'),
    '',
    'kind:      ' .. (a.kind and a.kind ~= '' and tostring(a.kind) or '(none)'),
  }
  if a.isPreferred then lines[#lines + 1] = 'preferred: yes' end
  if a.disabled then
    local why = type(a.disabled) == 'table' and a.disabled.reason or nil
    lines[#lines + 1] = 'unavailable: ' .. tostring(why or 'yes')
  end
  if a.edit then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Edit:'
    local changes = a.edit.changes or {}
    for uri, edits in pairs(changes) do
      lines[#lines + 1] = ('  %s — %d edit(s)'):format(uri_label(uri), #(edits or {}))
      for i = 1, math.min(#(edits or {}), 3) do
        local e = edits[i]
        local r = e.range or {}
        local sl = r.start and r.start.line or 0
        local sc = r.start and r.start.character or 0
        local el = r['end'] and r['end'].line or sl
        local ec = r['end'] and r['end'].character or sc
        local nt = tostring(e.newText or ''):gsub('\n', '\\n')
        if #nt > 80 then nt = nt:sub(1, 80) .. '…' end
        lines[#lines + 1] = ('    %d:%d-%d:%d → %s'):format(sl + 1, sc + 1, el + 1, ec + 1, nt)
      end
    end
  end
  if a.command then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Command: ' .. tostring(a.command.command or a.command.title or '?')
    if a.command.arguments then
      local js = vim.json.encode(a.command.arguments)
      if #js > 120 then js = js:sub(1, 120) .. '…' end
      lines[#lines + 1] = 'Args:    ' .. js
    end
  end
  if type(a.diagnostics) == 'table' and #a.diagnostics > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = ('Diagnostics (%d):'):format(#a.diagnostics)
    for _, d in ipairs(a.diagnostics) do
      lines[#lines + 1] = '  ' .. tostring(d.message or '')
    end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = a.disabled and '(unavailable)' or 'Enter: run this code action'
  return lines
end

--- Run one LSP CodeAction (workspace edit and/or command). Returns
--- true when something was run.
function M.execute_action(a)
  if type(a) ~= 'table' then return false end
  if a.disabled then
    local why = type(a.disabled) == 'table' and a.disabled.reason or 'unavailable'
    util.notify('WC3: code action unavailable: ' .. tostring(why), vim.log.levels.WARN)
    return false
  end
  local did = false
  if a.edit then
    local ok, err = pcall(vim.lsp.util.apply_workspace_edit, a.edit, 'utf-16')
    if not ok then
      util.error('WC3: code action edit failed: ' .. tostring(err))
      return false
    end
    did = true
  end
  if a.command then
    local name = a.command.command
    if type(name) == 'string' and name ~= '' then
      local handlers = require('neowar.lsp').client_commands
      local h = handlers[name]
      if h and h.execute then
        local ok, err = pcall(h.execute, {
          command = name, arguments = a.command.arguments or {},
        })
        if not ok then
          util.error('WC3: code action command failed: ' .. tostring(err))
          return did
        end
        did = true
      else
        util.error('WC3: unknown code action command ' .. name)
        return did
      end
    end
  end
  if did then util.info('WC3: ' .. tostring(a.title or 'code action')) end
  return did
end

local function fetch(buf, opts)
  local client = client_for(buf)
  if not client then
    return util.notify('WC3: no language server attached to this buffer.', vim.log.levels.WARN)
  end
  local uri = vim.uri_from_bufnr(buf)
  local range = buffer_range(buf, opts)
  local params = {
    textDocument = { uri = uri },
    range = range,
    context = {
      diagnostics = context_diagnostics(buf),
      triggerKind = 1,
    },
  }
  client:request('textDocument/codeAction', params, function(err, result)
    if err then
      return util.error('WC3: code actions: ' .. tostring(type(err) == 'table' and err.message or err))
    end
    local actions = {}
    for _, a in ipairs(result or {}) do
      if type(a) == 'table' and type(a.title) == 'string' then
        actions[#actions + 1] = a
      end
    end
    if #actions == 0 then
      return util.info('WC3: no code actions at the cursor/selection.')
    end
    pick.select(actions, {
      prompt = ('WC3 code actions — %s'):format(util.basename(vim.api.nvim_buf_get_name(buf))),
      format_item = action_label,
      preview = action_preview,
      preview_title = 'Code action',
    }, function(a)
      if a then M.execute_action(a) end
    end)
  end, buf)
end

--- `:Wc3CodeActions` (with a visual/line range `range`: true).
function M.open(opts)
  opts = opts or {}
  if type(opts) ~= 'table' then opts = {} end
  fetch(vim.api.nvim_get_current_buf(), opts)
end

M._fetch = fetch
M._action_label = action_label
M._action_preview = action_preview
M._context_diagnostics = context_diagnostics

return M
