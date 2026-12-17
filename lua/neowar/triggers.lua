-- The trigger editor as buffers (`:Wc3TriggerView`): a map's
-- `war3map.wtg` (tree of categories/triggers/variables on the left,
-- the picked trigger on the right) or one `.trg` file. A TUI form of
-- the extension's webview editor over the same queries
-- (`webview/triggers.js` + `registerTrigger` semantics):
--
--   TRIGGER_VIEW   (pos.line = picked trigger) -> the view/map JSON
--   TRIGGER_EDIT   (pos.character = op, text = arg; a map's arg is
--                   prefixed with the picked trigger's place)
--   TRIGGER_CHOICES / TRIGGER_CATALOG for the dialogs
--
-- The text stays the truth: every operation is a server-written text
-- edit applied to the source buffer, then the view is re-asked.
-- Node lines in the answers are 1-based within the trigger's slice
-- (a `.wtg`'s `at` maps them to whole-text lines). Custom-script
-- pieces open as their own buffers (`wc3code:`, synced into
-- `war3map.wct`), never sent to the server as documents.
--
-- Keys (view buffer): <CR> context (param / replace function / edit
-- field or variable / new at heading), e toggle, x delete, y copy,
-- Y cut, p paste, <M-j>/<M-k> move, o/O new after/before, n new
-- variable, gc convert to custom text, gt show in text, q close,
-- ? help. Visual selection extends toggle/delete/copy/move.
-- Keys (tree buffer): <CR> pick, nc/nt new category/trigger,
-- dd delete, rc rename category, mv move trigger (prompt),
-- <M-j>/<M-k> swap in category, q close.

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local manifest = require('neowar.manifest')

local M = {}

local Q = protocol.QUERY
local OP = {
  TOGGLE = 0, DELETE = 1, MOVE = 2, PASTE = 3, COPY = 4, FIELD = 5,
  SET_PARAM = 6, NEW = 7, NEW_VARIABLE = 8, REPLACE = 9,
  SET_VARIABLE = 10, CHECK_VARIABLE = 11, RENAMED = 12,
  NEW_TRIGGER = 20, NEW_CATEGORY = 21, DELETE_TRIGGER = 22,
  DELETE_CATEGORY = 23, RENAME_CATEGORY = 24, DELETE_VARIABLE = 25,
  MOVE_TRIGGER = 26, CONVERT = 27,
}

local ns_view = vim.api.nvim_create_namespace('neowar-trgview')
local ns_tree = vim.api.nvim_create_namespace('neowar-trgtree')

local states = {} -- src_id -> state
local pieces = {} -- piece bufnr -> {script_buf, name}
local clipboard_text = nil

local function notify_ok(msg) util.info(msg) end

local function km(group, name, default)
  local cfg = require('neowar.config').get()
  local g = cfg.keymaps and cfg.keymaps[group]
  local k = g and g[name]
  if k == false then return nil end
  if type(k) == 'string' and k ~= '' then return k end
  return default
end


-- ------------------------------------------------------------ pieces math

local function jass_string_value(after_eq)
  local trimmed = after_eq:match('^%s*(.-)%s*$') or after_eq
  if trimmed:sub(1, 1) == '"' then
    local i = 2
    while i <= #trimmed do
      local c = trimmed:sub(i, i)
      if c == '\\' then
        i = i + 2
      elseif c == '"' then
        return manifest.unvalue(trimmed:sub(1, i))
      else
        i = i + 1
      end
    end
  end
  return trimmed
end

local function trigger_names(lines)
  local out = {}
  local in_trigger = false
  for _, line in ipairs(lines) do
    local t = line:match('^%s*(.-)%s*$')
    if t:sub(1, 1) == '[' then
      in_trigger = t == '[trigger]'
      if in_trigger then out[#out + 1] = '' end
    elseif in_trigger and t:match('^name%s*=') then
      local after = t:sub(t:find('=', 1, true) + 1)
      out[#out] = jass_string_value(after)
    end
  end
  return out
end

local function script_parts(lines)
  local markers = {}
  for i, l in ipairs(lines) do
    local word, none = l:match('^%s*//%s*@wct%s+(%S+)%s*(%S?)')
      or l:match('^%s*%-%-%s*@wct%s+(%S+)%s*(%S?)')
    if word then
      markers[#markers + 1] = { line0 = i - 1, word = word, none = none == 'none' }
    end
  end
  return markers
end

--- Where a piece is in its custom script (0-based lines), as the
--- extension's `pieceLines`. `name` nil = the map's header piece.
local function piece_lines(script_lines, wtg_lines, name)
  local markers = script_parts(script_lines)
  local function end_of(k)
    return markers[k + 1] and markers[k + 1].line0 or #script_lines
  end
  local k = nil
  if name == nil then
    for i, m in ipairs(markers) do
      if m.word == 'header' then k = i break end
    end
  elseif wtg_lines then
    local names = trigger_names(wtg_lines)
    local nth = nil
    for i, n in ipairs(names) do
      if n == name then nth = i - 1 break end
    end
    if nth == nil then return nil end
    local triggers = {}
    for i, m in ipairs(markers) do
      if m.word == 'trigger' then triggers[#triggers + 1] = i end
    end
    k = triggers[nth + 1]
  end
  if not k then return nil end
  local m = markers[k]
  return { marker = m.line0, from = m.line0 + 1, to = end_of(k), none = m.none }
end

local function piece_text(script_lines, at)
  local slice = {}
  for i = at.from + 1, at.to do slice[#slice + 1] = script_lines[i] end
  local text = table.concat(slice, '\n')
  return (text:gsub('\n$', ''))
end

local function url_encode(s)
  return (s:gsub('[^%w%-_%.~]', function(c)
    return ('%%%02X'):format(c:byte())
  end))
end

-- ------------------------------------------------------------ span render

local function span_plain(spans)
  local out = {}
  for _, s in ipairs(spans or {}) do
    if type(s) == 'string' then out[#out + 1] = s
    elseif type(s) == 'table' then out[#out + 1] = span_plain(s.s) end
  end
  return table.concat(out)
end

local HL_FOR_TOKEN = {
  variable = 'Identifier', enumMember = 'Constant', number = 'Number',
  string = 'String', function_ = 'Function', keyword = 'Keyword',
  comment = 'Comment', type = 'Type',
}

local function hl_for(t)
  if not t or t == '' then return nil end
  local first = t:match('^(%S+)')
  return HL_FOR_TOKEN[first] or HL_FOR_TOKEN[t]
end

--- Render spans starting at byte column `col0` of the line being built.
--- Returns text, values list {path,start,end,r,t} with byte offsets
--- relative to the line start, highlights similarly.
local function render_spans(spans, col0)
  local text_parts = {}
  local values = {}
  local highlights = {}
  local at = col0
  local function walk(list)
    for _, s in ipairs(list or {}) do
      if type(s) == 'string' then
        text_parts[#text_parts + 1] = s
        at = at + #s
      elseif type(s) == 'table' then
        local start = at
        walk(s.s)
        if s.p and s.p ~= '' then
          values[#values + 1] = { path = s.p, start = start, ['end'] = at, r = s.r, t = s.t }
        end
        local hl = hl_for(s.t)
        if hl and at > start then
          highlights[#highlights + 1] = { start = start, ['end'] = at, hl = hl }
        end
      end
    end
  end
  walk(spans)
  return table.concat(text_parts), values, highlights
end

-- ------------------------------------------------------------ state

local function new_state(src_buf, src_id, src_path, is_wtg)
  local st = {
    src_buf = src_buf,
    src_id = src_id,
    src_path = src_path,
    is_wtg = is_wtg,
    picked = 0,
    at = {},
    view = nil,
    map = nil,
    rows = {},
    tree_rows = {},
    view_buf = nil,
    tree_buf = nil,
    select_line = 0,
    last_node_line = 0,
    retries = 0,
    warned_wct = false,
    refresh_timer = nil,
  }
  states[src_id] = st
  return st
end

local function state_for(id)
  return states[id]
end

--- The picked trigger (from 1) of a .wtg id, for Show JASS queries.
function M.picked_for(id)
  local st = states[id]
  if st and st.is_wtg and st.picked and st.picked > 0 then return st.picked end
  return nil
end

local function schedule_refresh(st, ms)
  -- Twice: the first ask can race the didChange for the edit just
  -- applied (TextChanged does not fire for API set_lines, so there is
  -- no second automatic chance), the second (at +400 ms) is settled.
  if st.refresh_timer then pcall(function() st.refresh_timer:stop() end) end
  if st.refresh_timer2 then pcall(function() st.refresh_timer2:stop() end) end
  local function arm(slot, delay)
    local t = vim.uv.new_timer()
    st[slot] = t
    t:start(delay, 0, function()
      vim.schedule(function()
        if st.view_buf and vim.api.nvim_buf_is_valid(st.view_buf) then
          M.refresh(st)
        end
      end)
    end)
  end
  arm('refresh_timer', ms or 30)
  arm('refresh_timer2', (ms or 30) + 370)
end

-- ------------------------------------------------------------ applying answers

local function wct_path_for(st)
  return util.join(util.dirname(st.src_path), 'war3map.wct')
end

local function find_loaded_buffer(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local _, p = util.id_and_path(vim.api.nvim_buf_get_name(buf))
      if p == path then return buf end
    end
  end
  return nil
end

--- A loaded buffer for a binary-as-text file, loaded hidden (no
--- window) when needed: edits to such a file are in its *text form*
--- coordinates and must never be applied to the binary bytes on disk.
local function load_hidden_text_buffer(path)
  local buf = find_loaded_buffer(path)
  if buf then return buf end
  buf = vim.fn.bufadd('wc3obj://' .. path)
  if not vim.api.nvim_buf_is_valid(buf) then return nil end
  vim.fn.bufload(buf)
  if vim.b[buf].neowar_read_error then return nil end
  return buf
end

local function apply_answer(st, result)
  if result.edits and #result.edits > 0 then
    util.apply_edits_to_buffer(st.src_buf, result.edits)
  end
  if result.wct and #result.wct > 0 then
    local wct_path = wct_path_for(st)
    if vim.uv.fs_stat(wct_path) then
      local buf = load_hidden_text_buffer(wct_path)
      if buf then
        util.apply_edits_to_buffer(buf, result.wct)
      else
        util.notify('WC3: could not load war3map.wct to apply the custom-script edits.', vim.log.levels.WARN)
      end
    end
  end
  if result.files and #result.files > 0 then
    local grouped = {}
    for _, f in ipairs(result.files) do
      local id, l, c, el, ec, t = f[1], f[2], f[3], f[4], f[5], f[6]
      grouped[id] = grouped[id] or {}
      grouped[id][#grouped[id] + 1] = { l, c, el, ec, t }
    end
    for id, edits in pairs(grouped) do
      if id:sub(1, 1) == '/' or id:match('^%a:') then
        local buf = find_loaded_buffer(id)
        if buf then
          util.apply_edits_to_buffer(buf, edits)
        elseif require('neowar.lang').BINARY_TEXT_EXTS[util.ext_of(id)] then
          local hidden = load_hidden_text_buffer(id)
          if hidden then util.apply_edits_to_buffer(hidden, edits) end
        else
          util.apply_edits_to_file(id, edits)
        end
      end
    end
  end
  if result.create then
    local path, content = result.create[1], result.create[2]
    if path and not vim.uv.fs_stat(path) then
      vim.fn.mkdir(util.dirname(path), 'p')
      util.write_file(path, content)
    end
  end
  if result.warning then util.notify(result.warning, vim.log.levels.WARN) end
end

--- One TRIGGER_EDIT. `prefix` (default true) prepends the picked
--- trigger's place for a .wtg, as the extension's `of()`.
local function run_op(st, op, line, arg, opts, cb)
  opts = opts or {}
  local text = arg or ''
  if st.is_wtg and opts.prefix ~= false then
    text = st.picked .. '\n' .. text
  end
  server.query(Q.TRIGGER_EDIT, st.src_id, line, op, text, 60000, function(answer)
    if not answer or not answer.text or answer.text == '' then
      util.error('WC3: the language server did not answer; the trigger is unchanged.')
      if cb then cb(nil) end
      return
    end
    local ok, result = pcall(vim.json.decode, answer.text)
    if not ok or type(result) ~= 'table' then
      util.error('WC3: bad trigger-edit answer.')
      if cb then cb(nil) end
      return
    end
    if result.error then
      util.notify('WC3: ' .. result.error, vim.log.levels.WARN)
      if cb then cb(nil, result) end
      return
    end
    if result.text ~= nil then
      if cb then cb(result, result) end
      return
    end
    apply_answer(st, result)
    if result.pick then st.picked = result.pick end
    if result.line then st.select_line = result.line end
    if cb then cb(result, result) end
    schedule_refresh(st, 30)
  end)
end

local function catalog_query(st, kind, cb)
  server.query(Q.TRIGGER_CATALOG, st.src_id, 0, kind, '', 60000, function(answer)
    if not answer or not answer.text then return cb(nil) end
    local ok, items = pcall(vim.json.decode, answer.text)
    cb(ok and items or nil)
  end)
end

local function pick_from_catalog(st, kind, title, cb)
  catalog_query(st, kind, function(items)
    if not items then return util.error('WC3: the language server did not answer.') end
    local choices = {}
    for _, item in ipairs(items) do
      local name, ttl, cat, hint, show = item[1], item[2], item[3], item[4], item[5]
      local label = ttl or name
      if show and cat and cat ~= '' then label = cat .. ' - ' .. label end
      if hint and hint ~= '' then label = label .. '  — ' .. hint end
      choices[#choices + 1] = { label = label, name = name }
    end
    vim.ui.select(choices, {
      prompt = title .. ':',
      format_item = function(it) return it.label end,
    }, function(picked)
      if picked then cb(picked.name) end
    end)
  end)
end

-- ------------------------------------------------------------ rendering

local function add_line(st, lines, text, row, highlights)
  lines[#lines + 1] = text
  st.rows[#lines] = row or { type = 'blank' }
  if highlights then
    for _, h in ipairs(highlights) do
      h.line = #lines - 1
      st._highlights[#st._highlights + 1] = h
    end
  end
end

local function render_nodes(st, lines, nodes, depth, parent, group)
  for index, node in ipairs(nodes or {}) do
    local indent = string.rep('  ', depth)
    local prefix = indent .. (node.enabled and '  ' or '! ')
    local text, values, highlights = render_spans(node.text or {}, #prefix)
    local row = {
      type = 'node', node = node, parent = parent, group = group,
      index = index - 1, count = #nodes, kind = node.kind, values = values,
    }
    if text:find('\n', 1, true) then
      -- Custom script (or a multi-line phrase): first line is the
      -- node's, the rest are its code's lines under it.
      local parts = vim.split(text, '\n', { plain = true })
      local first = prefix .. parts[1]
      if not node.known then first = first .. ' ?' end
      local first_line0 = #lines
      add_line(st, lines, first, row, highlights)
      for k = 2, #parts do
        add_line(st, lines, indent .. '    ' .. parts[k],
          { type = 'node', node = node, subline = true, parent = parent, group = group, index = index - 1, count = #nodes, kind = node.kind, values = {} })
      end
      -- Custom script tokens: [line, start, end, "type mods"] (from 0,
      -- columns in characters) over the code's lines.
      if node.code then
        for _, tok in ipairs(node.code.tokens or {}) do
          local ln, sc, ec, ty = tok[1], tok[2], tok[3], tok[4]
          local part = parts[ln + 1]
          if part then
            local content_start = ln == 0 and #prefix or (#indent + 4)
            local bs = content_start + vim.str_byteindex(part, 'utf-32', sc, false)
            local be = content_start + vim.str_byteindex(part, 'utf-32', ec, false)
            local hl = hl_for(ty)
            if hl and be > bs then
              st._highlights[#st._highlights + 1] =
                { line = first_line0 + ln, start = bs, ['end'] = be, hl = hl }
            end
          end
        end
      end
    else
      local line_text = prefix .. text
      if not node.known then line_text = line_text .. ' ?' end
      add_line(st, lines, line_text, row, highlights)
      if not node.enabled then
        st._highlights[#st._highlights + 1] = { line = #lines - 1, start = 0, ['end'] = #line_text, hl = 'Comment' }
      end
      if not node.known then
        st._highlights[#st._highlights + 1] = { line = #lines - 1, start = math.max(#line_text - 2, 0), ['end'] = #line_text, hl = 'WarningMsg' }
      end
    end
    for _, block in ipairs(node.blocks or {}) do
      local btext = string.rep('  ', depth + 1) .. block.label
      add_line(st, lines, btext, {
        type = 'block', node = node, block = block, parent = node.line,
        group = block.group, kind = block.kind, count = #block.nodes,
      })
      render_nodes(st, lines, block.nodes, depth + 2, node.line, block.group)
    end
  end
end

local function render_view(st)
  local buf = st.view_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
  local view = st.view
  local lines = {}
  st.rows = {}
  st._highlights = {}
  if not view then
    lines = { '(no trigger picked)' }
    st.rows = { { type = 'blank' } }
  else
    -- The view's flags are JSON numbers (0/1), as in the JS (`!!v.comment`).
    local is_comment = (view.comment or 0) ~= 0
    local is_custom = (view.custom_text or 0) ~= 0
    local labels = view.labels or {}
    add_line(st, lines, ('Name: %s'):format(view.name ~= '' and view.name or '(the file\'s name)'),
      { type = 'field', key = 'name', value = view.name or '' })
    add_line(st, lines, 'Description: ' .. (view.description or ''),
      { type = 'field', key = 'description', value = view.description or '' })
    if not is_comment then
      add_line(st, lines, ('Enabled: %s'):format(view.enabled ~= 0 and 'yes' or 'no'),
        { type = 'field', key = 'enabled', value = tostring(view.enabled or 0) })
      add_line(st, lines, ('Initially on: %s'):format(view.initially_off == 0 and 'yes' or 'no'),
        { type = 'field', key = 'initially_off', value = tostring(view.initially_off or 0) })
      add_line(st, lines, ('Run on map init: %s'):format(view.run_on_init ~= 0 and 'yes' or 'no'),
        { type = 'field', key = 'run_on_init', value = tostring(view.run_on_init or 0) })
    end
    add_line(st, lines, 'Script: ' .. (view.script or ''), { type = 'blank' },
      { { start = 0, ['end'] = 7, hl = 'Title' } })
    if view.errors and #view.errors > 0 then
      add_line(st, lines, ('%d problem%s — <CR> jumps to the first'):format(#view.errors, #view.errors == 1 and '' or 's'),
        { type = 'problems', line = view.errors[1][1] })
    end
    if not view.data then
      add_line(st, lines, 'No UI\\TriggerData.txt in the project\'s game folders or map roots: functions show as calls, without their phrases.',
        { type = 'note' })
    end
    if is_comment then
      add_line(st, lines, 'A comment (comment=1): text between triggers, nothing of it is in the map\'s script.', { type = 'note' })
    end
    if is_custom then
      add_line(st, lines, 'Custom text: this trigger is its code — <CR> opens it.', { type = 'customnote' })
    end
    if view.variables and #view.variables > 0 then
      add_line(st, lines, labels[4] or 'Variables', { type = 'varheading' })
      for _, var in ipairs(view.variables) do
        local text = '  ' .. var.name .. ' (' .. (var.type_name or var.type or '?') .. ')'
        if var.array then text = text .. '[]' .. (var.size and var.size ~= 0 and var.size or '') end
        if var.scope and var.scope ~= 'global' then text = text .. ' [' .. var.scope .. ']' end
        if var.initial ~= nil and var.initial ~= vim.NIL then text = text .. ' = ' .. var.initial end
        add_line(st, lines, text, { type = 'variable', var = var })
      end
    end
    local sections = {
      { nodes = view.events, label = labels[1] or 'Events', kind = 0 },
      { nodes = view.conditions, label = labels[2] or 'Conditions', kind = 1 },
      { nodes = view.actions, label = labels[3] or 'Actions', kind = 2 },
    }
    for _, section in ipairs(sections) do
      add_line(st, lines, section.label, {
        type = 'heading', kind = section.kind, parent = 0, group = section.kind, count = #(section.nodes or {}),
      })
      render_nodes(st, lines, section.nodes, 1, 0, section.kind)
    end
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, ns_view, 0, -1)
  for _, h in ipairs(st._highlights) do
    vim.api.nvim_buf_set_extmark(buf, ns_view, h.line, h.start, {
      end_line = h.line, end_col = h['end'], hl_group = h.hl, priority = 100,
    })
  end
  st._highlights = nil

  -- Cursor: the server's chosen line, else the previous node's, else first.
  local want = st.select_line
  st.select_line = 0
  local target = nil
  local function find_node_line(line_no)
    for i, row in ipairs(st.rows) do
      if row.node and row.node.line == line_no and not row.subline then return i end
    end
    return nil
  end
  if want and want > 0 then target = find_node_line(want) end
  if not target and st.last_node_line > 0 then target = find_node_line(st.last_node_line) end
  if not target then
    for i, row in ipairs(st.rows) do
      if row.type == 'node' then target = i break end
    end
  end
  target = target or 1
  local win = vim.fn.bufwinid(buf)
  if win ~= -1 and vim.api.nvim_win_is_valid(win) then
    local cur = vim.api.nvim_win_get_cursor(win)
    if cur[1] ~= target then
      pcall(vim.api.nvim_win_set_cursor, win, { target, 0 })
    end
  end
end

local function render_tree(st)
  local buf = st.tree_buf
  local map = st.map
  if not buf or not map or not vim.api.nvim_buf_is_valid(buf) then return end
  local lines, rows = {}, {}
  local function add(text, row)
    lines[#lines + 1] = text
    rows[#rows + 1] = row or { type = 'blank' }
  end
  local categories = map.categories or {}
  local cat_names = {}
  for _, c in ipairs(categories) do cat_names[c.index] = c.name end
  local triggers = map.triggers or {}
  local by_cat = {}
  for i, t in ipairs(triggers) do
    by_cat[t.category] = by_cat[t.category] or {}
    by_cat[t.category][#by_cat[t.category] + 1] = { nth = i, trigger = t }
  end
  local function trigger_line(entry)
    local t = entry.trigger
    local text = '  ' .. (t.enabled == 0 and '! ' or '  ') .. (t.name ~= '' and t.name or '(unnamed)')
    if t.comment ~= 0 then text = text .. '  (comment)' end
    if t.custom ~= 0 then text = text .. '  [custom text]' end
    return text
  end
  local seen_cat = {}
  for _, c in ipairs(categories) do
    seen_cat[c.index] = true
    local list = by_cat[c.index] or {}
    add((c.comment ~= 0 and '! ' or '  ') .. c.name .. (' (%d)'):format(#list),
      { type = 'category', index = c.index, name = c.name, count = #list })
    for _, entry in ipairs(list) do
      add(trigger_line(entry), {
        type = 'trigger', nth = entry.nth, name = entry.trigger.name,
        category = entry.trigger.category, enabled = entry.trigger.enabled,
        comment = entry.trigger.comment, custom = entry.trigger.custom,
      })
    end
  end
  local orphans = {}
  for cat in pairs(by_cat) do
    if not seen_cat[cat] then orphans[#orphans + 1] = cat end
  end
  table.sort(orphans)
  for _, cat in ipairs(orphans) do
    local list = by_cat[cat]
    add(('(category %d) (%d)'):format(cat, #list), { type = 'category', index = cat, name = '', count = #list })
    for _, entry in ipairs(list) do
      add(trigger_line(entry), {
        type = 'trigger', nth = entry.nth, name = entry.trigger.name,
        category = entry.trigger.category, enabled = entry.trigger.enabled,
        comment = entry.trigger.comment, custom = entry.trigger.custom,
      })
    end
  end
  if map.variables and #map.variables > 0 then
    add('Variables', { type = 'varheading' })
    for _, var in ipairs(map.variables) do
      add('  ' .. var.name .. ' (' .. (var.type_name or var.type or '?') .. ')',
        { type = 'variable', var = var })
    end
  end
  if #lines == 0 then lines = { '(no categories)' } rows = { { type = 'blank' } } end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  st.tree_rows = rows
  vim.api.nvim_buf_clear_namespace(buf, ns_tree, 0, -1)
  for i, row in ipairs(rows) do
    if row.type == 'trigger' then
      if row.enabled == 0 or row.comment ~= 0 then
        vim.api.nvim_buf_set_extmark(buf, ns_tree, i - 1, 0, { end_line = i - 1, end_col = #lines[i], hl_group = 'Comment' })
      end
      if row.nth == st.picked then
        vim.api.nvim_buf_set_extmark(buf, ns_tree, i - 1, 0, { end_line = i - 1, end_col = #lines[i], hl_group = 'IncSearch', priority = 101 })
      end
    elseif row.type == 'category' then
      vim.api.nvim_buf_set_extmark(buf, ns_tree, i - 1, 0, { end_line = i - 1, end_col = #lines[i], hl_group = 'Title' })
    end
  end
end

function M.refresh(st)
  require('neowar.lsp').ensure_attached(st.src_buf)
  server.query(Q.TRIGGER_VIEW, st.src_id, st.picked, 0, '', 60000, function(answer)
    if not answer or not answer.text or answer.text == '' then
      st.retries = (st.retries or 0) + 1
      if st.retries < 120 and st.view_buf and vim.api.nvim_buf_is_valid(st.view_buf) then
        local t = vim.uv.new_timer()
        t:start(500, 0, function()
          pcall(function() t:close() end)
          vim.schedule(function() if st.view_buf and vim.api.nvim_buf_is_valid(st.view_buf) then M.refresh(st) end end)
        end)
      else
        util.error('WC3: the language server did not answer.')
      end
      return
    end
    st.retries = 0
    local ok, decoded = pcall(vim.json.decode, answer.text)
    if not ok or type(decoded) ~= 'table' then
      return util.error('WC3: bad trigger view answer.')
    end
    if st.is_wtg then
      st.map = decoded
      if decoded.picked and decoded.picked > 0 then st.picked = decoded.picked end
      st.at = decoded.at or {}
      -- JSON null decodes to vim.NIL (truthy userdata): normalize.
      if decoded.wct == vim.NIL then decoded.wct = nil end
      if decoded.view == vim.NIL then decoded.view = nil end
      if decoded.wct and decoded.wct.problem ~= nil and decoded.wct.problem ~= vim.NIL
        and decoded.wct.problem ~= '' and not st.warned_wct then
        st.warned_wct = true
        util.notify('WC3: ' .. decoded.wct.problem, vim.log.levels.WARN)
      end
      st.view = decoded.view
      render_tree(st)
    else
      st.view = decoded
    end
    render_view(st)
  end)
end

-- ------------------------------------------------------------ dialogs

local function input_or_cancel(opts, cb)
  vim.ui.input(opts, function(value)
    if value == nil then return end
    cb(value)
  end)
end

local function set_param_flow(st, row, path)
  local node = row.node
  server.query(Q.TRIGGER_CHOICES, st.src_id, node.line, 0,
    (st.is_wtg and (st.picked .. '\n' .. path) or path), 60000, function(answer)
    if not answer or not answer.text then return util.error('WC3: the language server did not answer.') end
    local ok, c = pcall(vim.json.decode, answer.text)
    if not ok or type(c) ~= 'table' or c.error then
      return util.notify('WC3: ' .. ((c and c.error) or 'no choices'), vim.log.levels.WARN)
    end
    local options = {}
    local function set_param(kind, value)
      run_op(st, OP.SET_PARAM, node.line, path .. '\n' .. kind .. '\n' .. value, {}, nil)
    end
    if c.presets and #c.presets > 0 then
      options[#options + 1] = {
        label = 'Preset', run = function()
          local items = {}
          for _, p in ipairs(c.presets) do items[#items + 1] = { label = p[2], value = p[1] } end
          vim.ui.select(items, { prompt = 'Preset:', format_item = function(it) return it.label end }, function(picked)
            if picked then set_param('preset', picked.value) end
          end)
        end,
      }
    end
    if c.variables and #c.variables > 0 then
      options[#options + 1] = {
        label = 'Variable', run = function()
          local items = {}
          for _, v in ipairs(c.variables) do
            local label = v[1] .. (v[3] and '[]' or '') .. ' : ' .. (v[2] or '') .. (v[4] and v[4] ~= '' and (' (' .. v[4] .. ')') or '')
            items[#items + 1] = { label = label, value = v[1], is_array = v[3] }
          end
          vim.ui.select(items, { prompt = 'Variable:', format_item = function(it) return it.label end }, function(picked)
            if picked then set_param(picked.is_array and 'array' or 'variable', picked.value) end
          end)
        end,
      }
    end
    if c.calls and #c.calls > 0 then
      options[#options + 1] = {
        label = 'Function', run = function()
          local items = {}
          for _, call in ipairs(c.calls) do
            local label = call[3] and call[3] ~= '' and (call[3] .. ' - ' .. call[2]) or call[2]
            items[#items + 1] = { label = label, value = call[1] }
          end
          vim.ui.select(items, { prompt = 'Function:', format_item = function(it) return it.label end }, function(picked)
            if picked then set_param('call', picked.value) end
          end)
        end,
      }
    end
    if c.value and c.objects and #c.objects > 0 then
      options[#options + 1] = {
        label = 'Value (object)', run = function()
          local items = {}
          for _, o in ipairs(c.objects) do
            items[#items + 1] = { label = o[2] .. ' [' .. o[1] .. ']', value = o[1] }
          end
          items[#items + 1] = { label = '(type an id)', value = nil }
          vim.ui.select(items, { prompt = 'Object by name:', format_item = function(it) return it.label end }, function(picked)
            if not picked then return end
            if picked.value == nil then
              return input_or_cancel({ prompt = 'Object id: ' }, function(v) set_param('value', v) end)
            end
            set_param('value', picked.value)
          end)
        end,
      }
    elseif c.value then
      options[#options + 1] = {
        label = 'Value', run = function()
          local default = (c.current and c.current.kind == 'value') and c.current.value or ''
          input_or_cancel({ prompt = 'Value: ', default = default }, function(v) set_param('value', v) end)
        end,
      }
    end
    if #options == 0 then
      return util.notify(('WC3: nothing of type %s to pick: open the text to write it.'):format(c.type_name or c.type or '?'), vim.log.levels.WARN)
    end
    vim.ui.select(vim.tbl_map(function(o) return o.label end, options),
      { prompt = ('Parameter (%s):'):format(c.type_name or c.type or '?') }, function(picked)
      for _, o in ipairs(options) do
        if o.label == picked then o.run() end
      end
    end)
  end)
end

local function show_places(st, places)
  if not places or #places == 0 then return end
  local items = {}
  local function file_line(p)
    local f = p[1] and p[1] ~= '' and util.basename(p[1]) or util.basename(st.src_path)
    return ('%s:%s'):format(f, p[2])
  end
  for _, p in ipairs(places) do
    items[#items + 1] = { label = file_line(p), desc = p[3] or '', place = p }
  end
  local function loop()
    vim.ui.select(items, {
      prompt = ('Places to fix (%d):'):format(#places),
      format_item = function(it) return it.label .. (it.desc ~= '' and (' — ' .. it.desc) or '') end,
    }, function(picked)
      if not picked then return end
      picked.label = '✓ ' .. picked.label
      local file, line = picked.place[1], picked.place[2]
      if file and file ~= '' then
        local uri = util.uri_of(file)
        vim.cmd('split')
        vim.cmd.edit(vim.fn.fnameescape(file))
        _ = uri
      else
        local win = vim.fn.bufwinid(st.src_buf)
        if win ~= -1 then
          vim.api.nvim_set_current_win(win)
        else
          vim.cmd('split')
          vim.api.nvim_win_set_buf(0, st.src_buf)
        end
      end
      if line and line > 0 then
        pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
      end
      loop()
    end)
  end
  loop()
end

local function variable_arg_flow(st, existing, cb)
  local is_new = existing == nil
  local function ask_name()
    input_or_cancel({ prompt = 'Variable name: ', default = existing and existing.name or '' }, function(name)
      if name == '' then return util.notify('WC3: a variable needs a name.', vim.log.levels.WARN) end
      ask_type(name)
    end)
  end
  local function ask_type(name)
    catalog_query(st, 3, function(items)
      if not items then return util.error('WC3: the language server did not answer.') end
      local choices = {}
      for _, t in ipairs(items) do
        choices[#choices + 1] = { label = t[2] or t[1], value = t[1] }
      end
      vim.ui.select(choices, { prompt = 'Type:', format_item = function(it) return it.label end }, function(picked)
        if picked then ask_scope(name, picked.value) end
      end)
    end)
  end
  local function ask_scope(name, vtype)
    if st.is_wtg then return ask_array(name, vtype, 'global') end
    vim.ui.select({ 'global', 'private', 'local' }, { prompt = 'Scope:' }, function(scope)
      if scope then ask_array(name, vtype, scope) end
    end)
  end
  local function ask_array(name, vtype, scope)
    vim.ui.select({ 'No', 'Yes' }, { prompt = 'Array?' }, function(ans)
      if not ans then return end
      local is_array = ans == 'Yes'
      input_or_cancel({ prompt = 'Size: ', default = tostring(existing and existing.size or 1) }, function(size)
        input_or_cancel({ prompt = 'Initial value (empty = none): ', default = existing and (existing.initial or '') or '' }, function(initial)
          cb({ name, vtype, is_array and '1' or '0', size, scope, initial }, existing)
        end)
      end)
    end)
  end
  ask_name()
  _ = is_new
end

local function change_variable_flow(st, line, arg, is_delete, done)
  server.query(Q.TRIGGER_EDIT, st.src_id, line, OP.CHECK_VARIABLE, arg or '', 60000, function(answer)
    if not answer or not answer.text then
      return util.error('WC3: the language server did not answer; the trigger is unchanged.')
    end
    local ok, check = pcall(vim.json.decode, answer.text)
    if not ok or type(check) ~= 'table' or check.error then
      return util.notify('WC3: ' .. ((check and check.error) or 'bad check answer'), vim.log.levels.WARN)
    end
    local places = check.places or {}
    local function perform()
      if is_delete then
        run_op(st, st.is_wtg and OP.DELETE_VARIABLE or OP.DELETE, line, '', {}, function(result)
          if result then
            if check.renamed then notify_ok(('WC3: %d use%s of the variable renamed'):format(check.renamed, check.renamed == 1 and '' or 's')) end
            if #places > 0 then show_places(st, places) end
            if done then done(result) end
          end
        end)
      else
        run_op(st, OP.SET_VARIABLE, line, arg, {}, function(result)
          if result then
            if check.renamed then notify_ok(('WC3: %d use%s of the variable renamed'):format(check.renamed, check.renamed == 1 and '' or 's')) end
            if #places > 0 then show_places(st, places) end
            if done then done(result) end
          end
        end)
      end
    end
    if #places > 0 then
      local shown = {}
      for i, p in ipairs(places) do
        if i > 12 then shown[#shown + 1] = ('… and %d more'):format(#places - 12) break end
        shown[#shown + 1] = ('%s:%s: %s'):format(p[1] and util.basename(p[1]) or util.basename(st.src_path), p[2], p[3] or '')
      end
      util.float(shown, { title = 'WC3: places that break' })
      local go = is_delete and 'Delete Anyway' or 'Change Anyway'
      vim.ui.select({ go, 'Cancel' }, {
        prompt = ('%s breaks %d place%s that will need fixing by hand.'):format(
          is_delete and 'Deleting the variable' or 'This change', #places, #places == 1 and '' or 's'),
      }, function(choice)
        if choice == go then perform() end
      end)
    else
      perform()
    end
  end)
end

local function edit_variable(st, var)
  variable_arg_flow(st, var, function(fields)
    local arg = table.concat(fields, '\n')
    change_variable_flow(st, var.line, arg, false, nil)
  end)
end

-- ------------------------------------------------------------ pieces

local function wtg_lines_for_script(script_buf)
  local name = vim.api.nvim_buf_get_name(script_buf)
  local _, path = util.id_and_path(name)
  if path == '' then return nil end
  local dir = util.dirname(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local n = vim.api.nvim_buf_get_name(buf)
      local _, p = util.id_and_path(n)
      if util.dirname(p) == dir and util.basename(p):lower() == 'war3map.wtg' then
        return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      end
    end
  end
  -- Any other .wtg beside it (a map's is normally war3map.wtg).
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local n = vim.api.nvim_buf_get_name(buf)
      local _, p = util.id_and_path(n)
      if util.dirname(p) == dir and util.ext_of(p) == 'wtg' then
        return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      end
    end
  end
  local wtg_path = util.join(dir, 'war3map.wtg')
  local bytes = util.read_file(wtg_path)
  if not bytes then return nil end
  server.ensure()
  if util.ext_of(wtg_path) == 'wtg' and bytes:sub(1, 1) ~= '[' then
    local args = server.wait_for(function(cb)
      server.objects(protocol.OBJECTS_OP.TO_TEXT, wtg_path, bytes, cb)
    end)
    if args and args[2] then bytes = args[2] end
  end
  return vim.split(bytes:gsub('\r\n', '\n'), '\n', { plain = true })
end

local function piece_buf_name(script_path, name)
  local file = (name == nil and 'Map Script' or name):gsub('[\\/:*?"<>|]', '_') .. '.j'
  local uri = 'wc3code://' .. util.join(util.dirname(script_path), file)
  if name == nil then return uri .. '?header' end
  return uri .. '?trigger=' .. url_encode(name)
end

local function load_piece_into(buf, st_piece)
  local script_buf = st_piece.script_buf
  if not vim.api.nvim_buf_is_valid(script_buf) then return false end
  local script_lines = vim.api.nvim_buf_get_lines(script_buf, 0, -1, false)
  local at = piece_lines(script_lines, wtg_lines_for_script(script_buf), st_piece.name)
  if not at then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '-- (the trigger is gone: this piece is no longer in war3map.wct)' })
    vim.bo[buf].modifiable = false
    return false
  end
  st_piece.at = at
  local text = piece_text(script_lines, at)
  local cur = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  if cur ~= text then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, text == '' and {} or vim.split(text, '\n', { plain = true }))
    -- Pieces stay editable: typing syncs back into the custom script.
  end
  return true
end

local function put_back(piece_buf)
  local st_piece = pieces[piece_buf]
  if not st_piece then return end
  local script_buf = st_piece.script_buf
  if not vim.api.nvim_buf_is_valid(script_buf) then return end
  local script_lines = vim.api.nvim_buf_get_lines(script_buf, 0, -1, false)
  local at = piece_lines(script_lines, wtg_lines_for_script(script_buf), st_piece.name)
  if not at then return end
  st_piece.at = at
  local body = table.concat(vim.api.nvim_buf_get_lines(piece_buf, 0, -1, false), '\n'):gsub('\r\n', '\n'):gsub('\n$', '')
  local now = piece_text(script_lines, at)
  if now == body then return end
  local code_lines = body == '' and {} or vim.split(body .. '\n', '\n', { plain = true })
  if code_lines[#code_lines] == '' then code_lines[#code_lines] = nil end
  local replacement
  if at.none and body ~= '' then
    local marker = (script_lines[at.marker + 1] or ''):gsub('%s+none%s*$', '')
    replacement = vim.list_extend({ marker }, code_lines)
    vim.api.nvim_buf_set_lines(script_buf, at.marker, at.to, false, replacement)
  else
    vim.api.nvim_buf_set_lines(script_buf, at.from, at.to, false, code_lines)
  end
end

local piece_syncers = {}
local function piece_synced(piece_buf)
  if not piece_syncers[piece_buf] then
    piece_syncers[piece_buf] = util.debounce(300, function()
      if vim.api.nvim_buf_is_valid(piece_buf) then put_back(piece_buf) end
    end)
  end
  return piece_syncers[piece_buf]
end

local function register_piece_autocmds()
  if M._piece_autocmds then return end
  M._piece_autocmds = true
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    group = vim.api.nvim_create_augroup('neowar-pieces', { clear = true }),
    callback = function(ev)
      if pieces[ev.buf] then
        piece_synced(ev.buf)()
      else
        -- A custom script changed: its open pieces follow.
        for pbuf, st_piece in pairs(pieces) do
          if st_piece.script_buf == ev.buf and vim.api.nvim_buf_is_valid(pbuf) then
            load_piece_into(pbuf, st_piece)
          end
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = 'neowar-pieces',
    pattern = 'wc3code://*',
    callback = function(ev)
      local buf = ev.buf
      local st_piece = pieces[buf]
      if not st_piece then return end
      put_back(buf)
      if vim.api.nvim_buf_is_valid(st_piece.script_buf) then
        require('neowar.objects').write_buffer(st_piece.script_buf)
      end
      vim.bo[buf].modified = false
    end,
  })
end

local function find_script_buffer(wct_path)
  return find_loaded_buffer(wct_path)
end

--- Open the custom-script piece of `name` (nil: the map's header) of
--- the map whose triggers are `st`'s source (or the current buffer's).
function M.open_piece(st, name)
  register_piece_autocmds()
  local wct_path
  local src_path = st and st.src_path or (select(2, util.id_and_path(vim.api.nvim_buf_get_name(0))))
  if not src_path or src_path == '' then
    return util.notify('WC3: no triggers here.', vim.log.levels.WARN)
  end
  wct_path = util.join(util.dirname(src_path), 'war3map.wct')
  if not vim.uv.fs_stat(wct_path) and not find_script_buffer(wct_path) then
    return util.notify('WC3: the map has no custom script (war3map.wct) beside its triggers.', vim.log.levels.WARN)
  end
  local script_buf = find_script_buffer(wct_path)
  if not script_buf then
    vim.cmd('split')
    vim.cmd.edit('wc3obj://' .. wct_path)
    script_buf = vim.api.nvim_get_current_buf()
    vim.cmd('vsplit')
  end
  local piece_name = piece_buf_name(wct_path, name)
  local buf = vim.fn.bufnr(piece_name)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, piece_name)
    vim.bo[buf].buftype = 'acwrite'
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = 'wc3piece'
    pieces[buf] = { script_buf = script_buf, name = name }
    load_piece_into(buf, pieces[buf])
  else
    pieces[buf] = pieces[buf] or { script_buf = script_buf, name = name }
    load_piece_into(buf, pieces[buf])
    vim.cmd('vsplit')
  end
  vim.api.nvim_win_set_buf(0, buf)
  vim.bo[buf].modified = false
  return buf
end

local function open_code(st)
  if not st.is_wtg then
    local code_path = st.src_path:gsub('%.trg$', '.j')
    if not vim.uv.fs_stat(code_path) then
      return util.notify(('WC3: no %s beside the trigger: its code is still the map\'s (war3map.wct); Extract Triggers again to have it beside.')
        :format(util.basename(code_path)), vim.log.levels.WARN)
    end
    vim.cmd('vsplit')
    vim.cmd.edit(vim.fn.fnameescape(code_path))
    return
  end
  local name = nil
  if st.map and st.map.triggers and st.map.triggers[st.picked] then
    name = st.map.triggers[st.picked].name
  end
  M.open_piece(st, name)
end

-- ------------------------------------------------------------ operations

local function cur_row(st)
  local win = vim.fn.bufwinid(st.view_buf)
  local line = win ~= -1 and vim.api.nvim_win_get_cursor(win)[1] or 1
  return st.rows[line], line
end

local function selected_rows(st)
  local win = vim.fn.bufwinid(st.view_buf)
  if win == -1 then return {} end
  local mode = vim.api.nvim_get_mode().mode
  if mode == 'v' or mode == 'V' or mode == '\22' then
    local a = vim.fn.line("'<")
    local b = vim.fn.line("'>")
    if a > 0 and b >= a then
      local out = {}
      for i = a, b do
        if st.rows[i] then out[#out + 1] = st.rows[i] end
      end
      return out
    end
  end
  local row = cur_row(st)
  return row and { row } or {}
end

local function node_selection(st)
  local rows = selected_rows(st)
  local nodes = {}
  for _, r in ipairs(rows) do
    if r.type == 'node' and r.node and not r.subline then
      nodes[#nodes + 1] = r
    end
  end
  return nodes
end

local function lines_arg(nodes)
  local rest = {}
  for i = 2, #nodes do rest[#rest + 1] = tostring(nodes[i].node.line) end
  return table.concat(rest, ' ')
end

local function op_toggle(st)
  local nodes = node_selection(st)
  if #nodes == 0 then return end
  st.last_node_line = nodes[1].node.line
  run_op(st, OP.TOGGLE, nodes[1].node.line, lines_arg(nodes), {}, nil)
end

local function op_delete(st)
  local nodes = node_selection(st)
  if #nodes == 0 then
    local row = cur_row(st)
    if row and row.type == 'variable' then
      return change_variable_flow(st, row.var.line, '', true, nil)
    end
    return
  end
  st.last_node_line = nodes[1].node.line
  run_op(st, OP.DELETE, nodes[1].node.line, lines_arg(nodes), {}, nil)
end

local function op_copy(st, cut)
  local nodes = node_selection(st)
  if #nodes == 0 then return end
  run_op(st, OP.COPY, nodes[1].node.line, lines_arg(nodes), {}, function(result)
    if not result or result.text == nil then return end
    clipboard_text = result.text
    vim.fn.setreg('"', result.text)
    if cut then
      run_op(st, OP.DELETE, nodes[1].node.line, lines_arg(nodes), {}, nil)
    else
      util.info('WC3: copied ' .. #nodes .. ' line' .. (#nodes == 1 and '' or 's'))
    end
  end)
end

local function place_of_row(row)
  if not row or row.group == nil or row.group < 0 then return '0 2 99999' end
  if row.type == 'node' then
    return ('%d %d %d'):format(row.parent, row.group, row.index + 1)
  end
  return ('%d %d %d'):format(row.parent, row.group, row.count)
end

local function op_paste(st)
  local text = vim.fn.getreg('"')
  if (not text or text:gsub('%s', '') == '') and clipboard_text then
    text = clipboard_text
  end
  if not text or text:gsub('%s', '') == '' then
    return util.notify('WC3: the clipboard is empty.', vim.log.levels.WARN)
  end
  local row = cur_row(st)
  run_op(st, OP.PASTE, 0, place_of_row(row) .. '\n' .. text, {}, nil)
end

local function op_move(st, dir)
  local nodes = node_selection(st)
  if #nodes == 0 then return end
  local first = nodes[1]
  for _, n in ipairs(nodes) do
    if n.parent ~= first.parent or n.group ~= first.group or n.kind ~= first.kind then
      return util.notify('WC3: move lines in one block at a time.', vim.log.levels.WARN)
    end
  end
  local low, high = first.index, first.index
  for _, n in ipairs(nodes) do
    low = math.min(low, n.index)
    high = math.max(high, n.index)
  end
  local place = nil
  if dir == 'up' then
    if low > 0 then place = ('%d %d %d'):format(first.parent, first.group, low - 1) end
  else
    if high < first.count - 1 then place = ('%d %d %d'):format(first.parent, first.group, high + 2) end
  end
  if not place then return end
  st.last_node_line = first.node.line
  local arg = place
  local rest = lines_arg(nodes)
  if rest ~= '' then arg = arg .. '\n' .. rest end
  run_op(st, OP.MOVE, first.node.line, arg, {}, nil)
end

local function new_at_place(st, kind, place)
  pick_from_catalog(st, kind, 'New ' .. ({ 'event', 'condition', 'action' })[kind + 1], function(name)
    if name then
      run_op(st, OP.NEW, 0, place .. '\n' .. kind .. ' ' .. name, {}, nil)
    end
  end)
end

local function op_new_relative(st, after)
  local row = cur_row(st)
  if not row then return end
  local kind, place
  if row.type == 'node' then
    kind = row.kind
    place = ('%d %d %d'):format(row.parent, row.group, after and (row.index + 1) or row.index)
  elseif row.type == 'heading' then
    kind = row.kind
    place = ('%d %d %d'):format(0, row.kind, row.count)
  elseif row.type == 'block' then
    kind = row.kind
    place = ('%d %d %d'):format(row.parent, row.group, row.count)
  else
    return
  end
  new_at_place(st, kind, place)
end

local function field_edit(st, row)
  local view = st.view
  if not view then return end
  local key = row.key
  if key == 'enabled' or key == 'initially_off' or key == 'run_on_init' then
    local cur = view[key]
    local flipped = cur ~= 0 and 0 or 1
    if key == 'enabled' then flipped = (cur ~= 0) and 0 or 1 end
    return run_op(st, OP.FIELD, 0, key .. '\n' .. flipped, {}, nil)
  end
  local default = key == 'name' and (view.name or '') or (view.description or '')
  input_or_cancel({ prompt = (key == 'name' and 'Name: ' or 'Description: '), default = default }, function(value)
    local old = view.name or ''
    run_op(st, OP.FIELD, 0, key .. '\n' .. value, {}, function(result)
      if result and key == 'name' and value ~= old then
        run_op(st, OP.RENAMED, 0, old, {}, nil)
      end
    end)
  end)
end

local function reveal_source(st, slice_line, own)
  local abs = slice_line
  if st.is_wtg and not own then
    abs = st.at[slice_line] or slice_line
  end
  local win = vim.fn.bufwinid(st.src_buf)
  if win ~= -1 then
    vim.api.nvim_set_current_win(win)
  else
    vim.cmd('split')
    vim.api.nvim_win_set_buf(0, st.src_buf)
  end
  pcall(vim.api.nvim_win_set_cursor, 0, { math.max(abs, 1), 0 })
end

local function convert_custom(st)
  local name = st.is_wtg and (st.map and st.map.triggers[st.picked]
    and st.map.triggers[st.picked].name) or util.basename(st.src_path):gsub('%.trg$', '')
  vim.ui.select({ 'Convert' }, {
    prompt = ('Convert %s to custom text? Its events, conditions and actions become its JASS.'):format(name or 'the trigger'),
  }, function(choice)
    if choice ~= 'Convert' then return end
    run_op(st, OP.CONVERT, 0, '', {}, function(result)
      if result then
        schedule_refresh(st, 30)
        vim.defer_fn(function() open_code(st) end, 120)
      end
    end)
  end)
end

local function context_action(st)
  local row, lnum = cur_row(st)
  if not row then return end
  if row.type == 'field' then return field_edit(st, row) end
  if row.type == 'variable' then return edit_variable(st, row.var) end
  if row.type == 'varheading' then
    return variable_arg_flow(st, nil, function(fields)
      run_op(st, OP.NEW_VARIABLE, 0, table.concat(fields, '\n'), {}, nil)
    end)
  end
  if row.type == 'problems' then return reveal_source(st, row.line, false) end
  if row.type == 'customnote' then return open_code(st) end
  if row.type == 'heading' then
    return new_at_place(st, row.kind, ('%d %d %d'):format(0, row.kind, row.count))
  end
  if row.type == 'block' then
    return new_at_place(st, row.kind, ('%d %d %d'):format(row.parent, row.group, row.count))
  end
  if row.type == 'node' then
    if not row.subline and row.values and #row.values > 0 then
      local win = vim.fn.bufwinid(st.view_buf)
      local col = win ~= -1 and vim.api.nvim_win_get_cursor(win)[2] or 0
      for _, v in ipairs(row.values) do
        if col >= v.start and col < v['end'] then
          return set_param_flow(st, row, v.path)
        end
      end
    end
    if row.node.code then return open_code(st) end
    -- Replace the function (catalog of its kind).
    return pick_from_catalog(st, row.node.kind, 'Replace with:', function(name)
      if name then run_op(st, OP.REPLACE, row.node.line, name, {}, nil) end
    end)
  end
  _ = lnum
end

local function help_float()
  util.float({
    'Trigger view keys:',
    '  <CR>      on a value: edit it · on a line: replace function',
    '            on a field/variable: edit · on a heading/block: new in it',
    '  e         toggle on/off        x  delete       y copy    Y cut',
    '  p         paste after          <M-j>/<M-k> move line',
    '  o / O     new after / before   n  new variable',
    '  gc        convert to custom text (then opens its code)',
    '  gt        show in the text     q  close        ?  this help',
    'Visual selection extends toggle/delete/copy/move.',
  }, { title = 'WC3: Trigger Editor', enter = true })
end

local function bind_view_keys(st)
  local buf = st.view_buf
  if vim.b[buf].neowar_bound then return end
  vim.b[buf].neowar_bound = true
  local function map(lhs, fn)
    if not lhs then return end
    vim.keymap.set({ 'n', 'x' }, lhs, function()
      if vim.api.nvim_buf_is_valid(buf) then fn() end
    end, { buffer = buf, nowait = true, silent = true })
  end
  map(km('trigger_view', 'context', '<CR>'), function() context_action(st) end)
  map(km('trigger_view', 'toggle', 'e'), function() op_toggle(st) end)
  map(km('trigger_view', 'delete', 'x'), function() op_delete(st) end)
  map(km('trigger_view', 'copy', 'y'), function() op_copy(st, false) end)
  map(km('trigger_view', 'cut', 'Y'), function() op_copy(st, true) end)
  map(km('trigger_view', 'paste', 'p'), function() op_paste(st) end)
  map(km('trigger_view', 'move_up', '<M-k>'), function() op_move(st, 'up') end)
  map(km('trigger_view', 'move_down', '<M-j>'), function() op_move(st, 'down') end)
  map(km('trigger_view', 'move_up_alt', '<A-Up>'), function() op_move(st, 'up') end)
  map(km('trigger_view', 'move_down_alt', '<A-Down>'), function() op_move(st, 'down') end)
  map(km('trigger_view', 'new_after', 'o'), function() op_new_relative(st, true) end)
  map(km('trigger_view', 'new_before', 'O'), function() op_new_relative(st, false) end)
  map(km('trigger_view', 'new_variable', 'n'), function()
    variable_arg_flow(st, nil, function(fields)
      run_op(st, OP.NEW_VARIABLE, 0, table.concat(fields, '\n'), {}, nil)
    end)
  end)
  map(km('trigger_view', 'convert', 'gc'), function() convert_custom(st) end)
  map(km('trigger_view', 'text', 'gt'), function()
    local row = cur_row(st)
    if row and row.node then reveal_source(st, row.node.line, false) end
  end)
  map(km('trigger_view', 'help', '?'), function() help_float() end)
  local close = km('trigger_view', 'close', 'q')
  if close then
    vim.keymap.set('n', close, function()
      for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        pcall(vim.api.nvim_win_close, win, true)
      end
    end, { buffer = buf, nowait = true, silent = true })
  end
  vim.api.nvim_create_autocmd('CursorMoved', {
    buffer = buf,
    callback = function()
      local row = st.rows[vim.api.nvim_win_get_cursor(0)[1]]
      if row and row.node then st.last_node_line = row.node.line end
    end,
  })
end

-- ------------------------------------------------------------ tree actions

local function tree_cur(st)
  local win = vim.fn.bufwinid(st.tree_buf)
  local line = win ~= -1 and vim.api.nvim_win_get_cursor(win)[1] or 1
  return st.tree_rows[line], line
end

local function pick_trigger(st, nth, focus_view)
  st.picked = nth
  render_tree(st)
  M.refresh(st)
  if focus_view then
    local win = vim.fn.bufwinid(st.view_buf)
    if win ~= -1 then vim.api.nvim_set_current_win(win) end
  end
end

local function tree_move_swap(st, dir)
  local row = tree_cur(st)
  if not row or row.type ~= 'trigger' then return end
  local triggers = st.map.triggers or {}
  local nth = row.nth
  if dir == 'up' then
    -- Places are 1-based (Lua index == place), counted before the move.
    local prev = nil
    for i = nth - 1, 1, -1 do
      if triggers[i].category == row.category then prev = i break end
    end
    if not prev then return end
    run_op(st, OP.MOVE_TRIGGER, 0, ('%d\n%d\n%d'):format(nth, row.category, prev), {}, nil)
  else
    local nxt = nil
    for i = nth + 1, #triggers do
      if triggers[i].category == row.category then nxt = i break end
    end
    if not nxt then return end
    local before = (nxt + 1 <= #triggers) and (nxt + 1) or 0
    run_op(st, OP.MOVE_TRIGGER, 0, ('%d\n%d\n%d'):format(nth, row.category, before), {}, nil)
  end
end

local function bind_tree_keys(st)
  local buf = st.tree_buf
  if not buf or vim.b[buf].neowar_bound then return end
  vim.b[buf].neowar_bound = true
  local function map(lhs, fn)
    vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  map('<CR>', function()
    local row = tree_cur(st)
    if not row then return end
    if row.type == 'trigger' then
      pick_trigger(st, row.nth, true)
    elseif row.type == 'variable' then
      edit_variable(st, row.var)
    end
  end)
  map('nc', function()
    input_or_cancel({ prompt = 'New category name: ' }, function(name)
      run_op(st, OP.NEW_CATEGORY, 0, name, {}, nil)
    end)
  end)
  map('nt', function()
    local row = tree_cur(st)
    local cat = row and row.category or (row and row.index) or 0
    input_or_cancel({ prompt = 'New trigger name: ' }, function(name)
      run_op(st, OP.NEW_TRIGGER, 0, cat .. '\n' .. name, {}, nil)
    end)
  end)
  map('rc', function()
    local row = tree_cur(st)
    if not row or row.type ~= 'category' then return end
    input_or_cancel({ prompt = 'Category name: ', default = row.name }, function(name)
      run_op(st, OP.RENAME_CATEGORY, 0, row.index .. '\n' .. name, {}, nil)
    end)
  end)
  map('dd', function()
    local row = tree_cur(st)
    if not row then return end
    if row.type == 'trigger' then
      vim.ui.select({ 'Delete' }, { prompt = ('Delete the trigger %s?'):format(row.name) }, function(choice)
        if choice == 'Delete' then run_op(st, OP.DELETE_TRIGGER, 0, '', {}, nil) end
      end)
    elseif row.type == 'category' then
      vim.ui.select({ 'Delete' }, {
        prompt = ('Delete the category %s%s?'):format(row.name, row.count > 0 and (' and its ' .. row.count .. ' trigger' .. (row.count == 1 and '' or 's')) or ''),
      }, function(choice)
        if choice == 'Delete' then run_op(st, OP.DELETE_CATEGORY, 0, tostring(row.index), {}, nil) end
      end)
    elseif row.type == 'variable' then
      change_variable_flow(st, row.var.line, '', true, nil)
    end
  end)
  map('mv', function()
    local row = tree_cur(st)
    if not row or row.type ~= 'trigger' then return end
    local cats = st.map.categories or {}
    local labels = {}
    for _, c in ipairs(cats) do labels[#labels + 1] = c.name end
    if #labels == 0 then return end
    vim.ui.select(labels, { prompt = 'Move trigger to category:' }, function(picked)
      for _, c in ipairs(cats) do
        if c.name == picked then
          run_op(st, OP.MOVE_TRIGGER, 0, ('%d\n%d\n0'):format(row.nth, c.index), {}, nil)
        end
      end
    end)
  end)
  map('<M-k>', function() tree_move_swap(st, 'up') end)
  map('<M-j>', function() tree_move_swap(st, 'down') end)
  map('<A-Up>', function() tree_move_swap(st, 'up') end)
  map('<A-Down>', function() tree_move_swap(st, 'down') end)
  vim.keymap.set('n', 'q', function()
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      pcall(vim.api.nvim_win_close, win, true)
    end
  end, { buffer = buf, nowait = true, silent = true })
end

-- ------------------------------------------------------------ open

local function ensure_buffer_named(name, ft)
  local buf = vim.fn.bufnr(name)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, name)
  end
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  if ft then vim.bo[buf].filetype = ft end
  return buf
end

local function resolve_source(arg_path)
  local path = arg_path and vim.fn.expand(arg_path) or nil
  local buf = nil
  if not path then
    buf = vim.api.nvim_get_current_buf()
    local name = vim.api.nvim_buf_get_name(buf)
    -- Already in a view/tree of some state? Reuse its source.
    for _, st in pairs(states) do
      if st.view_buf == buf or st.tree_buf == buf then
        return st.src_buf, st
      end
    end
    local _, p = util.id_and_path(name)
    path = p ~= '' and p or nil
    if not buf or not path then return nil end
    if util.ext_of(path) == 'wct' then
      path = util.join(util.dirname(path), 'war3map.wtg')
      buf = find_loaded_buffer(path)
    end
  end
  if not path then return nil end
  local ext = util.ext_of(path)
  if ext == 'wct' then path = util.join(util.dirname(path), 'war3map.wtg') end
  buf = buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) ~= '' and buf or find_loaded_buffer(path)
  if not buf then
    if util.ext_of(path) == 'wtg' then
      vim.cmd('split')
      vim.cmd.edit('wc3obj://' .. path)
    else
      vim.cmd('split')
      vim.cmd.edit(vim.fn.fnameescape(path))
    end
    buf = vim.api.nvim_get_current_buf()
  end
  return buf, nil
end

--- Open (or reveal) the trigger view of `arg` (a .wtg/.trg path or
--- buffer; default: the current buffer's).
function M.open(arg)
  local src_buf, existing = resolve_source(arg and arg.path)
  if existing then src_buf = existing.src_buf end
  if not src_buf then
    return util.notify('WC3: open a trigger file (.wtg/.trg) first.', vim.log.levels.WARN)
  end
  local name = vim.api.nvim_buf_get_name(src_buf)
  local src_id, src_path = util.id_and_path(name)
  local is_wtg = util.ext_of(src_path) == 'wtg'
  local st = states[src_id]
  if not st then
    st = new_state(src_buf, src_id, src_path, is_wtg)
    local refresh_debounced = util.debounce(300, function()
      if vim.api.nvim_buf_is_valid(st.view_buf or -1) then M.refresh(st) end
    end)
    vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
      buffer = src_buf,
      callback = refresh_debounced,
    })
  else
    st.src_buf = src_buf
  end

  st.view_buf = ensure_buffer_named('wc3view://' .. src_path, 'text')
  bind_view_keys(st)
  if is_wtg then
    st.tree_buf = ensure_buffer_named('wc3tree://' .. src_path, 'text')
    bind_tree_keys(st)
    local tree_win = vim.fn.bufwinid(st.tree_buf)
    local view_win = vim.fn.bufwinid(st.view_buf)
    if tree_win == -1 then
      vim.cmd('topleft vertical split')
      vim.api.nvim_win_set_buf(0, st.tree_buf)
      vim.api.nvim_win_set_width(0, 36)
    end
    if view_win == -1 then
      vim.cmd('vsplit')
      vim.api.nvim_win_set_buf(0, st.view_buf)
    else
      vim.api.nvim_set_current_win(view_win)
    end
  else
    local view_win = vim.fn.bufwinid(st.view_buf)
    if view_win == -1 then
      vim.cmd('vsplit')
      vim.api.nvim_win_set_buf(0, st.view_buf)
    else
      vim.api.nvim_set_current_win(view_win)
    end
  end
  M.refresh(st)
  return st
end

--- `:Wc3CustomPiece [trigger name]`: the picked (or named) trigger's
--- code piece, or the header with `header`.
function M.open_piece_command(arg)
  local name = arg and arg.path ~= '' and arg.path or nil
  if name == 'header' then name = nil end
  local buf = vim.api.nvim_get_current_buf()
  local st = nil
  for _, s in pairs(states) do
    if s.view_buf == buf or s.tree_buf == buf or s.src_buf == buf then st = s break end
  end
  if not st then
    local src_buf = resolve_source(nil)
    if src_buf then
      local id = util.id_and_path(vim.api.nvim_buf_get_name(src_buf))
      st = states[id]
      if not st then
        local _, path = util.id_and_path(vim.api.nvim_buf_get_name(src_buf))
        st = new_state(src_buf, id, path, util.ext_of(path) == 'wtg')
      end
    end
  end
  if not st then return util.notify('WC3: open the triggers first.', vim.log.levels.WARN) end
  if not st.is_wtg then
    return open_code(st)
  end
  if name == nil then
    -- The picked trigger if it is custom text, else the header when the
    -- caller passed no name from a view; a bare command opens the
    -- picked trigger's piece.
    if st.map and st.map.triggers and st.map.triggers[st.picked] then
      name = st.map.triggers[st.picked].name
    end
  end
  M.open_piece(st, name)
end

function M.convert_custom_command()
  local buf = vim.api.nvim_get_current_buf()
  for _, st in pairs(states) do
    if st.view_buf == buf or st.src_buf == buf then
      return convert_custom(st)
    end
  end
  local src_buf = resolve_source(nil)
  if src_buf then
    local id, path = util.id_and_path(vim.api.nvim_buf_get_name(src_buf))
    local st = states[id] or new_state(src_buf, id, path, util.ext_of(path) == 'wtg')
    return convert_custom(st)
  end
  util.notify('WC3: open a trigger first.', vim.log.levels.WARN)
end

M.register = register_piece_autocmds
register_piece_autocmds()

M._states = states
M._pieces = pieces

return M
