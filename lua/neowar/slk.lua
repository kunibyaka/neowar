-- The SLK table as a buffer (`:Wc3SlkTable`): the sheet the server
-- reads (`QUERY.SLK_TABLE`) drawn as an aligned grid; editing a cell
-- asks the server for the text edits (`QUERY.SLK_SET_CELL`) and applies
-- them to the `.slk` text buffer, so undo/save and the text view keep
-- working — the TUI form of the extension's canvas table.
--
-- Keys in the table buffer: <CR>/i/e edit cell, d delete (clear) cell,
-- t go to the text, q close. The cursor cell is highlighted.

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')

local M = {}

local states = {} -- view bufnr -> state

local ns = vim.api.nvim_create_namespace('neowar-slk')

local function km(group, name, default)
  return require('neowar.config').key(group, name, default)
end


local function col_letter(c)
  local s = ''
  while c > 0 do
    local m = (c - 1) % 26
    s = string.char(65 + m) .. s
    c = math.floor((c - 1) / 26)
  end
  return s
end

local function cell_at(st, row, col)
  return st.cells[row .. ',' .. col]
end

local function render(st)
  if not vim.api.nvim_buf_is_valid(st.buf) then return st end
  local data = st.data
  local rows, cols = data.rows or 0, data.cols or 0
  local cells = {}
  local widths = {}
  for c = 1, cols do widths[c] = math.max(#col_letter(c), 6) end
  for _, cell in ipairs(data.cells or {}) do
    local r, c, kind, text = cell[1], cell[2], cell[3], cell[4]
    cells[r .. ',' .. c] = { row = r, col = c, kind = kind, text = text, comment = cell[5], formula = cell[6] }
    local w = vim.fn.strdisplaywidth(text or '')
    if w > widths[c] then widths[c] = math.min(w, 28) end
  end
  st.cells = cells
  st.widths = widths

  local lines = {}
  local title = ('SLK %s — %d×%d'):format(util.basename(st.src_path), rows, cols)
  if data.errors and data.errors > 0 then
    title = title .. (' (%d parse errors)'):format(data.errors)
  end
  lines[#lines + 1] = title
  local header = '     '
  local starts = {}
  local at = #header
  for c = 1, cols do
    starts[c] = at
    local label = col_letter(c)
    header = header .. label .. string.rep(' ', widths[c] - #label) .. ' '
    at = at + widths[c] + 1
  end
  st.starts = starts
  lines[#lines + 1] = header
  for r = 1, rows do
    local line = ('%4d '):format(r)
    for c = 1, cols do
      local cell = cells[r .. ',' .. c]
      local text = cell and cell.text or ''
      local w = vim.fn.strdisplaywidth(text)
      local shown = text
      if w > widths[c] then
        shown = vim.fn.strpart(text, 0, widths[c])
        -- strpart is by bytes; a multi-byte cut may split a char, which
        -- only affects display (the real text is in the .slk buffer).
        w = vim.fn.strdisplaywidth(shown)
      end
      if cell and cell.kind == 'n' then
        shown = string.rep(' ', widths[c] - w) .. shown
      else
        shown = shown .. string.rep(' ', widths[c] - w)
      end
      line = line .. shown .. ' '
    end
    lines[#lines + 1] = line
  end
  st.line_count = #lines

  local buf = st.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, { end_line = 0, end_col = #lines[1], hl_group = 'Title' })
  vim.api.nvim_buf_set_extmark(buf, ns, 1, 0, { end_line = 1, end_col = #lines[2], hl_group = 'Label' })
  return st
end

local function cursor_cell(st)
  if not st.starts then return 1, 1 end
  local pos = vim.api.nvim_win_get_cursor(0)
  local row = pos[1] - 2 -- lines: title, header, then rows from 1
  if row < 1 then row = 1 end
  local col = 1
  for c = 1, (st.data.cols or 0) do
    local start = st.starts[c]
    if pos[2] >= start and (c == (st.data.cols or 0) or pos[2] < st.starts[c + 1]) then
      col = c
      break
    end
    col = c
  end
  return row, col
end

local function highlight_cursor(st)
  local buf = st.buf
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local row, col = cursor_cell(st)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, { end_line = 0, end_col = #(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ''), hl_group = 'Title' })
  local start = st.starts[col] or 5
  local line_no = row + 1
  if line_no < vim.api.nvim_buf_line_count(buf) then
    vim.api.nvim_buf_set_extmark(buf, ns, line_no, start, {
      end_line = line_no, end_col = start + (st.widths[col] or 6), hl_group = 'IncSearch',
    })
  end
end

local function refresh(st)
  if not vim.api.nvim_buf_is_valid(st.buf) then return end
  require('neowar.lsp').ensure_attached(st.src_buf)
  server.query(protocol.QUERY.SLK_TABLE, st.src_id, 0, 0, '', nil, function(answer)
    if not vim.api.nvim_buf_is_valid(st.buf) then return end
    if not answer or not answer.text or answer.text == '' then
      util.error('WC3: the language server did not answer.')
      return
    end
    local ok, decoded = pcall(vim.json.decode, answer.text)
    if not ok or type(decoded) ~= 'table' then
      return util.error('WC3: bad SLK table answer.')
    end
    st.data = decoded
    render(st)
    highlight_cursor(st)
    -- Keep the cursor on its cell.
    if st.want_row and st.want_col then
      local line = st.want_row + 2
      local col = st.starts[st.want_col] or 5
      if line <= vim.api.nvim_buf_line_count(st.buf) then
        local win = vim.fn.bufwinid(st.buf)
        if win ~= -1 then
          pcall(vim.api.nvim_win_set_cursor, win, { line, col })
        end
      end
      st.want_row, st.want_col = nil, nil
    end
  end)
end

local function edit_cell(st, row, col, clear)
  local cell = cell_at(st, row, col)
  local current = cell and cell.text or ''
  st.want_row, st.want_col = row, col
  local function apply(input)
    server.query(protocol.QUERY.SLK_SET_CELL, st.src_id, row, col, input, nil, function(answer)
      if answer and answer.text and answer.text ~= '' then
        local ok, edits = pcall(vim.json.decode, answer.text)
        if ok and type(edits) == 'table' and #edits > 0 then
          util.apply_edits_to_buffer(st.src_buf, edits)
        end
      end
      refresh(st)
    end)
  end
  if clear then
    return apply('')
  end
  vim.ui.input({
    prompt = ('%s%d (%s): '):format(col_letter(col), row, cell and cell.kind or ''),
    default = current,
  }, function(input)
    if input == nil then st.want_row, st.want_col = nil, nil return end
    apply(input)
  end)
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
      local row, col = cursor_cell(st)
      fn(row, col)
    end, { buffer = buf, nowait = true, silent = true })
  end
  map(km('slk', 'edit', '<CR>'), function(r, c) edit_cell(st, r, c, false) end)
  map(km('slk', 'edit_insert', 'i'), function(r, c) edit_cell(st, r, c, false) end)
  map(km('slk', 'edit_alt', 'e'), function(r, c) edit_cell(st, r, c, false) end)
  map(km('slk', 'delete', 'd'), function(r, c) edit_cell(st, r, c, true) end)
  local text = km('slk', 'text', 't')
  if text then
    vim.keymap.set('n', text, function()
      local win = vim.fn.bufwinid(st.src_buf)
      if win ~= -1 then
        vim.api.nvim_set_current_win(win)
      else
        vim.cmd('split')
        vim.api.nvim_win_set_buf(0, st.src_buf)
      end
    end, { buffer = buf, nowait = true, silent = true })
  end
  local close = km('slk', 'close', 'q')
  if close then
    vim.keymap.set('n', close, function() close_view(st) end,
      { buffer = buf, nowait = true, silent = true })
  end
  vim.api.nvim_create_autocmd('CursorMoved', {
    buffer = buf,
    callback = function() highlight_cursor(st) end,
  })
end

--- Open the SLK table of `path` (default: the current buffer's file).
function M.open(arg)
  local src_buf, src_path
  if arg and arg.path and arg.path ~= '' then
    src_path = vim.fn.expand(arg.path)
    local buf = util.buf_for_file(src_path)
    if buf == -1 then
      vim.cmd.edit(vim.fn.fnameescape(src_path))
      buf = vim.api.nvim_get_current_buf()
    end
    src_buf = buf
  else
    src_buf = vim.api.nvim_get_current_buf()
    local name = vim.api.nvim_buf_get_name(src_buf)
    _, src_path = util.id_and_path(name)
    if src_path == '' or util.ext_of(src_path) ~= 'slk' then
      return util.notify('WC3: open a .slk file first (or :Wc3SlkTable <file>).', vim.log.levels.WARN)
    end
  end

  local view_name = 'wc3slk://' .. src_path
  local existing = vim.fn.bufnr(view_name)
  if existing ~= -1 and states[existing] then
    local win = vim.fn.bufwinid(existing)
    if win ~= -1 then
      vim.api.nvim_set_current_win(win)
    else
      vim.cmd('vsplit')
      vim.api.nvim_win_set_buf(0, existing)
    end
    return existing
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, view_name)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = 'text'

  local src_name = vim.api.nvim_buf_get_name(src_buf)
  local st = {
    buf = buf,
    src_buf = src_buf,
    src_path = src_path,
    src_id = util.id_and_path(src_name),
    data = { rows = 0, cols = 0, cells = {} },
    cells = {},
    widths = {},
    starts = {},
  }
  states[buf] = st
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    callback = function() states[buf] = nil end,
  })
  -- Follow the text as typed.
  local refresh_debounced = util.debounce(300, function()
    if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_valid(src_buf) then
      refresh(st)
    end
  end)
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = src_buf,
    callback = refresh_debounced,
  })

  bind_keys(st)
  vim.cmd('vsplit')
  vim.api.nvim_win_set_buf(0, buf)
  refresh(st)
  return buf
end

M._states = states

return M
