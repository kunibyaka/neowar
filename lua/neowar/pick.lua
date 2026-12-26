-- The plugin's one picker: Telescope when it is installed (fuzzy search,
-- previews and the user's own Telescope mappings), else `vim.ui.select`
-- (dressing.nvim / any other handler). Callers pass `vim.ui.select`'s
-- shape: `items`, `{ prompt, format_item }`, and `cb(choice|nil)`.
--
-- `opts.only` adds "Custom only" / "Changed only" switches: a list of
-- `{id, label, more, test = function(item) -> boolean}`; when the list
-- holds some that pass, a switch row with the count is shown at the top
-- (and in Telescope `<C-o>` / `<C-s>` toggle the first two). With two
-- switches on, an item of either kind is shown (upstream's object list).

local M = {}

local function telescope()
  local ok, pickers = pcall(require, 'telescope.pickers')
  if not ok then return nil end
  local okf, finders = pcall(require, 'telescope.finders')
  local okc, confmod = pcall(require, 'telescope.config')
  local oka, actions = pcall(require, 'telescope.actions')
  local oks, action_state = pcall(require, 'telescope.actions.state')
  if not (okf and okc and oka and oks) then return nil end
  pcall(function() require('neowar.telescope_preview').install() end)
  return {
    pickers = pickers, finders = finders, conf = confmod.values,
    actions = actions, action_state = action_state,
  }
end

--- Whether pickers open in Telescope (else `vim.ui.select`'s handler).
function M.using_telescope()
  return telescope() ~= nil
end

local function label_of(opts)
  local fmt = opts.format_item
  return function(item)
    if type(item) == 'table' and item.__only_toggle then
      return tostring(item.label or '')
    end
    if fmt then return tostring(fmt(item)) end
    if type(item) == 'table' and item.label ~= nil then return tostring(item.label) end
    return tostring(item)
  end
end

--- A Telescope buffer previewer for `opts.preview(item) -> lines|string` (a
--- string or a list of lines; `opts.preview_filetype` highlights it).
local function previewer_for(opts)
  if not opts.preview then return nil end
  local ok, previewers = pcall(require, 'telescope.previewers')
  if not ok or not previewers.new_buffer_previewer then return nil end
  return previewers.new_buffer_previewer({
    title = opts.preview_title or 'Preview',
    define_preview = function(self, entry)
      local item = entry.value
      local lines
      if type(item) == 'table' and item.__only_toggle then
        local sw = item.__only_toggle
        lines = { sw.label .. (sw.more and (' — ' .. sw.more) or ''), '',
          'Enter (or its key) toggles this filter.' }
      else
        lines = opts.preview(item)
      end
      if type(lines) == 'string' then
        lines = vim.split(lines, '\n', { plain = true })
      end
      if type(lines) ~= 'table' or #lines == 0 then lines = { '(no preview)' } end
      local buf = self.state.bufnr
      if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
      pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, lines)
      if opts.preview_filetype then
        pcall(function() vim.bo[buf].filetype = opts.preview_filetype end)
      end
    end,
  })
end

local function normalize_switches(opts)
  if not opts.only or #opts.only == 0 then return nil end
  local out = {}
  for _, sw in ipairs(opts.only) do
    if type(sw) == 'table' and sw.id and type(sw.test) == 'function' then
      out[#out + 1] = {
        id = sw.id, label = sw.label or sw.id, more = sw.more,
        test = sw.test,
      }
    end
  end
  if #out == 0 then return nil end
  return out
end

local function build_rows(items, switches, active)
  local counts = {}
  for _, sw in ipairs(switches) do counts[sw.id] = 0 end
  for _, item in ipairs(items) do
    for _, sw in ipairs(switches) do
      if sw.test(item) then counts[sw.id] = counts[sw.id] + 1 end
    end
  end
  local any_active = false
  for _, sw in ipairs(switches) do
    if active[sw.id] then any_active = true end
  end
  local rows = {}
  for _, sw in ipairs(switches) do
    if counts[sw.id] > 0 or active[sw.id] then
      rows[#rows + 1] = {
        label = ('[%s] %s (%d)'):format(active[sw.id] and 'x' or ' ', sw.label, counts[sw.id]),
        __only_toggle = sw,
      }
    end
  end
  for _, item in ipairs(items) do
    local pass = not any_active
    if not pass then
      for _, sw in ipairs(switches) do
        if active[sw.id] and sw.test(item) then
          pass = true
          break
        end
      end
    end
    if pass then rows[#rows + 1] = item end
  end
  return rows
end

local function title_with_active(base, switches, active)
  local names = {}
  for _, sw in ipairs(switches) do
    if active[sw.id] then names[#names + 1] = sw.label end
  end
  if #names == 0 then return base end
  return base .. ' [' .. table.concat(names, ', ') .. ']'
end

--- Pick one of `items`: `opts` is `vim.ui.select`'s (`prompt`,
--- `format_item`); `cb(choice)` gets the item, or nil when cancelled.
function M.select(items, opts, cb)
  opts = opts or {}
  items = items or {}
  cb = cb or function() end
  if #items == 0 then return cb(nil) end
  local label = label_of(opts)
  local switches = normalize_switches(opts)
  local active = {}
  if switches then
    for _, sw in ipairs(switches) do active[sw.id] = false end
  end
  local function rows_now()
    if not switches then return items, 0 end
    local rows = build_rows(items, switches, active)
    local toggles = 0
    for _, row in ipairs(rows) do
      if type(row) == 'table' and row.__only_toggle then toggles = toggles + 1 end
    end
    return rows, toggles
  end
  local t = telescope()
  if not t then
    local function open_ui()
      local rows = rows_now()
      local ui_opts = {}
      for k, v in pairs(opts) do ui_opts[k] = v end
      ui_opts.format_item = label
      if opts.preview then
        local user_preview = opts.preview
        ui_opts.preview = function(item)
          if type(item) == 'table' and item.__only_toggle then
            local sw = item.__only_toggle
            return { sw.label .. (sw.more and (' — ' .. sw.more) or '') }
          end
          return user_preview(item)
        end
      end
      vim.ui.select(rows, ui_opts, function(choice)
        if choice == nil then return cb(nil) end
        if type(choice) == 'table' and choice.__only_toggle then
          local sw = choice.__only_toggle
          active[sw.id] = not active[sw.id]
          return open_ui()
        end
        cb(choice)
      end)
    end
    return open_ui()
  end
  local done = false
  local function open(initial_text)
    if done then return end
    local rows, toggles = rows_now()
    local quiet = false
    local function finish(value, prompt_bufnr)
      if done then return end
      done = true
      if prompt_bufnr and vim.api.nvim_buf_is_valid(prompt_bufnr) then
        pcall(t.actions.close, prompt_bufnr)
      end
      cb(value)
    end
    local function current_text()
      local ok, text = pcall(t.action_state.get_current_line)
      if ok and type(text) == 'string' then return text end
      return ''
    end
    local function toggle(sw, prompt_bufnr)
      active[sw.id] = not active[sw.id]
      local text = current_text()
      quiet = true
      if prompt_bufnr and vim.api.nvim_buf_is_valid(prompt_bufnr) then
        pcall(t.actions.close, prompt_bufnr)
      end
      vim.schedule(function() open(text) end)
    end
    -- With filter rows first, start on the first real item (so Enter
    -- picks, not toggles); an explicit index counts the real items.
    local default_index = opts.default_selection_index
    if default_index then
      default_index = default_index + toggles
    elseif toggles > 0 then
      default_index = (#rows > toggles) and (toggles + 1) or 1
    end
    local picker = t.pickers.new({}, {
      prompt_title = title_with_active(opts.prompt or 'Select',
        switches or {}, active),
      finder = t.finders.new_table({
        results = rows,
        entry_maker = function(item)
          local text = label(item)
          return { value = item, display = text, ordinal = text, text = text }
        end,
      }),
      sorter = t.conf.generic_sorter({}),
      previewer = previewer_for(opts) or false,
      layout_config = opts.layout_config,
      default_selection_index = default_index,
      default_text = initial_text,
      attach_mappings = function(prompt_bufnr, map)
        -- `pickers.new` clears action replacements, so this holds for this
        -- picker only (and any key mapped to `select_default` selects).
        t.actions.select_default:replace(function(prompt_bufnr_)
          local entry = t.action_state.get_selected_entry()
          if not entry then return finish(nil, prompt_bufnr_ or prompt_bufnr) end
          local value = entry.value
          if type(value) == 'table' and value.__only_toggle then
            return toggle(value.__only_toggle, prompt_bufnr_ or prompt_bufnr)
          end
          finish(value, prompt_bufnr_ or prompt_bufnr)
        end)
        local function cancel()
          finish(nil, prompt_bufnr)
        end
        map('i', '<C-c>', cancel)
        map('i', '<Esc>', cancel)
        map('n', '<Esc>', cancel)
        map('n', 'q', cancel)
        if switches then
          local keys = { '<C-o>', '<C-s>' }
          for i, sw in ipairs(switches) do
            if keys[i] then
              local key = keys[i]
              local on_key = function(pb)
                toggle(sw, pb or prompt_bufnr)
              end
              map('i', key, on_key)
              map('n', key, on_key)
            end
          end
        end
        -- Closed some other way (a custom close key, :q …): still answer.
        local win = vim.fn.bufwinid(prompt_bufnr)
        if win ~= -1 then
          vim.api.nvim_create_autocmd('WinClosed', {
            pattern = tostring(win),
            once = true,
            callback = function()
              if done or quiet then return end
              done = true
              vim.schedule(function() cb(nil) end)
            end,
          })
        end
        return true
      end,
    })
    picker:find()
  end
  open(opts.default_text)
end

return M
