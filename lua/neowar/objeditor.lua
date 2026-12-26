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
local ui = require('neowar.ui')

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
  local lines, marks = {}, {}
  local header = ('◇ %s  %s  —  %s'):format(
    st.code, st.kind or 'object', util.basename(st.src_path))
  lines[1] = header
  marks[#marks + 1] = { 0, ui.hl.accent, 0, #header }
  local max_key = 0
  for _, f in ipairs(s.fields) do
    if #f.key > max_key then max_key = #f.key end
  end
  for _, f in ipairs(s.fields) do
    local pad = string.rep(' ', max_key - #f.key)
    local line = ('  %s%s = %s'):format(f.key, pad, f.value)
    local lnum = #lines + 1
    lines[lnum] = line
    local l0 = lnum - 1
    local ks = 2
    local ke = ks + #f.key
    marks[#marks + 1] = { l0, ui.hl.label, ks, ke }
    local es = ke + #pad
    marks[#marks + 1] = { l0, ui.hl.muted, es, es + 3 }
    marks[#marks + 1] = { l0, ui.hl.value, es + 3, #line }
  end
  if #s.fields == 0 then
    lines[#lines + 1] = '  (no fields)'
    marks[#marks + 1] = { #lines - 1, ui.hl.muted, 0, #lines[#lines] }
  end
  lines[#lines + 1] = ''
  local footer = '  <CR> edit   a add   d delete   r rename   g refresh   t text   q close'
  lines[#lines + 1] = footer
  local f0 = #lines - 1
  marks[#marks + 1] = { f0, ui.hl.muted, 0, #footer }
  local col = 1
  for _, tok in ipairs({ '<CR>', 'a', 'd', 'r', 'g', 't', 'q' }) do
    local s0, e0 = footer:find(tok, col, true)
    if s0 then
      marks[#marks + 1] = { f0, ui.hl.key, s0 - 1, e0 }
      col = e0 + 1
    end
  end
  vim.bo[st.buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
  vim.bo[st.buf].modifiable = false
  vim.bo[st.buf].modified = false
  vim.api.nvim_buf_clear_namespace(st.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_add_highlight, st.buf, ns, m[2], m[1], m[3], m[4])
  end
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

local function popup_win(st)
  local win = vim.fn.bufwinid(st.buf)
  if win ~= -1 and vim.api.nvim_win_is_valid(win) then return win end
  return vim.api.nvim_get_current_win()
end

local function edit_value(st, f)
  ui.input_at(popup_win(st), {
    title = f.key .. ' =',
    default = f.value,
    width = math.max(40, #f.key + #f.value + 12),
  }, function(value)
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
  local function proceed(key)
    key = (key or ''):match('^%s*(.-)%s*$') or ''
    if key == '' then return end
    local s = find_section(st)
    if not s then return end
    local at = s.finish
    set_src(st, at, at, { key .. '=' })
    refresh(st)
    local line = at
    local col = #key + 1
    local function drop_half()
      if vim.api.nvim_buf_is_valid(st.src_buf) then
        set_src(st, line, line + 1, {})
        refresh(st)
      end
    end
    local function set(v)
      if not vim.api.nvim_buf_is_valid(st.src_buf) then return end
      set_src(st, line, line + 1, { key .. '=' .. v })
      refresh(st)
      util.info('WC3: ' .. key .. ' added')
    end
    local win = popup_win(st)
    local function ask_value(values)
      if #values == 0 then
        return ui.input_at(win, { title = key .. ' =', default = '' }, function(v)
          if v == nil then return drop_half() end
          set(v)
        end)
      end
      local items = {}
      for _, v in ipairs(values) do items[#items + 1] = v end
      items[#items + 1] = {
        label = '(type a value…)', value = '__type__', desc = 'not in the list',
      }
      ui.choice_at(win, { title = key .. ' =', items = items }, function(v)
        if v == nil then return drop_half() end
        if v == '__type__' then
          return ui.input_at(win, { title = key .. ' =', default = '' }, function(v2)
            if v2 == nil then return drop_half() end
            set(v2)
          end)
        end
        set(v)
      end)
    end
    server.query(Q.COMPLETION, st.src_id, line, col, '', 5000, function(answer)
      local values = {}
      for _, l in ipairs(answer and answer.locations or {}) do
        if type(l.name) == 'string' and l.name ~= '' then values[#values + 1] = l.name end
      end
      ask_value(values)
    end)
  end
  field_names(st, function(names)
    local win = popup_win(st)
    if #names > 0 then
      local items = {}
      for _, n in ipairs(names) do items[#items + 1] = n end
      items[#items + 1] = {
        label = '(type a key…)', value = '__type__', desc = 'not in the list',
      }
      ui.choice_at(win, { title = 'Field key', items = items }, function(v)
        if v == nil then return end
        if v == '__type__' then
          return ui.input_at(win, { title = 'Field key', default = '' }, function(k)
            if k ~= nil then proceed(k) end
          end)
        end
        proceed(v)
      end)
    else
      ui.input_at(win, { title = 'Field key', default = '' }, function(k)
        if k ~= nil then proceed(k) end
      end)
    end
  end)
end

local function rename_object(st)
  ui.input_at(popup_win(st), {
    title = 'Rawcode', default = st.code, width = 30,
  }, function(code)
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
  if st.target_win and vim.api.nvim_win_is_valid(st.target_win)
    and vim.api.nvim_win_get_buf(st.target_win) == st.buf then
    local prev = st.prev_buf
    if prev and vim.api.nvim_buf_is_valid(prev) and vim.api.nvim_buf_is_loaded(prev) then
      vim.api.nvim_win_set_buf(st.target_win, prev)
    else
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if b ~= st.buf and vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_is_loaded(b)
          and vim.bo[b].buflisted then
          vim.api.nvim_win_set_buf(st.target_win, b)
          break
        end
      end
    end
    if vim.api.nvim_buf_is_valid(st.buf) then
      pcall(vim.api.nvim_buf_delete, st.buf, { force = true })
    end
    states[st.buf] = nil
    return
  end
  for _, win in ipairs(vim.fn.win_findbuf(st.buf)) do
    pcall(vim.api.nvim_win_close, win, true)
  end
  if vim.api.nvim_buf_is_valid(st.buf) then
    pcall(vim.api.nvim_buf_delete, st.buf, { force = true })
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
  vim.keymap.set('n', '<2-LeftMouse>', function()
    local p = vim.fn.getmousepos()
    if not p or p.winid ~= vim.api.nvim_get_current_win() or not p.line or p.line <= 0 then return end
    vim.api.nvim_win_set_cursor(0, { p.line, 0 })
    local f = cur_field(st)
    if f then edit_value(st, f) end
  end, { buffer = buf, nowait = true, silent = true })
end

local function place_view(buf, placement)
  local target = placement and placement.target_win
  if target and vim.api.nvim_win_is_valid(target) then
    vim.api.nvim_win_set_buf(target, buf)
    if placement.enter ~= false then vim.api.nvim_set_current_win(target) end
    return
  end
  local anchor = placement and placement.anchor_win
  local panel = placement and placement.panel and anchor and vim.api.nvim_win_is_valid(anchor)
  if panel then
    vim.api.nvim_set_current_win(anchor)
    vim.cmd('vsplit')
    vim.api.nvim_win_set_buf(0, buf)
    local width = placement.width or math.min(60, math.max(30, math.floor(vim.o.columns * 0.4)))
    pcall(vim.api.nvim_win_set_width, 0, width)
    if placement.enter == false then vim.api.nvim_set_current_win(anchor) end
  else
    vim.cmd('vsplit')
    vim.api.nvim_win_set_buf(0, buf)
  end
end

local function open_view(src_buf, src_id, src_path, kind, chosen, placement)
  local st = {
    src_buf = src_buf, src_id = src_id, src_path = src_path,
    code = chosen.header, kind = kind,
    target_win = placement and placement.target_win,
    prev_buf = placement and placement.target_win
      and vim.api.nvim_win_is_valid(placement.target_win)
      and vim.api.nvim_win_get_buf(placement.target_win) or nil,
  }
  local view_name = ('wc3field://%s#%s'):format(src_path, st.code)
  local existing = -1
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b) == view_name then
      existing = b
      break
    end
  end
  if existing ~= -1 and states[existing] then
    local win = vim.fn.bufwinid(existing)
    if win ~= -1 then
      if not (placement and placement.enter == false) then
        vim.api.nvim_set_current_win(win)
      end
      return existing
    end
    place_view(existing, placement)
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
  place_view(buf, placement)
  render(st)
  return buf
end

local function open_code_or_pick(src_buf, src_id, src_path, kind, objects, code, placement)
  if code and code ~= '' then
    for _, s in ipairs(objects) do
      if s.header == code then
        return open_view(src_buf, src_id, src_path, kind, s, placement)
      end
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
          if items[i] == picked then
            return open_view(src_buf, src_id, src_path, kind, s, placement)
          end
        end
      end)
    end)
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
  return open_code_or_pick(src_buf, src_id, src_path, kind, objects, code, nil)
end

--- Open the field editor as a panel beside `opts.anchor_win` (the hub
--- embeds it): `source` is `{file=}`, `{inner=, archive=}` or
--- `{uri=}`; `code` picks the object (asked when absent). The source
--- binary-as-text buffer is loaded hidden, without replacing the
--- anchor window's buffer. Returns the fields buffer.
function M.open_panel(source, code, opts)
  if not ensure_server() then return nil end
  opts = opts or {}
  source = source or {}
  local file = source.file or opts.path
  local inner = source.inner
  local uri = source.uri
  if not uri or uri == '' then
    if inner and inner ~= '' then
      uri = 'wc3map://' .. inner
    elseif file and file ~= '' then
      uri = file
    end
  end
  if not uri or uri == '' then return nil end
  local want_path = inner or file
  local src_buf = nil
  if want_path and want_path ~= '' then
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_is_loaded(b) then
        local _, p = doc_id(b)
        if p == want_path then src_buf = b break end
      end
    end
  end
  if not src_buf then
    local existing = vim.fn.bufnr(uri)
    if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
      src_buf = existing
      if not vim.api.nvim_buf_is_loaded(src_buf) then vim.fn.bufload(src_buf) end
    else
      local okb, b = pcall(vim.fn.bufadd, uri)
      if not okb or b == -1 then
        return util.notify('WC3: cannot open ' .. tostring(uri), vim.log.levels.WARN)
      end
      src_buf = b
      vim.fn.bufload(src_buf)
    end
  end
  if not src_buf or src_buf == -1 or not vim.api.nvim_buf_is_valid(src_buf) then
    return util.notify('WC3: cannot open ' .. tostring(uri), vim.log.levels.WARN)
  end
  local src_id, src_path = doc_id(src_buf)
  if src_path == '' or not OBJECT_EXTS[util.ext_of(src_path)] then
    return util.notify('WC3: not an object file: ' .. tostring(src_path), vim.log.levels.WARN)
  end
  local kind = OBJECT_EXTS[util.ext_of(src_path)]
  local list = sections.parse(vim.api.nvim_buf_get_lines(src_buf, 0, -1, false))
  local objects = {}
  for _, s in ipairs(list) do
    if #s.header == 4 then objects[#objects + 1] = s end
  end
  if #objects == 0 then
    return util.notify('WC3: no objects in ' .. util.basename(src_path), vim.log.levels.WARN)
  end
  local anchor = opts.anchor_win
  if not (anchor and vim.api.nvim_win_is_valid(anchor)) then
    anchor = vim.api.nvim_get_current_win()
  end
  local placement = {
    panel = not (opts.target_win and vim.api.nvim_win_is_valid(opts.target_win)),
    anchor_win = anchor, target_win = opts.target_win,
    width = opts.width, enter = opts.enter,
  }
  return open_code_or_pick(src_buf, src_id, src_path, kind, objects,
    code or source.code, placement)
end

M._states = states

return M
