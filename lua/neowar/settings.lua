-- Project Settings (`:Wc3ProjectSettings` picker menu and
-- `:Wc3SettingsForm` form buffer): the keys of `wc3 settings` read
-- from wc3.bni / wc3.local.bni, edited one at a time through
-- `wc3 tool project_write` (which validates the whole file before
-- writing it). Keys in `wc3.local.bni` sections are edited there.
--
-- The form is a scratch buffer (`wc3settings://<manifest>`) with one
-- actionable row per setting, the build/test-build actions and game
-- chooser; `<CR>` edits the row at the cursor.

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')
local events = require('neowar.events')
local ui = require('neowar.ui')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function encode(kind, v)
  if kind == 'flag' or kind == 'number' or kind == 'choice' or kind == 'command' then
    return v
  end
  return manifest.value(v)
end
M._encode = encode

--- The editable rows of `schema` for the settings text `text`: one per
--- key and place, with its current raw and display values.
function M.rows(schema, text)
  local parsed = manifest.parse(text or '')
  local out = {}
  schema = schema or {}
  for _, sec in ipairs(schema or {}) do
    local places = {}
    for _, ps in ipairs(parsed) do
      if ps.name == sec.name then places[#places + 1] = ps end
    end
    if #places == 0 then
      places = { { name = sec.name, items = {}, virtual = true } }
    elseif not sec.many then
      places = { places[1] }
    end
    local multi_place = #places > 1
    for idx, place in ipairs(places) do
      local where = '[' .. sec.name .. ']'
      if multi_place then where = where .. ' #' .. idx end
      for _, key in ipairs(sec.keys or {}) do
        local raws, display = {}, {}
        if key.kind == 'player' then
          for _, item in ipairs(place.items) do
            if item.key:match('^player%d+$') then
              local raw = trim(item.raw)
              raws[#raws + 1] = item.key .. '=' .. raw
              display[#display + 1] = item.key .. '=' .. manifest.unvalue(raw)
            end
          end
        else
          for _, item in ipairs(place.items) do
            if item.key == key.name then
              local raw = trim(item.raw)
              raws[#raws + 1] = raw
              display[#display + 1] = manifest.unvalue(raw)
            end
          end
        end
        local shown
        if #display == 0 then
          shown = (key.default and key.default ~= '') and ('(default: ' .. key.default .. ')') or '(unset)'
        else
          shown = table.concat(display, '; ')
        end
        out[#out + 1] = {
          kind = 'field',
          section = sec.name,
          section_title = sec.title or sec.name,
          help = sec.help or '',
          key = key,
          index = idx - 1,
          place_label = where,
          raws = raws,
          display = display,
          label = ('%-8s %-14s = %s'):format(where, key.name, shown),
        }
      end
    end
  end
  return out
end

--- Sheet text with `section` `key` set to `raws` at `index`; for
--- `player` the lines are `playerN=...` and replace every player slot.
function M.set_rows(text, section, key, raw_values, index)
  if key.kind == 'player' then
    local t = text
    local sec = nil
    local names = {}
    for i = 0, 20 do
      -- The current section's player keys (parse again as lines vanish).
      local n = 0
      for _, s in ipairs(manifest.parse(t)) do
        if s.name == section then
          if n == index then sec = s end
          n = n + 1
        end
      end
      if not sec then break end
      local seen = {}
      for _, item in ipairs(sec.items) do
        if item.key:match('^player%d+$') and not seen[item.key] then
          seen[item.key] = true
          names[#names + 1] = item.key
        end
      end
      break
    end
    for _, name in ipairs(names) do
      t = manifest.set(t, section, name, {}, index)
    end
    for _, line in ipairs(raw_values) do
      local k, v = line:match('^(player%d+)%s*=%s*(.-)%s*$')
      if not k then error('player lines are player1=user,human; …') end
      t = manifest.set(t, section, k, { v }, index)
    end
    return t
  end
  return manifest.set(text, section, key.name, raw_values, index)
end

local function field_preview(it)
  local k = it.key
  local lines = {
    it.section_title .. ' — ' .. k.name,
    '',
    it.help ~= '' and it.help or '(no description)',
    '',
    'current: ' .. (#it.display == 0 and '(not set)' or table.concat(it.display, '; ')),
    'default: ' .. ((k.default and k.default ~= '') and k.default or '(none)'),
    'kind:    ' .. tostring(k.kind or 'text'),
  }
  if k.choices and #k.choices > 0 then
    lines[#lines + 1] = 'choices: ' .. table.concat(k.choices, ', ')
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: edit'
  return lines
end

local function test_preview(settings)
  local t = settings and settings.test or {}
  local lines = { 'Test Map', '' }
  if t.game then lines[#lines + 1] = 'game:    ' .. tostring(t.game) else lines[#lines + 1] = 'game:    (none)' end
  if t.version then lines[#lines + 1] = 'version: ' .. tostring(t.version) end
  if t.runner then lines[#lines + 1] = 'runner:  ' .. tostring(t.runner) end
  if t.launch then lines[#lines + 1] = 'launch:  ' .. tostring(t.launch) end
  if t.wc3Run then lines[#lines + 1] = 'wc3-run: ' .. tostring(t.wc3Run) end
  if t.error then lines[#lines + 1] = 'error:   ' .. tostring(t.error) end
  return lines
end

function M._rows_preview(it)
  if it.action == 'game' then return nil end
  return field_preview(it)
end

-- ------------------------------------------------------------ writes

local function warnings_text(res)
  if type(res) ~= 'table' or type(res.problems) ~= 'table' or #res.problems == 0 then
    return nil
  end
  local out = {}
  for _, p in ipairs(res.problems) do
    if type(p) == 'table' then
      local where = tostring(p.file or 'settings')
      local line = tonumber(p.line)
      if line and line > 0 then where = where .. ':' .. tostring(line) end
      out[#out + 1] = where .. ': ' .. tostring(p.message or p.level or 'warning')
    elseif type(p) == 'string' and p ~= '' then
      out[#out + 1] = p
    end
  end
  if #out == 0 then return nil end
  return 'WC3: Project Settings warnings:\n' .. table.concat(out, '\n')
end

--- Validate and write `new_text` into settings `target` through
--- `project_write`, then save it. `cb(true)` or `cb(false)`.
local function write_change(root, target, new_text, key_name, cb)
  agent.call_tool('project_write', { path = target, text = new_text }, { cwd = root },
    function(res, werr)
      if werr then
        util.error('WC3: Project Settings: ' .. werr)
        return cb(false)
      end
      if res == nil then
        util.error('WC3: Project Settings: nothing written.')
        return cb(false)
      end
      local warn = warnings_text(res)
      if warn then util.notify(warn, vim.log.levels.WARN) end
      local ok, werr2 = project.write_settings(target, new_text)
      if not ok then
        util.error('WC3: Project Settings: ' .. tostring(werr2))
        return cb(false)
      end
      util.info(('WC3: Project Settings: set %s'):format(key_name))
      cb(true)
    end)
end

--- Set row `it` to `raw_values` in the file that holds its section.
local function edit_value(manifest_path, it, raw_values, cb)
  local root = util.dirname(manifest_path)
  local target = project.file_for(manifest_path, it.section)
  local old = project.text_of(target)
  local ok, new_text = pcall(M.set_rows, old, it.section, it.key, raw_values, it.index)
  if not ok then
    util.error('WC3: Project Settings: ' .. tostring(new_text))
    return cb(false)
  end
  if new_text == old then return cb(false) end
  write_change(root, target, new_text, it.section .. ' ' .. it.key.name, cb)
end

--- Ask for and apply a new value for setting row `it`. With
--- `opts.popup` (the form view) the prompt/choice opens anchored at the
--- row instead of a bottom-of-screen prompt.
local function edit_field(manifest_path, it, cb, opts)
  cb = cb or function() end
  opts = opts or {}
  local k = it.key
  local kind = k.kind or 'text'
  local anchor = opts.anchor
  if not (anchor and vim.api.nvim_win_is_valid(anchor)) then
    anchor = vim.api.nvim_get_current_win()
  end
  if kind == 'flag' or kind == 'choice' then
    local choices = {}
    if kind == 'choice' and type(k.choices) == 'table' then
      for _, c in ipairs(k.choices) do choices[#choices + 1] = tostring(c) end
    else
      choices = { '1', '0' }
    end
    choices[#choices + 1] = '(default)'
    local function apply(choice)
      if choice == nil then return cb(false) end
      if choice == '(default)' then
        return edit_value(manifest_path, it, {}, cb)
      end
      edit_value(manifest_path, it, { choice }, cb)
    end
    local cur = #it.display > 0 and tostring(it.display[1]) or nil
    if opts.popup then
      local items = {}
      for _, c in ipairs(choices) do
        items[#items + 1] = {
          label = c, value = c,
          checked = (c == cur) or (c == '(default)' and cur == nil),
          desc = (c == '(default)') and 'clear the key' or nil,
        }
      end
      return ui.choice_at(anchor, {
        title = ('[%s] %s'):format(it.section, it.key.name),
        items = items,
      }, apply)
    end
    pick.select(choices, {
      prompt = ('WC3 [%s] %s (%s)'):format(it.section, it.key.name, kind),
      preview = function(choice)
        return {
          ('[%s] %s'):format(it.section, it.key.name),
          '',
          it.help,
          '',
          'current: ' .. (#it.display == 0 and '(not set)' or table.concat(it.display, '; ')),
          'default: ' .. ((k.default and k.default ~= '') and k.default or '(none)'),
          '',
          'Enter: set to ' .. tostring(choice),
        }
      end,
      preview_title = 'Setting',
    }, apply)
    return
  end
  local hint = ''
  if k.many then hint = ' (separate several with ;)' end
  if kind == 'player' then hint = ' (playerN=..., separated with ;)' end
  local completion = nil
  if kind == 'file' or kind == 'folderOrMap' or kind == 'mask' then
    completion = 'file'
  elseif kind == 'folder' then
    completion = 'dir'
  end
  local function apply_input(value)
    if value == nil then return cb(false) end
    local v = trim(value)
    local raws = {}
    if v ~= '' then
      if kind == 'player' then
        for part in (v .. ';'):gmatch('([^;]*);') do
          part = trim(part)
          if part ~= '' then
            if not part:match('^player%d+%s*=') then
              util.error('WC3: Project Settings: a player line is playerN=user,race (got ' .. part .. ').')
              return cb(false)
            end
            raws[#raws + 1] = part
          end
        end
      elseif k.many then
        for part in (v .. ';'):gmatch('([^;]*);') do
          part = trim(part)
          if part ~= '' then raws[#raws + 1] = encode(kind, part) end
        end
      else
        raws[1] = encode(kind, v)
      end
    end
    edit_value(manifest_path, it, raws, cb)
  end
  if opts.popup then
    return ui.input_at(anchor, {
      title = ('[%s] %s%s'):format(it.section, it.key.name, hint),
      default = table.concat(it.display, '; '),
      width = math.max(46, #(it.label or '') + 10),
    }, apply_input)
  end
  local input_opts = {
    prompt = ('WC3 [%s] %s%s: '):format(it.section, it.key.name, hint),
    default = table.concat(it.display, '; '),
  }
  if completion then input_opts.completion = completion end
  vim.ui.input(input_opts, apply_input)
end

--- `Add build…`: ask a name and add a `[build]` section.
local function add_build_flow(manifest_path, cb)
  cb = cb or function() end
  local root = util.dirname(manifest_path)
  vim.ui.input({ prompt = 'New build name (letters, digits, _ and -): ' }, function(name)
    if name == nil then return cb(false) end
    name = trim(name)
    if name == '' then return cb(false) end
    if not name:match('^[%w_%-]+$') then
      util.error('WC3: Project Settings: build names are letters, digits, _ and -.')
      return cb(false)
    end
    local effective = project.settings_text(manifest_path)
    for _, b in ipairs(manifest.builds_of(effective)) do
      if b.name == name then
        util.error('WC3: Project Settings: a build named ' .. name .. ' exists already.')
        return cb(false)
      end
    end
    local build_file = project.file_for(manifest_path, 'build')
    local old = project.text_of(build_file)
    local after = manifest.add_section(old, 'build', { { 'name', manifest.value(name) } })
    write_change(root, build_file, after, 'add build ' .. name, cb)
  end)
end

--- `Remove build…`: pick a `[build]` section and delete it.
local function remove_build_flow(manifest_path, cb)
  cb = cb or function() end
  local root = util.dirname(manifest_path)
  local file = project.file_for(manifest_path, 'build')
  local text = project.text_of(file)
  local secs = {}
  for _, s in ipairs(manifest.parse(text)) do
    if s.name == 'build' then secs[#secs + 1] = s end
  end
  if #secs == 0 then
    util.notify('WC3: Project Settings: no [build] section to remove.', vim.log.levels.WARN)
    return cb(false)
  end
  local function label_of(s)
    local name = ''
    for _, item in ipairs(s.items) do
      if item.key == 'name' then name = manifest.unvalue(trim(item.raw)) break end
    end
    return name ~= '' and name or '(default build)'
  end
  local function remove_at(idx, label)
    local after = manifest.remove_section(text, 'build', idx - 1)
    write_change(root, file, after, 'remove build ' .. label, cb)
  end
  if #secs == 1 then return remove_at(1, label_of(secs[1])) end
  local labels = {}
  for _, s in ipairs(secs) do labels[#labels + 1] = label_of(s) end
  pick.select(labels, {
    prompt = 'Remove which [build]?',
    preview = function(lbl)
      return { 'Remove [build] ' .. lbl, '', 'The build and its settings are deleted from ' .. file .. '.' }
    end,
    preview_title = 'Remove build',
  }, function(lbl)
    if not lbl then return cb(false) end
    for i, s in ipairs(secs) do
      if label_of(s) == lbl then return remove_at(i, lbl) end
    end
    cb(false)
  end)
end

--- `Choose test build…` (`[test] build=`): pick `(default build)` or a
--- named build and write it. Exposed for the hub.
function M.choose_test_build(manifest_path, cb)
  cb = cb or function() end
  local effective_text = project.settings_text(manifest_path)
  local cur_raw = manifest.get(effective_text, 'test', 'build')[1]
  local cur_test_build = cur_raw and manifest.unvalue(cur_raw) or ''
  local build_names = {}
  for _, b in ipairs(manifest.builds_of(effective_text)) do
    if b.name ~= '' then build_names[#build_names + 1] = b.name end
  end
  local labels = { '(default build)' }
  for _, name in ipairs(build_names) do labels[#labels + 1] = name end
  local fake_test = {
    section = 'test',
    index = 0,
    key = { name = 'build', kind = 'text' },
  }
  pick.select(labels, {
    prompt = 'WC3: test build ([test] build=)',
    preview = function(lbl)
      return {
        '[test] build=',
        '',
        'Current: ' .. (cur_test_build ~= '' and cur_test_build or '(default build)'),
        'Choose:  ' .. lbl,
        '',
        'Enter sets the build Test Map runs.',
      }
    end,
    preview_title = 'Test build',
  }, function(lbl)
    if not lbl then return cb(false) end
    if lbl == '(default build)' then
      return edit_value(manifest_path, fake_test, {}, cb)
    end
    edit_value(manifest_path, fake_test, { manifest.value(lbl) }, cb)
  end)
end

-- ------------------------------------------------------------ form view

local forms = {} -- buf -> state
local form_autocmds = false

local function form_key(name, default)
  return require('neowar.config').key('settings_form', name, default)
end

local function form_hints()
  local hints = {}
  local open = form_key('edit', '<CR>')
  if open then hints[#hints + 1] = { open, 'edit' } end
  local refresh = form_key('refresh', 'g')
  if refresh then hints[#hints + 1] = { refresh, 'refresh' } end
  local help = form_key('help', '?')
  if help then hints[#hints + 1] = { help, 'help' } end
  local close = form_key('close', 'q')
  if close then hints[#hints + 1] = { close, 'close' } end
  return hints
end

local function render_form(st)
  local buf = st.buf
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local items = {}
  local function add(it) items[#items + 1] = it end
  local settings = st.settings
  local local_path = util.join(st.root, project.LOCAL)
  if st.err then
    add({ text = 'cannot read settings: ' .. tostring(st.err), hl = ui.hl.error, key = 'err' })
    add({ text = 'Retry', action = function() M._refresh_form(st, true) end, key = 'retry' })
  elseif not settings then
    add({ text = '(reading settings…)', hl = ui.hl.muted, key = 'loading' })
  else
    local test = settings.test or {}
    local game = test.game and tostring(test.game) or '(not chosen)'
    if test.runner and test.runner ~= '' then game = game .. '  (' .. tostring(test.runner) .. ')' end
    add({
      text = 'Choose game folder…  ' .. game,
      action = function()
        project.choose_game(st.manifest, function(written)
          if written then M._refresh_form(st, true) end
        end)
      end,
      key = 'action:game',
    })
    local effective_text = project.settings_text(st.manifest)
    local cur_raw = manifest.get(effective_text, 'test', 'build')[1]
    local cur_test_build = cur_raw and manifest.unvalue(cur_raw) or ''
    add({
      text = 'Choose test build…  (' .. (cur_test_build ~= '' and cur_test_build or 'default') .. ')',
      action = function()
        M.choose_test_build(st.manifest, function(ok)
          if ok then M._refresh_form(st, true) end
        end)
      end,
      key = 'action:test_build',
    })
    add({
      text = 'Add build…',
      action = function()
        add_build_flow(st.manifest, function(ok)
          if ok then M._refresh_form(st, true) end
        end)
      end,
      key = 'action:add_build',
    })
    add({
      text = 'Remove build…',
      action = function()
        remove_build_flow(st.manifest, function(ok)
          if ok then M._refresh_form(st, true) end
        end)
      end,
      key = 'action:remove_build',
    })
    add({
      text = 'Open wc3.bni',
      action = function()
        vim.cmd('split ' .. vim.fn.fnameescape(st.manifest))
      end,
      key = 'action:open_manifest',
    })
    if vim.uv.fs_stat(local_path) then
      add({
        text = 'Open wc3.local.bni',
        action = function()
          vim.cmd('split ' .. vim.fn.fnameescape(local_path))
        end,
        key = 'action:open_local',
      })
    end
    add({ text = '', blank = true, key = 'blank:actions' })
    for _, row in ipairs(M.rows(settings.sections, effective_text)) do
      local it = row
      add({
        text = row.label,
        key = ('field:%s:%d:%s'):format(row.section, row.index, row.key.name),
        action = function()
          edit_field(st.manifest, it, function(ok)
            if ok then M._refresh_form(st, true) end
          end, { popup = true, anchor = vim.fn.bufwinid(st.buf) })
        end,
      })
    end
  end
  local info = st.err and 'error'
    or (st.loading and 'reading…' or ('[' .. util.basename(st.manifest) .. ']'))
  ui.render(buf, {
    {
      id = 'settings',
      title = 'Project Settings — ' .. st.root,
      info = info,
      icon = { '⚙', ui.hl.icon_settings },
      items = items,
    },
  })
  ui.set_buf_hints(buf, 'WC3 Settings — ' .. st.root, form_hints())
end

local function refresh_form(st, force)
  if not vim.api.nvim_buf_is_valid(st.buf) then return end
  if st.loading then
    st.pending = true
    return
  end
  if st.settings ~= nil and not force then
    render_form(st)
    return
  end
  local root, manifest_path = st.root, st.manifest
  st.loading = true
  render_form(st)
  project.settings_of(root, project.settings_text(manifest_path), function(settings, err)
    st.loading = false
    st.settings = settings
    st.err = err
    if vim.api.nvim_buf_is_valid(st.buf) then render_form(st) end
    if st.pending then
      st.pending = false
      refresh_form(st, true)
    end
  end)
end
M._refresh_form = refresh_form

local function close_form(st)
  if st.host_win and vim.api.nvim_win_is_valid(st.host_win)
    and vim.api.nvim_win_get_buf(st.host_win) == st.buf then
    local prev = st.host_buf
    if prev and vim.api.nvim_buf_is_valid(prev) and vim.api.nvim_buf_is_loaded(prev) then
      vim.api.nvim_win_set_buf(st.host_win, prev)
    else
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if b ~= st.buf and vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_is_loaded(b)
          and vim.bo[b].buflisted then
          vim.api.nvim_win_set_buf(st.host_win, b)
          break
        end
      end
    end
    st.host_win, st.host_buf = nil, nil
    return
  end
  ui.close_windows(st.buf)
  st.host_win, st.host_buf = nil, nil
end

local function bind_form_keys(st)
  local buf = st.buf
  local function map(name, default, fn, desc)
    local lhs = form_key(name, default)
    if not lhs then return end
    vim.keymap.set('n', lhs, function()
      if vim.api.nvim_buf_is_valid(buf) then fn() end
    end, { buffer = buf, nowait = true, silent = true, desc = desc })
  end
  map('edit', '<CR>', function() ui.run(buf) end, 'settings: edit the row')
  map('edit_alt', 'e', function() ui.run(buf) end, 'settings: edit the row')
  map('refresh', 'g', function() refresh_form(st, true) end, 'settings: refresh')
  map('help', '?', function() require('neowar.help').open() end, 'settings: help')
  map('close', 'q', function() close_form(st) end, 'settings: close')
  vim.keymap.set('n', '<2-LeftMouse>', function()
    local p = vim.fn.getmousepos()
    if p and p.winid == vim.api.nvim_get_current_win() and p.line and p.line > 0 then
      pcall(vim.api.nvim_win_set_cursor, 0, { p.line, 0 })
      ui.run(buf)
    end
  end, { buffer = buf, nowait = true, silent = true })
end

local function ensure_form_autocmds()
  if form_autocmds then return end
  form_autocmds = true
  local schedule = util.debounce(200, function()
    for _, st in pairs(forms) do
      if vim.api.nvim_buf_is_valid(st.buf) and vim.fn.bufwinid(st.buf) ~= -1 then
        refresh_form(st, true)
      end
    end
  end)
  events.on(events.SETTINGS_CHANGED, schedule)
  events.on(events.FILE, function(data)
    local p = data and data.path
    if not p or p == '' then return end
    for _, st in pairs(forms) do
      if vim.api.nvim_buf_is_valid(st.buf) and vim.fn.bufwinid(st.buf) ~= -1
        and (p == st.manifest or p == util.join(st.root, project.LOCAL)) then
        schedule()
        break
      end
    end
  end)
  local group = vim.api.nvim_create_augroup('neowar-settings-form', { clear = true })
  vim.api.nvim_create_autocmd('BufWritePost', {
    group = group,
    pattern = { 'wc3.bni', 'wc3.local.bni' },
    callback = schedule,
  })
end

--- Open the settings form buffer of `arg` (a project path; default:
--- the current project). `opts.kind` is a `ui.open_buf` kind (`auto`
--- by default). Returns the buffer.
function M.open_form(arg, opts)
  if type(arg) == 'table' then
    opts = arg
    arg = opts.project
  end
  opts = opts or {}
  local result = nil
  project.pick_manifest(arg, 'Settings of which project?', function(manifest_path)
    if not manifest_path then return end
    ensure_form_autocmds()
    local uri = 'wc3settings://' .. manifest_path
    local buf = ui.find_buf(uri)
    if buf == -1 then buf = ui.ensure_buf(uri, 'wc3settings') end
    local st = forms[buf]
    if not st then
      st = { buf = buf, manifest = manifest_path, root = util.dirname(manifest_path) }
      forms[buf] = st
      vim.api.nvim_create_autocmd('BufWipeout', {
        buffer = buf, once = true,
        callback = function() forms[buf] = nil end,
      })
      bind_form_keys(st)
    end
    local kind = opts.kind or 'auto'
    local host_win, host_buf = nil, nil
    if opts.win and vim.api.nvim_win_is_valid(opts.win) then
      local cur = vim.api.nvim_win_get_buf(opts.win)
      if cur ~= buf then host_win, host_buf = opts.win, cur end
    end
    local win = ui.open_buf(buf, kind, {
      reuse = true, focus = opts.focus ~= false, title = 'WC3 Settings',
      win = opts.win, width = opts.width, height = opts.height,
      border = opts.border,
    })
    if win then
      if host_win and host_buf then
        st.host_win, st.host_buf = host_win, host_buf
      end
      ui.set_buf_hints(buf, 'WC3 Settings — ' .. st.root, form_hints())
    end
    if not st.settings and not st.loading then
      ui.render(buf, { {
        id = 'settings', title = 'Project Settings — ' .. st.root,
        info = 'reading…', icon = { '⚙', ui.hl.icon_settings },
        items = { { text = '(reading settings…)', hl = ui.hl.muted } },
      } })
    end
    refresh_form(st, true)
    result = buf
  end)
  return result
end

-- ------------------------------------------------------------ picker menu

--- Open the settings menu for `manifest_path`.
function M.open_manifest(manifest_path)
  local root = util.dirname(manifest_path)
  local local_path = util.join(root, project.LOCAL)
  local function refresh()
    project.settings_of(root, project.settings_text(manifest_path), function(settings, err)
      if err then return util.error('WC3: Project Settings: ' .. err) end
      if type(settings) ~= 'table' then
        return util.error('WC3: Project Settings: wc3 settings gave no settings.')
      end
      local open_menu
      local effective_text = project.settings_text(manifest_path)
      local build_file = project.file_for(manifest_path, 'build')
      local build_text = project.text_of(build_file)
      local build_sections = {}
      for _, s in ipairs(manifest.parse(build_text)) do
        if s.name == 'build' then build_sections[#build_sections + 1] = s end
      end
      local cur_raw = manifest.get(effective_text, 'test', 'build')[1]
      local cur_test_build = cur_raw and manifest.unvalue(cur_raw) or ''
      local build_names = {}
      for _, b in ipairs(manifest.builds_of(effective_text)) do
        if b.name ~= '' then build_names[#build_names + 1] = b.name end
      end
      local items = {}
      items[#items + 1] = {
        action = 'game',
        label = 'Choose game folder…',
        help = test_preview(settings),
      }
      items[#items + 1] = {
        action = 'open',
        label = 'Open wc3.bni',
        path = manifest_path,
      }
      if vim.uv.fs_stat(local_path) then
        items[#items + 1] = {
          action = 'open',
          label = 'Open wc3.local.bni',
          path = local_path,
        }
      end
      items[#items + 1] = {
        action = 'form',
        label = 'Open settings form…',
      }
      items[#items + 1] = {
        action = 'test_build',
        label = 'Choose test build… (' .. (cur_test_build ~= '' and cur_test_build or 'default') .. ')',
      }
      items[#items + 1] = { action = 'add_build', label = 'Add build…' }
      if #build_sections > 0 then
        items[#items + 1] = { action = 'remove_build', label = 'Remove build…' }
      end
      for _, row in ipairs(M.rows(settings.sections, effective_text)) do
        items[#items + 1] = row
      end
      open_menu = function()
        pick.select(items, {
          prompt = 'WC3: Project Settings — ' .. root,
          format_item = function(it)
            return it.label .. (it.action == 'game' and (' (' .. tostring((settings.test or {}).runner or '?') .. ')') or '')
          end,
          preview = function(it)
            if it.action == 'game' then return it.help end
            if it.action == 'open' then
              return {
                'Open ' .. it.path,
                '',
                'The settings are editable here one at a time; this opens the file as text.',
              }
            end
            if it.action == 'form' then
              return {
                'Open settings form…',
                '',
                'A buffer with one editable row per setting and build/test actions.',
              }
            end
            if it.action == 'add_build' then
              return {
                'Add build…',
                '',
                'Adds a new [build] section with a name (letters, digits, _ and -).',
                'Its out=, script=, compatible= etc. use their defaults until edited.',
              }
            end
            if it.action == 'remove_build' then
              return {
                'Remove build…',
                '',
                'Pick a [build] section and delete it from ' .. build_file .. '.',
              }
            end
            if it.action == 'test_build' then
              local lines = {
                'Choose test build… ([test] build=)',
                '',
                'Current: ' .. (cur_test_build ~= '' and cur_test_build or '(default build)'),
                '',
                'Available named builds:',
              }
              if #build_names == 0 then lines[#lines + 1] = '  (none — only the default build)' end
              for _, name in ipairs(build_names) do lines[#lines + 1] = '  ' .. name end
              lines[#lines + 1] = ''
              lines[#lines + 1] = 'Enter chooses the build Test Map runs.'
              return lines
            end
            return field_preview(it)
          end,
          preview_title = 'Project Settings',
        }, function(choice)
          if not choice then return end
          if choice.action == 'open' then
            vim.cmd('split ' .. vim.fn.fnameescape(choice.path))
            return
          end
          if choice.action == 'form' then
            return M.open_form(manifest_path, { kind = 'vsplit' })
          end
          if choice.action == 'game' then
            return project.choose_game(manifest_path, function(written)
              if written then refresh() end
            end)
          end
          local function after(ok)
            if ok then refresh() end
          end
          if choice.action == 'test_build' then return M.choose_test_build(manifest_path, after) end
          if choice.action == 'add_build' then return add_build_flow(manifest_path, after) end
          if choice.action == 'remove_build' then return remove_build_flow(manifest_path, after) end
          if choice.kind == 'field' then return edit_field(manifest_path, choice, after) end
        end)
      end
      open_menu()
    end)
  end
  refresh()
end

--- `:Wc3ProjectSettings [project]`.
function M.open(arg)
  project.pick_manifest(arg, 'The settings of which project?', function(manifest_path)
    if manifest_path then M.open_manifest(manifest_path) end
  end)
end

M._forms = forms

return M
