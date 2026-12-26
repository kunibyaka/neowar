-- The object editor's fields as a buffer (`:Wc3ObjectEditor`): one
-- object of an object file's text form (`war3map.w3u`, `.w3a`, ... as
-- the binary-as-text buffer shows it), its `key=value` fields listed;
-- every edit is applied to the text buffer, so undo, save (back into the
-- binary) and the text view keep working. The TUI form of the extension's
-- Object Editor webview, one object at a time.
--
-- Keys in the fields buffer: <CR>/e edit value, a add field, d delete
-- field, r rename the rawcode, t go to the text, g refresh, q close.

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local sections = require('neowar.sections')

local pick = require('neowar.pick')

local M = {}

local Q = protocol.QUERY

local OBJECT_EXTS = {
  w3a = 'ability', w3b = 'buff', w3d = 'doodad', w3h = 'destructable',
  w3q = 'upgrade', w3t = 'item', w3u = 'unit', w3o = 'objects',
}

local states = {} -- view bufnr -> state

local ns = vim.api.nvim_create_namespace('neowar-objfields')

local function km(group, name, default)
  return require('neowar.config').key(group, name, default)
end


local function ensure_server()
  if server.is_running() then return true end
  local ok, reason = server.ensure()
  if not ok then
    util.error('neowar: ' .. (reason or 'cannot start wc3 server'))
    return false
  end
  return true
end

local function doc_id(buf)
  local id, path = util.id_and_path(vim.api.nvim_buf_get_name(buf))
  return id, path
end

local function src_lines(st)
  return vim.api.nvim_buf_get_lines(st.src_buf, 0, -1, false)
end

local function set_src(st, first, last, replacement)
  vim.api.nvim_buf_set_lines(st.src_buf, first, last, false, replacement)
end

--- The object's section in the source as it is now (by rawcode).
local function find_section(st)
  for _, s in ipairs(sections.parse(src_lines(st))) do
    if s.header == st.code and #s.header == 4 then return s end
  end
  return nil
end

local function render(st)
  if not vim.api.nvim_buf_is_valid(st.buf) then return st end
  local s = find_section(st)
  if not s then
    vim.bo[st.buf].modifiable = true
    vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, {
      ('-- object %s is no longer in the file'):format(st.code),
      '-- q closes this view',
    })
    vim.bo[st.buf].modifiable = false
    st.fields = {}
    return st
  end
  st.section = s
  st.fields = s.fields
  local lines = {
    ('Object %s (%s) in %s'):format(st.code, st.kind or '?', util.basename(st.src_path)),
  }
  for i, f in ipairs(s.fields) do
    lines[#lines + 1] = ('%3d  %s = %s'):format(i, f.key, f.value)
  end
  if #s.fields == 0 then lines[#lines + 1] = '  (no fields)' end
  lines[#lines + 1] = ''
  lines[#lines + 1] = '<CR>/e edit  a add  d delete  r rename  t text  g refresh  q close'
  vim.bo[st.buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
  vim.bo[st.buf].modifiable = false
  vim.bo[st.buf].modified = false
  vim.api.nvim_buf_clear_namespace(st.buf, ns, 0, -1)
  pcall(vim.api.nvim_buf_add_highlight, st.buf, ns, 'Title', 0, 0, -1)
  pcall(vim.api.nvim_buf_add_highlight, st.buf, ns, 'Comment', #lines - 1, 0, -1)
  return st
end

local function refresh(st)
  if vim.api.nvim_buf_is_valid(st.src_buf) then render(st) end
end

local function cur_field(st)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  return st.fields[row - 1] -- line 1 is the title
end

--- Field names the server completes at the section's start.
local function field_names(st, cb)
  local id = st.src_id
  local line = st.section and (st.section.start - 1) or 0
  require('neowar.lsp').ensure_attached(st.src_buf)
  server.query(Q.COMPLETION, id, line, 0, '', 5000, function(answer)
    local out = {}
    for _, l in ipairs(answer and answer.locations or {}) do
      if type(l.name) == 'string' and l.name ~= '' then out[#out + 1] = l.name end
    end
    cb(out)
  end)
end

local function edit_value(st, f)
  vim.ui.input({ prompt = f.key .. ' = ', default = f.value }, function(value)
    if value == nil or value == f.value then return end
    if not vim.api.nvim_buf_is_valid(st.src_buf) then return end
    set_src(st, f.line - 1, f.line, { f.key .. '=' .. value })
    refresh(st)
  end)
end

local function delete_field(st, f)
  if not vim.api.nvim_buf_is_valid(st.src_buf) then return end
  set_src(st, f.line - 1, f.line, {})
  refresh(st)
  util.info('WC3: ' .. f.key .. ' removed')
end

--- Add `key=value`: the key from the server's completions, the value
--- from the completions at the new `key=` when there are any.
local function add_field(st)
  if not st.section then return end
  field_names(st, function(names)
    vim.ui.input({
      prompt = 'Field key: ',
      completion = function(arglead)
        local out = {}
        for _, n in ipairs(names) do
          if n:sub(1, #arglead) == arglead then out[#out + 1] = n end
        end
        return out
      end,
    }, function(key)
      if not key or key == '' then return end
      local s = find_section(st)
      if not s then return end
      local at = s.finish
      set_src(st, at, at, { key .. '=' })
      refresh(st)
      local line = at -- 0-based line of the inserted text is `at`
      local col = #key + 1
      server.query(Q.COMPLETION, st.src_id, line, col, '', 5000, function(answer)
        local values = {}
        for _, l in ipairs(answer and answer.locations or {}) do
          if type(l.name) == 'string' and l.name ~= '' then values[#values + 1] = l.name end
        end
        local function set(v)
          if not vim.api.nvim_buf_is_valid(st.src_buf) then return end
          set_src(st, line, line + 1, { key .. '=' .. v })
          refresh(st)
          util.info('WC3: ' .. key .. ' added')
        end
        if #values == 0 then
          vim.ui.input({ prompt = key .. ' = ' }, function(v)
            if v == nil then
              -- Cancelled: take the half-made field out again.
              if vim.api.nvim_buf_is_valid(st.src_buf) then
                set_src(st, line, line + 1, {})
                refresh(st)
              end
              return
            end
            set(v)
          end)
        else
          pick.select(values, { prompt = key .. ' =' }, function(v)
            if v ~= nil then set(v) end
          end)
        end
      end)
    end)
  end)
end

local function rename_object(st)
  vim.ui.input({ prompt = 'Rawcode: ', default = st.code }, function(code)
    if not code or code == st.code then return end
    if #code ~= 4 then return util.notify('WC3: a rawcode is 4 characters.', vim.log.levels.WARN) end
    local s = find_section(st)
    if not s then return end
    for _, x in ipairs(sections.parse(src_lines(st))) do
      if x.header == code then
        return util.notify('WC3: ' .. code .. ' is already in this file.', vim.log.levels.WARN)
      end
    end
    set_src(st, s.start - 1, s.start, { '[' .. code .. ']' })
    st.code = code
    pcall(vim.api.nvim_buf_set_name, st.buf, ('wc3field://%s#%s'):format(st.src_path, code))
    refresh(st)
    util.info('WC3: renamed to ' .. code)
  end)
end

local function goto_text(st)
  local s = find_section(st)
  local win = vim.fn.bufwinid(st.src_buf)
  if win == -1 then
    vim.cmd('split')
    vim.api.nvim_win_set_buf(0, st.src_buf)
    win = vim.api.nvim_get_current_win()
  else
    vim.api.nvim_set_current_win(win)
  end
  if s then pcall(vim.api.nvim_win_set_cursor, win, { s.start, 0 }) end
end

local function close_view(st)
  for _, win in ipairs(vim.fn.win_findbuf(st.buf)) do
    pcall(vim.api.nvim_win_close, win, true)
  end
  states[st.buf] = nil
end

local function bind_keys(st)
  local buf = st.buf
  local function map(lhs, fn)
    if not lhs then return end
    vim.keymap.set({ 'n', 'x' }, lhs, function()
      if vim.api.nvim_buf_is_valid(buf) then fn() end
    end, { buffer = buf, nowait = true, silent = true })
  end
  local edit = function()
    local f = cur_field(st)
    if f then edit_value(st, f) end
  end
  map(km('objeditor', 'edit', '<CR>'), edit)
  map(km('objeditor', 'edit_alt', 'e'), edit)
  map(km('objeditor', 'add', 'a'), function() add_field(st) end)
  map(km('objeditor', 'delete', 'd'), function()
    local f = cur_field(st)
    if f then delete_field(st, f) end
  end)
  map(km('objeditor', 'rename', 'r'), function() rename_object(st) end)
  map(km('objeditor', 'text', 't'), function() goto_text(st) end)
  map(km('objeditor', 'refresh', 'g'), function() refresh(st) end)
  local close = km('objeditor', 'close', 'q')
  if close then
    vim.keymap.set('n', close, function() close_view(st) end,
      { buffer = buf, nowait = true, silent = true })
  end
end

--- Open the field editor of one object of `path` (default: the current
--- object text buffer). `code` picks the object (asked when absent).
function M.open(arg, code)
  if not ensure_server() then return end
  local src_buf
  if arg and arg.path and arg.path ~= '' then
    vim.cmd.edit(vim.fn.fnameescape(arg.path))
    src_buf = vim.api.nvim_get_current_buf()
  else
    src_buf = vim.api.nvim_get_current_buf()
  end
  local src_id, src_path = doc_id(src_buf)
  if src_path == '' or not OBJECT_EXTS[util.ext_of(src_path)] then
    return util.notify('WC3: open an object file (.w3u/.w3a/.w3t/...) first.',
      vim.log.levels.WARN)
  end
  local kind = OBJECT_EXTS[util.ext_of(src_path)]
  local list = sections.parse(vim.api.nvim_buf_get_lines(src_buf, 0, -1, false))
  local objects = {}
  for _, s in ipairs(list) do
    if #s.header == 4 then objects[#objects + 1] = s end
  end
  if #objects == 0 then
    return util.notify('WC3: no objects in this file (make one: :Wc3ObjectNew).',
      vim.log.levels.WARN)
  end
  local function open_for(chosen)
    local st = {
      src_buf = src_buf, src_id = src_id, src_path = src_path,
      code = chosen.header, kind = kind,
    }
    local view_name = ('wc3field://%s#%s'):format(src_path, st.code)
    local existing = vim.fn.bufnr(view_name)
    if existing ~= -1 and states[existing] then
      local win = vim.fn.bufwinid(existing)
      if win ~= -1 then vim.api.nvim_set_current_win(win) end
      return existing
    end
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, view_name)
    vim.bo[buf].buftype = 'nofile'
    vim.bo[buf].bufhidden = 'hide'
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = 'text'
    st.buf = buf
    states[buf] = st
    vim.api.nvim_create_autocmd('BufWipeout', {
      buffer = buf,
      callback = function() states[buf] = nil end,
    })
    local refresh_debounced = util.debounce(300, function()
      if vim.api.nvim_buf_is_valid(buf) then refresh(st) end
    end)
    vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
      buffer = src_buf,
      callback = refresh_debounced,
    })
    bind_keys(st)
    vim.cmd('vsplit')
    vim.api.nvim_win_set_buf(0, buf)
    render(st)
    return buf
  end
  if code and code ~= '' then
    for _, s in ipairs(objects) do
      if s.header == code then return open_for(s) end
    end
    return util.notify('WC3: no object ' .. code .. ' in ' .. util.basename(src_path),
      vim.log.levels.WARN)
  end
  local objbrowser = require('neowar.objbrowser')
  objbrowser.resolve(src_path, vim.tbl_map(function(s) return s.header end, objects),
    function(names)
      local items = {}
      for _, s in ipairs(objects) do
        local r = names[s.header]
        items[#items + 1] = ('%s  %s (%s)'):format(s.header,
          (r and r.name) or (sections.field(s, '_parent') or {}).value or '(unnamed)',
          (r and r.kind) or kind)
      end
      pick.select(items, { prompt = 'WC3 ' .. kind .. ' objects — edit:' }, function(picked)
        if not picked then return end
        for i, s in ipairs(objects) do
          if items[i] == picked then return open_for(s) end
        end
      end)
    end)
end

M._states = states

return M
