-- Shared UI primitives and theme for neowar's optional buffer views
-- (`:Wc3Hub`, the settings form, the object editor, transient menus):
--   * theme-aware highlight groups (panel tints, focus bar, tabs,
--     file/type icons) derived from the active colorscheme
--   * opening a buffer in a tab / split / vsplit / float (`open_buf`)
--   * foldable sections and nested tree nodes with per-line actions,
--     icons, highlights and cursor restoration by key (`render`)
--   * transient key menus (`menu`)
--   * the window title/hint bar, active on the focused window
--   * the refresh bus over the public `User` events (`on_refresh`)
-- Pure Lua over built-in Neovim APIs; no UI plugin is required
-- (Telescope stays an optional picker backend in `pick.lua`).

local util = require('neowar.util')
local events = require('neowar.events')

local M = {}

local ns = vim.api.nvim_create_namespace('neowar-ui')

--- Highlight groups the views use.
M.hl = {
  title = 'NeowarUiTitle',
  header = 'NeowarUiHeader',
  section = 'NeowarUiSection',
  section_bar = 'NeowarSectionBar',
  muted = 'NeowarUiMuted',
  key = 'NeowarUiKey',
  error = 'NeowarUiError',
  warn = 'NeowarUiWarn',
  ok = 'NeowarUiOk',
  link = 'NeowarUiLink',
  accent = 'NeowarUiAccent',
  bar = 'NeowarWinbar',
  bar_active = 'NeowarWinbarActive',
  label = 'NeowarUiLabel',
  value = 'NeowarUiValue',
  bullet = 'NeowarUiBullet',
  hero = 'NeowarHero',
  hero_title = 'NeowarHeroTitle',
  menu = 'NeowarMenu',
  menu_border = 'NeowarMenuBorder',
  icon_jass = 'NeowarUiIconJass',
  icon_lua = 'NeowarUiIconLua',
  icon_script = 'NeowarUiIconScript',
  icon_trigger = 'NeowarUiIconTrigger',
  icon_object = 'NeowarUiIconObject',
  icon_map = 'NeowarUiIconMap',
  icon_scenario = 'NeowarUiIconScenario',
  icon_meta = 'NeowarUiIconMeta',
  icon_action = 'NeowarUiIconAction',
  icon_build = 'NeowarUiIconBuild',
  icon_diag = 'NeowarUiIconDiag',
  icon_settings = 'NeowarUiIconSettings',
  icon_hub = 'NeowarUiIconHub',
}

local function mix(c1, c2, t)
  local function ch(c, shift)
    return math.floor((c or 0) / (2 ^ shift)) % 256
  end
  local r = math.floor(ch(c1, 16) * (1 - t) + ch(c2, 16) * t + 0.5)
  local g = math.floor(ch(c1, 8) * (1 - t) + ch(c2, 8) * t + 0.5)
  local b = math.floor(ch(c1, 0) * (1 - t) + ch(c2, 0) * t + 0.5)
  return r * 65536 + g * 256 + b
end

local function get_hl(name)
  local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = name })
  if ok and type(h) == 'table' then return h end
  return {}
end

local function first_fg(names, fallback)
  for _, n in ipairs(names) do
    local h = get_hl(n)
    if h.fg then return h.fg end
  end
  return fallback
end

local function set_hl(name, spec)
  pcall(vim.api.nvim_set_hl, 0, name, spec)
end

local function link_hl(group, link)
  set_hl(group, { link = link, default = true })
end

function M.setup_highlights()
  local normal = get_hl('Normal')
  local bg, fg = normal.bg, normal.fg
  local accent = first_fg({ 'Directory', 'Function', 'Title', 'Special' }, fg or 0x88aaff)
  local muted = first_fg({ 'Comment', 'LineNr' }, fg or 0x888888)
  local red = first_fg({ 'DiagnosticError', 'ErrorMsg' }, 0xff5555)
  local yellow = first_fg({ 'DiagnosticWarn', 'WarningMsg' }, 0xffcc66)
  local green = first_fg({ 'DiagnosticOk', 'String' }, 0x88cc88)
  local blue = first_fg({ 'Function', 'Directory' }, accent)
  local cyan = first_fg({ 'Type', 'Special' }, accent)
  local magenta = first_fg({ 'Statement', 'Keyword' }, accent)
  if bg and fg then
    local panel = mix(bg, fg, 0.035)
    local panel_active = mix(bg, fg, 0.065)
    set_hl('NeowarWinbar', { bg = mix(bg, fg, 0.10), fg = muted, bold = true })
    set_hl('NeowarWinbarActive', {
      bg = mix(mix(bg, accent, 0.22), fg, 0.04), fg = fg, bold = true,
    })
    set_hl('NeowarSectionBar', { bg = mix(bg, accent, 0.11), fg = accent, bold = true })
    set_hl('NeowarHero', { bg = mix(bg, accent, 0.18), fg = fg })
    set_hl('NeowarMenu', { bg = mix(bg, fg, 0.06), fg = fg })
    set_hl('NeowarMenuBorder', { fg = accent, bg = mix(bg, fg, 0.06) })
    set_hl('NeowarUiTitle', { fg = fg, bold = true })
    set_hl('NeowarUiHeader', { fg = accent, bold = true })
    set_hl('NeowarUiSection', { fg = accent, bold = true })
    set_hl('NeowarUiMuted', { fg = muted })
    set_hl('NeowarUiKey', { fg = cyan, bold = true })
    set_hl('NeowarUiAccent', { fg = accent, bold = true })
    set_hl('NeowarUiLabel', { fg = muted })
    set_hl('NeowarUiValue', { fg = fg })
    set_hl('NeowarUiBullet', { fg = accent })
    set_hl('NeowarHeroTitle', { fg = accent, bold = true })
    set_hl('NeowarUiError', { fg = red, bold = true })
    set_hl('NeowarUiWarn', { fg = yellow })
    set_hl('NeowarUiOk', { fg = green })
    set_hl('NeowarUiLink', { fg = blue, underline = true })
    set_hl('NeowarUiIconJass', { fg = blue, bold = true })
    set_hl('NeowarUiIconLua', { fg = cyan, bold = true })
    set_hl('NeowarUiIconScript', { fg = magenta, bold = true })
    set_hl('NeowarUiIconTrigger', { fg = yellow, bold = true })
    set_hl('NeowarUiIconObject', { fg = green, bold = true })
    set_hl('NeowarUiIconMap', { fg = accent, bold = true })
    set_hl('NeowarUiIconScenario', { fg = green, bold = true })
    set_hl('NeowarUiIconMeta', { fg = muted, bold = true })
    set_hl('NeowarUiIconAction', { fg = cyan, bold = true })
    set_hl('NeowarUiIconBuild', { fg = green, bold = true })
    set_hl('NeowarUiIconDiag', { fg = red, bold = true })
    set_hl('NeowarUiIconSettings', { fg = magenta, bold = true })
    set_hl('NeowarUiIconHub', { fg = blue, bold = true })
  else
    link_hl('NeowarWinbar', 'WinBarNC')
    link_hl('NeowarWinbarActive', 'WinBar')
    link_hl('NeowarSectionBar', 'Title')
    link_hl('NeowarHero', 'Title')
    link_hl('NeowarMenu', 'NormalFloat')
    link_hl('NeowarMenuBorder', 'FloatBorder')
    link_hl('NeowarUiTitle', 'Title')
    link_hl('NeowarUiHeader', 'Title')
    link_hl('NeowarUiSection', 'Title')
    link_hl('NeowarUiMuted', 'Comment')
    link_hl('NeowarUiKey', 'Special')
    link_hl('NeowarUiAccent', 'Statement')
    link_hl('NeowarUiLabel', 'Comment')
    link_hl('NeowarUiValue', 'Normal')
    link_hl('NeowarUiBullet', 'Special')
    link_hl('NeowarHeroTitle', 'Title')
    link_hl('NeowarUiError', 'DiagnosticError')
    link_hl('NeowarUiWarn', 'DiagnosticWarn')
    link_hl('NeowarUiOk', 'DiagnosticOk')
    link_hl('NeowarUiLink', 'Underlined')
    link_hl('NeowarUiIconJass', 'Function')
    link_hl('NeowarUiIconLua', 'Type')
    link_hl('NeowarUiIconScript', 'Keyword')
    link_hl('NeowarUiIconTrigger', 'Special')
    link_hl('NeowarUiIconObject', 'String')
    link_hl('NeowarUiIconMap', 'Directory')
    link_hl('NeowarUiIconScenario', 'String')
    link_hl('NeowarUiIconMeta', 'Comment')
    link_hl('NeowarUiIconAction', 'Special')
    link_hl('NeowarUiIconBuild', 'String')
    link_hl('NeowarUiIconDiag', 'DiagnosticError')
    link_hl('NeowarUiIconSettings', 'Keyword')
    link_hl('NeowarUiIconHub', 'Function')
  end
end

-- ------------------------------------------------------------ buffers

local function find_buf(name)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b) == name then
      return b
    end
  end
  return -1
end
M.find_buf = find_buf

--- A named scratch buffer for a UI view (nofile, no swapfile, hidden
--- when its window closes). `opts.bufhidden` defaults to `hide`.
function M.ensure_buf(name, ft, opts)
  opts = opts or {}
  local buf = find_buf(name)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    pcall(vim.api.nvim_buf_set_name, buf, name)
  end
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].bufhidden = opts.bufhidden or 'hide'
  if ft then vim.bo[buf].filetype = ft end
  vim.b[buf].neowar_ui = true
  return buf
end

--- Close every window showing `buf`.
function M.close_windows(buf)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local wins = vim.fn.win_findbuf(buf)
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
  end
end

--- Open `buf` in a window: `kind` is `tab`, `split`, `split_above`,
--- `vsplit`, `float`, `replace`, `auto` (`vsplit` when wide, else
--- `split`) or `current` (alias of `replace`). An already displayed
--- buffer is focused unless `opts.reuse == false`. `opts.win` puts
--- the buffer into an existing window. Returns the window id.
function M.open_buf(buf, kind, opts)
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(buf) then return nil end
  local focus = opts.focus ~= false
  if opts.win and vim.api.nvim_win_is_valid(opts.win) then
    vim.api.nvim_win_set_buf(opts.win, buf)
    if focus then vim.api.nvim_set_current_win(opts.win) end
    return opts.win
  end
  local existing = vim.fn.bufwinid(buf)
  if existing ~= -1 and opts.reuse ~= false then
    if focus then vim.api.nvim_set_current_win(existing) end
    return existing
  end
  kind = kind or 'split'
  if kind == 'auto' then
    kind = vim.o.columns >= 120 and 'vsplit' or 'split'
  elseif kind == 'floating' then
    kind = 'float'
  elseif kind == 'tabnew' then
    kind = 'tab'
  elseif kind == 'above' then
    kind = 'split_above'
  elseif kind == 'current' then
    kind = 'replace'
  end
  local win
  if kind == 'tab' then
    vim.cmd('tab split')
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
  elseif kind == 'replace' then
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
  elseif kind == 'vsplit' then
    vim.cmd('vsplit')
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    if opts.width then pcall(vim.api.nvim_win_set_width, win, opts.width) end
  elseif kind == 'split_above' then
    vim.cmd('aboveleft split')
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    if opts.height then pcall(vim.api.nvim_win_set_height, win, opts.height) end
  elseif kind == 'float' then
    local cols, lines = vim.o.columns, vim.o.lines
    local width = opts.width or math.floor(cols * 0.8)
    local height = opts.height or math.floor(lines * 0.8)
    if width > 0 and width < 1 then width = math.floor(cols * width) end
    if height > 0 and height < 1 then height = math.floor(lines * height) end
    width = math.max(math.min(width, cols), math.min(20, cols))
    height = math.max(math.min(height, lines - 2), math.min(4, lines - 2))
    local row = math.max(0, math.floor((lines - height) / 2) - 1)
    local col = math.max(0, math.floor((cols - width) / 2))
    win = vim.api.nvim_open_win(buf, focus, {
      relative = 'editor', width = width, height = height, row = row, col = col,
      border = opts.border or 'rounded', title = opts.title,
      title_pos = opts.title and 'center' or nil, style = 'minimal',
      zindex = opts.zindex,
    })
  else
    vim.cmd('split')
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    if opts.height then pcall(vim.api.nvim_win_set_height, win, opts.height) end
  end
  if focus then vim.api.nvim_set_current_win(win) end
  return win
end

-- ------------------------------------------------------------ panels

-- Window bar title/hints are kept per buffer, so replacing the buffer in a
-- window (hub -> file/form/object editor and back) updates or clears the
-- window-local winbar automatically.
local buf_bars = {}

local function apply_bar(win)
  if not (win and vim.api.nvim_win_is_valid(win)) then return end
  local buf = vim.api.nvim_win_get_buf(win)
  local bar = buf_bars[buf]
  if bar then
    local active = vim.api.nvim_get_current_win() == win
    pcall(function() vim.wo[win].winbar = M.make_winbar(bar.title, bar.hints, active) end)
    vim.w[win].neowar_bar_set = true
  elseif vim.w[win].neowar_bar_set then
    vim.w[win].neowar_bar_set = false
    pcall(vim.api.nvim_win_call, win, function()
      pcall(vim.cmd, 'setlocal winbar<')
    end)
  end
end

-- ------------------------------------------------------------ sections/tree

local views = {} -- buf -> {folded, collapsed, sections, opts, actions, keys}

local function view_of(buf)
  local v = views[buf]
  if not v then
    v = { folded = {}, collapsed = {}, actions = {}, keys = {} }
    views[buf] = v
    vim.api.nvim_create_autocmd('BufWipeout', {
      buffer = buf, once = true,
      callback = function() views[buf] = nil end,
    })
  end
  return v
end

--- Render `sections` into `buf`:
---   section = { id, title, info, icon, folded, items }
---   item = { text, hl, segments, icon, action, key, noindent, blank,
---            children, collapsed, info, line_hl }
--- `children` makes the item a foldable tree node. `icon` is a string or
--- `{ glyph, hl }`; actionable leaf items get a colored `›` bullet
--- automatically unless `noicon` is set. `opts.header`/`opts.footer`
--- are plain item lists. Fold/node and cursor state survive re-renders.
function M.render(buf, sections, opts)
  if not vim.api.nvim_buf_is_valid(buf) then return nil end
  opts = opts or {}
  sections = sections or {}
  local view = view_of(buf)
  local win = vim.fn.bufwinid(buf)
  local old_key, old_line = nil, nil
  if win ~= -1 then
    local cur = vim.api.nvim_win_get_cursor(win)[1]
    old_line = cur
    old_key = view.keys and view.keys[cur] or nil
  end
  local lines, actions, keys, marks = {}, {}, {}, {}

  local function add_line(text, action, key)
    local lnum = #lines + 1
    lines[lnum] = text
    if key then keys[lnum] = key end
    if action then actions[lnum] = action end
    return lnum
  end

  local function icon_of(it)
    if it.icon == nil then
      if it.action and not it.noicon then return { '›', M.hl.bullet } end
      return nil
    end
    if type(it.icon) == 'table' then
      return { it.icon[1] or it.icon.glyph or it.icon.text,
        it.icon[2] or it.icon.hl }
    end
    return { tostring(it.icon), M.hl.bullet }
  end

  local push_item
  push_item = function(raw, fallback_key, level)
    if type(raw) == 'string' then raw = { text = raw } end
    local it = raw
    if it.blank then
      add_line('', nil, nil)
      return
    end
    local key = it.key or fallback_key
    local is_node = it.children ~= nil
    local collapsed = false
    if is_node then
      if view.collapsed[key] == nil then
        view.collapsed[key] = it.collapsed == true
      end
      collapsed = view.collapsed[key] == true
    end
    local parts = {}
    local function part(s, hl)
      if s and s ~= '' then parts[#parts + 1] = { s, hl } end
    end
    local indent = ''
    if not it.noindent and level > 0 then
      indent = string.rep('  ', level)
    end
    part(indent, nil)
    if is_node then
      part(collapsed and '▸ ' or '▾ ', M.hl.bullet)
    end
    local ic = icon_of(it)
    if ic and ic[1] then part(tostring(ic[1]) .. ' ', ic[2]) end
    if it.segments then
      for _, seg in ipairs(it.segments) do
        part(tostring(seg.text or seg[1] or ''), seg.hl or seg[2])
      end
    else
      part(tostring(it.text or ''), it.hl)
    end
    if is_node and it.info and it.info ~= '' then
      part('  ' .. tostring(it.info), M.hl.muted)
    end
    local full = {}
    for _, p in ipairs(parts) do full[#full + 1] = p[1] end
    local text = table.concat(full)
    local action = nil
    if is_node then
      action = function()
        view.collapsed[key] = not view.collapsed[key]
        M.render(buf, view.sections, view.opts)
      end
    else
      action = it.action
    end
    local lnum = add_line(text, action, key)
    if it.line_hl then marks[#marks + 1] = { lnum - 1, it.line_hl, 0, -1 } end
    local col = 0
    for _, p in ipairs(parts) do
      local s, hl = p[1], p[2]
      if hl and s ~= '' then
        marks[#marks + 1] = { lnum - 1, hl, col, col + #s }
      end
      col = col + #s
    end
    if is_node and not collapsed then
      for ii, child in ipairs(it.children) do
        push_item(child, key .. ':' .. tostring(ii), level + 1)
      end
    end
  end

  for i, it in ipairs(opts.header or {}) do
    push_item(it, 'header:' .. tostring(i), 0)
  end
  for si, sec in ipairs(sections) do
    if si > 1 and #lines > 0 and lines[#lines] ~= '' then add_line('', nil, nil) end
    local sid = sec.id or tostring(si)
    if view.folded[sid] == nil then view.folded[sid] = sec.folded == true end
    local folded = view.folded[sid] == true
    local title = tostring(sec.title or sid)
    local info = sec.info and sec.info ~= '' and ('  ' .. tostring(sec.info)) or ''
    local mark = folded and '▸ ' or '▾ '
    local ic = nil
    if sec.icon then
      if type(sec.icon) == 'table' then
        ic = { sec.icon[1] or sec.icon.glyph, sec.icon[2] or sec.icon.hl }
      else
        ic = { tostring(sec.icon), M.hl.bullet }
      end
    end
    local head_text = mark
    local marks_head = { { mark, M.hl.bullet } }
    if ic and ic[1] then
      head_text = head_text .. tostring(ic[1]) .. ' '
      marks_head[#marks_head + 1] = { tostring(ic[1]) .. ' ', ic[2] }
    end
    head_text = head_text .. title
    marks_head[#marks_head + 1] = { title, M.hl.header }
    local info_text = ''
    if info ~= '' then
      info_text = info
      head_text = head_text .. info
      marks_head[#marks_head + 1] = { info, M.hl.muted }
    end
    local lnum = add_line(head_text, nil, 'sec:' .. sid)
    marks[#marks + 1] = { lnum - 1, M.hl.section_bar, 0, -1 }
    local col = 0
    for _, p in ipairs(marks_head) do
      if p[2] and p[1] ~= '' then
        marks[#marks + 1] = { lnum - 1, p[2], col, col + #p[1] }
      end
      col = col + #p[1]
    end
    actions[lnum] = function() M.toggle(buf, sid) end
    if not folded then
      for ii, it in ipairs(sec.items or {}) do
        if type(it) == 'string' then it = { text = it } end
        push_item(it, sid .. ':' .. tostring(ii), 1)
      end
    end
  end
  for i, it in ipairs(opts.footer or {}) do
    push_item(it, 'footer:' .. tostring(i), 0)
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_add_highlight, buf, ns, m[2], m[1], m[3], m[4])
  end
  view.sections = sections
  view.opts = opts
  view.actions = actions
  view.keys = keys
  if win ~= -1 and vim.api.nvim_win_is_valid(win) then
    local target = nil
    if old_key then
      for l, k in pairs(keys) do
        if k == old_key and (target == nil or l < target) then target = l end
      end
    end
    if not target then
      target = old_line and math.max(1, math.min(old_line, math.max(1, #lines))) or 1
    end
    pcall(vim.api.nvim_win_set_cursor, win, { target, 0 })
  end
  return view
end

--- Flip section `sid` of `buf`'s rendered view and re-render.
function M.toggle(buf, sid)
  local view = views[buf]
  if not view or not view.sections then return end
  view.folded[sid] = not view.folded[sid]
  M.render(buf, view.sections, view.opts)
end

function M.view(buf)
  return views[buf]
end

--- The action bound to 1-based line `lnum` (default: cursor line).
function M.action_at(buf, lnum)
  local view = views[buf]
  if not view then return nil end
  if not lnum then
    local win = vim.fn.bufwinid(buf)
    if win == -1 then return nil end
    lnum = vim.api.nvim_win_get_cursor(win)[1]
  end
  return view.actions[lnum]
end

--- Run the action on line `lnum` (default: cursor line). True if one ran.
function M.run(buf, lnum)
  local fn = M.action_at(buf, lnum)
  if fn then fn() return true end
  return false
end

-- ------------------------------------------------------------ menus

local active_menu = nil

--- Transient action menu (magit/neogit-style): `opts.title`, and
--- `opts.items = { {key='b', label='Build', desc='...', run=fn}, ... }`.
--- `<CR>` runs the item at the cursor, its key runs it from anywhere,
--- `q`/`<Esc>` closes. Returns `{win, buf, items, close(), choose(key)}`.
function M.menu(opts)
  opts = opts or {}
  local items = {}
  for _, raw in ipairs(opts.items or {}) do
    local it = type(raw) == 'string' and { label = raw } or raw
    if it.key or it.label then items[#items + 1] = it end
  end
  if #items == 0 then return nil end
  if active_menu and active_menu.close then pcall(active_menu.close) end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].bufhidden = 'wipe'
  local kw = 1
  for _, it in ipairs(items) do
    local k = tostring(it.key or ' ')
    if #k > kw then kw = #k end
  end
  local lines, marks = {}, {}
  for i, it in ipairs(items) do
    local key = it.key ~= nil and tostring(it.key) or ''
    local label = tostring(it.label or '')
    local desc = it.desc and it.desc ~= '' and ('  — ' .. tostring(it.desc)) or ''
    local c = 2
    local line = '  ' .. key .. string.rep(' ', kw - #key + 2) .. label .. desc
    lines[i] = line
    local l0 = i - 1
    if key ~= '' then marks[#marks + 1] = { l0, M.hl.key, c, c + #key } end
    local ls = c + kw + 2
    if label ~= '' then marks[#marks + 1] = { l0, M.hl.accent, ls, ls + #label } end
    if desc ~= '' then marks[#marks + 1] = { l0, M.hl.muted, ls + #label, #line } end
  end
  lines[#lines + 1] = ''
  local footer = ('  %d action(s) — <CR> run · q/<Esc> close'):format(#items)
  lines[#lines + 1] = footer
  marks[#marks + 1] = { #lines - 1, M.hl.muted, 0, #footer }
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local width = 30
  for _, l in ipairs(lines) do width = math.max(width, #l + 2) end
  local height = math.min(#lines, math.max(3, math.floor(vim.o.lines * 0.6)))
  local cols = math.max(20, vim.o.columns)
  local max_lines = math.max(4, vim.o.lines)
  width = math.min(width, math.max(20, math.floor(cols * 0.9)))
  local row = math.max(0, math.min(max_lines - height - 2,
    math.floor((max_lines - height) / 2)))
  local col = math.max(0, math.floor((cols - width) / 2))
  local title = opts.title and opts.title ~= '' and (' ' .. tostring(opts.title) .. ' ') or nil
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor', width = width, height = height, row = row, col = col,
    border = opts.border or 'rounded', title = title,
    title_pos = title and 'center' or nil, style = 'minimal', zindex = 200,
  })
  pcall(function()
    vim.wo[win].winhighlight = 'Normal:NeowarMenu,FloatBorder:NeowarMenuBorder,'
      .. 'FloatTitle:NeowarWinbarActive'
  end)
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true
  local mns = vim.api.nvim_create_namespace('neowar-ui-menu')
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_add_highlight, buf, mns, m[2], m[1], m[3], m[4])
  end
  local rec = { win = win, buf = buf, items = items }
  local closed = false
  local function close()
    if closed then return end
    closed = true
    if vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    if active_menu == rec then active_menu = nil end
  end
  rec.close = close
  local function run(it)
    if not it then return end
    close()
    if it.run then it.run() end
  end
  function rec.choose(key)
    if key == nil then return nil end
    local k = tostring(key)
    for _, it in ipairs(items) do
      if it.key ~= nil and tostring(it.key) == k then
        run(it)
        return it
      end
    end
    return nil
  end
  active_menu = rec
  for _, it in ipairs(items) do
    if it.key ~= nil then
      vim.keymap.set('n', tostring(it.key), function() run(it) end, {
        buffer = buf, nowait = true, silent = true, desc = it.label,
      })
    end
  end
  vim.keymap.set('n', '<CR>', function()
    local l = vim.api.nvim_win_get_cursor(win)[1]
    run(items[l])
  end, { buffer = buf, nowait = true, silent = true })
  for _, k in ipairs({ 'q', '<Esc>' }) do
    vim.keymap.set('n', k, close, { buffer = buf, nowait = true, silent = true })
  end
  pcall(vim.api.nvim_win_set_cursor, win, { 1, 0 })
  return rec
end

-- ------------------------------------------------------------ winbar

local function bar_escape(s)
  return tostring(s or ''):gsub('%%', '%%%%')
end

--- The winbar string for `title` and `hints` = `{ {key, label}, ... }`.
--- Uses a full-width tinted bar, brighter when `active`.
function M.make_winbar(title, hints, active)
  local bar = active and M.hl.bar_active or M.hl.bar
  local parts = {}
  if title and title ~= '' then parts[#parts + 1] = bar_escape(title) end
  local hs = {}
  for _, h in ipairs(hints or {}) do
    if h[1] and h[1] ~= '' then
      if h[2] and h[2] ~= '' then
        hs[#hs + 1] = bar_escape(h[1]) .. ' ' .. bar_escape(h[2])
      else
        hs[#hs + 1] = bar_escape(h[1])
      end
    end
  end
  local text = ' ' .. table.concat(parts, '  ')
  if #hs > 0 then text = text .. '   ' .. table.concat(hs, ' · ') end
  return '%#' .. bar .. '#' .. text .. ' %=%*'
end

--- Set `buf`'s title/hint bar on every window showing it (bright when
--- focused, dim otherwise). The bar follows the buffer: another buffer
--- replacing it in the window drops the bar.
function M.set_buf_hints(buf, title, hints)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  buf_bars[buf] = { title = title or '', hints = hints or {} }
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.api.nvim_win_is_valid(win) then apply_bar(win) end
  end
end

--- Set the title/hint bar for the buffer shown in `win`.
function M.set_hints(win, title, hints)
  if not (win and vim.api.nvim_win_is_valid(win)) then return end
  M.set_buf_hints(vim.api.nvim_win_get_buf(win), title, hints)
end

-- ------------------------------------------------------------ inline popups

local function popup_anchor(anchor_win, width, height)
  if not (anchor_win and vim.api.nvim_win_is_valid(anchor_win)) then
    anchor_win = vim.api.nvim_get_current_win()
  end
  local lnum = 1
  pcall(function()
    lnum = vim.api.nvim_win_get_cursor(anchor_win)[1]
  end)
  local pos = nil
  pcall(function() pos = vim.fn.screenpos(anchor_win, lnum, 1) end)
  local row, col = 1, 1
  if type(pos) == 'table' and pos.row and pos.row > 0 then
    row = pos.row -- below the cursor line (0-based)
    col = math.max(0, (pos.col or 1) - 1)
  end
  local cols, lines = vim.o.columns, vim.o.lines
  width = math.min(math.max(width, 20), math.max(20, cols - 4))
  col = math.min(math.max(col, 0), math.max(0, cols - width - 2))
  if row + height > lines - 1 then
    row = math.max(0, row - height - 1)
  end
  if row < 0 then row = 0 end
  return row, col, width
end

--- A small inline input overlay anchored at the cursor of `anchor_win`
--- (a single-line prompt for forms/editors). `<CR>` submits, `<Esc>` /
--- `<C-c>` cancels. `cb(value|nil)`. Returns `{win, buf, close,
--- submit(value?), cancel()}`.
function M.input_at(anchor_win, opts, cb)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = 'text'
  local default = tostring(opts.default or '')
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { default })
  local width = math.min(math.max(opts.width or 50, 20), math.max(20, vim.o.columns - 4))
  local row, col, w = popup_anchor(anchor_win, width, 3)
  local title = ' ' .. (opts.title or opts.prompt or 'Edit') .. ' '
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor', width = w, height = 1, row = row, col = col,
    border = opts.border or 'rounded', title = title, title_pos = 'left',
    style = 'minimal', zindex = 300,
  })
  pcall(function()
    vim.wo[win].winhighlight = 'Normal:NeowarMenu,FloatBorder:NeowarMenuBorder,'
      .. 'FloatTitle:NeowarWinbarActive'
    vim.wo[win].wrap = false
  end)
  local done = false
  local function close()
    if done then return end
    done = true
    if vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
  local function submit(value)
    if done then return end
    if value ~= nil and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { tostring(value) })
    end
    local v = nil
    if vim.api.nvim_buf_is_valid(buf) then
      v = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ''
    end
    close()
    if cb then cb(v) end
  end
  local function cancel()
    if done then return end
    close()
    if cb then cb(nil) end
  end
  for _, map in ipairs({ 'i', 'n' }) do
    vim.keymap.set(map, '<CR>', function() submit() end, {
      buffer = buf, nowait = true, silent = true,
    })
    vim.keymap.set(map, '<Esc>', cancel, { buffer = buf, nowait = true, silent = true })
    vim.keymap.set(map, '<C-c>', cancel, { buffer = buf, nowait = true, silent = true })
  end
  local rec = {
    win = win, buf = buf, close = close, cancel = cancel, submit = submit,
  }
  pcall(function()
    vim.api.nvim_win_set_cursor(win, { 1, #default })
    if #vim.api.nvim_list_uis() > 0 then vim.cmd('startinsert!') end
  end)
  return rec
end

--- A small choice popup anchored at the cursor of `anchor_win`
--- (`opts.title`, `opts.items = { {label, value, checked, desc} }`).
--- `j`/`k`/arrows move, `<CR>` chooses, `<Esc>`/`q` cancels. Returns
--- `{win, buf, items, choose(index), close()}`.
function M.choice_at(anchor_win, opts, cb)
  opts = opts or {}
  local items = {}
  for _, raw in ipairs(opts.items or {}) do
    local it = type(raw) == 'string' and { label = raw, value = raw } or raw
    if it.label ~= nil or it.value ~= nil then
      items[#items + 1] = it
    end
  end
  if #items == 0 then
    if cb then cb(nil) end
    return nil
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = 'text'
  local lines, marks = {}, {}
  local width = 30
  for i, it in ipairs(items) do
    local check = it.checked and '●' or '○'
    local label = tostring(it.label or it.value or '')
    local desc = it.desc and it.desc ~= '' and ('  — ' .. tostring(it.desc)) or ''
    local line = ' ' .. check .. ' ' .. label .. desc
    lines[i] = line
    width = math.max(width, #line + 2)
    marks[#marks + 1] = { i - 1, it.checked and M.hl.accent or M.hl.muted, 0, 5 }
    if label ~= '' then
      marks[#marks + 1] = { i - 1, M.hl.value, 5, 5 + #label }
    end
    if desc ~= '' then
      marks[#marks + 1] = { i - 1, M.hl.muted, 5 + #label, #line }
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local height = #lines
  local row, col, w = popup_anchor(anchor_win, width, height + 2)
  local title = ' ' .. (opts.title or 'Choose') .. ' '
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor', width = w, height = height, row = row, col = col,
    border = opts.border or 'rounded', title = title, title_pos = 'left',
    style = 'minimal', zindex = 300,
  })
  pcall(function()
    vim.wo[win].winhighlight = 'Normal:NeowarMenu,FloatBorder:NeowarMenuBorder,'
      .. 'FloatTitle:NeowarWinbarActive'
    vim.wo[win].wrap = false
    vim.wo[win].cursorline = true
  end)
  local ns = vim.api.nvim_create_namespace('neowar-ui-choice')
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_add_highlight, buf, ns, m[2], m[1], m[3], m[4])
  end
  local done = false
  local rec = { win = win, buf = buf, items = items }
  local function close()
    if done then return end
    done = true
    if vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
  rec.close = close
  function rec.choose(index)
    if done then return end
    local it = items[index]
    if not it then return rec.close() end
    close()
    if cb then cb(it.value ~= nil and it.value or it.label, it) end
    return it
  end
  local function choose_current()
    local l = 1
    if vim.api.nvim_win_is_valid(win) then
      l = vim.api.nvim_win_get_cursor(win)[1]
    end
    rec.choose(l)
  end
  local function move(d)
    local l = 1
    if vim.api.nvim_win_is_valid(win) then l = vim.api.nvim_win_get_cursor(win)[1] end
    l = math.max(1, math.min(#items, l + d))
    pcall(vim.api.nvim_win_set_cursor, win, { l, 0 })
  end
  vim.keymap.set('n', '<CR>', choose_current, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set('n', 'j', function() move(1) end, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set('n', 'k', function() move(-1) end, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set('n', '<Down>', function() move(1) end, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set('n', '<Up>', function() move(-1) end, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set('n', '<LeftMouse>', function()
    local p = vim.fn.getmousepos()
    if p and p.line and p.line >= 1 and p.line <= #items then rec.choose(p.line) end
  end, { buffer = buf, nowait = true, silent = true })
  for _, k in ipairs({ 'q', '<Esc>', '<C-c>' }) do
    vim.keymap.set('n', k, function()
      if done then return end
      close()
      if cb then cb(nil) end
    end, { buffer = buf, nowait = true, silent = true })
  end
  pcall(vim.api.nvim_win_set_cursor, win, { 1, 0 })
  return rec
end

-- ------------------------------------------------------------ refresh bus

local listeners, next_listener = {}, 0

local function run_refresh()
  local snapshot = {}
  for id, fn in pairs(listeners) do snapshot[#snapshot + 1] = { id, fn } end
  for _, pair in ipairs(snapshot) do
    if listeners[pair[1]] == pair[2] then pcall(pair[2]) end
  end
end

local request_debounced = util.debounce(200, run_refresh)

--- Subscribe to UI refresh signals (`User` events, focus, settings
--- writes, `:Wc3*` completions). Returns a listener id for off_refresh.
function M.on_refresh(fn)
  next_listener = next_listener + 1
  listeners[next_listener] = fn
  return next_listener
end

function M.off_refresh(id)
  listeners[id] = nil
end

--- Ask subscribed views to refresh (debounced 200 ms).
function M.request_refresh()
  request_debounced()
end

--- Install highlights and the `User`/focus/write/WinEnter autocmds
--- that drive the refresh bus and panel focus. Idempotent.
function M.setup()
  M.setup_highlights()
  if M._setup_done then return end
  M._setup_done = true
  local group = vim.api.nvim_create_augroup('neowar-ui-events', { clear = true })
  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = events.ALL,
    callback = function() M.request_refresh() end,
  })
  vim.api.nvim_create_autocmd('FocusGained', {
    group = group,
    callback = function() M.request_refresh() end,
  })
  vim.api.nvim_create_autocmd('BufWritePost', {
    group = group,
    pattern = { 'wc3.bni', 'wc3.local.bni' },
    callback = function() M.request_refresh() end,
  })
  local function refresh_bars()
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_is_valid(w) then apply_bar(w) end
    end
  end
  vim.api.nvim_create_autocmd({ 'WinEnter', 'WinLeave', 'BufWinEnter', 'BufEnter' }, {
    group = group,
    callback = refresh_bars,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(ev) buf_bars[ev.buf] = nil end,
  })
  vim.api.nvim_create_autocmd('ColorScheme', {
    group = group,
    callback = function()
      M.setup_highlights()
      refresh_bars()
    end,
  })
end

M._views = views

return M
