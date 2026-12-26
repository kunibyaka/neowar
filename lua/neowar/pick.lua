-- The plugin's one picker: Telescope when it is installed (fuzzy search,
-- previews and the user's own Telescope mappings), else `vim.ui.select`
-- (dressing.nvim / any other handler). Callers pass `vim.ui.select`'s
-- shape: `items`, `{ prompt, format_item }`, and `cb(choice|nil)`.

local M = {}

local function telescope()
  local ok, pickers = pcall(require, 'telescope.pickers')
  if not ok then return nil end
  local okf, finders = pcall(require, 'telescope.finders')
  local okc, confmod = pcall(require, 'telescope.config')
  local oka, actions = pcall(require, 'telescope.actions')
  local oks, action_state = pcall(require, 'telescope.actions.state')
  if not (okf and okc and oka and oks) then return nil end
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
      local lines = opts.preview(entry.value)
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

--- Pick one of `items`: `opts` is `vim.ui.select`'s (`prompt`,
--- `format_item`); `cb(choice)` gets the item, or nil when cancelled.
function M.select(items, opts, cb)
  opts = opts or {}
  items = items or {}
  cb = cb or function() end
  if #items == 0 then return cb(nil) end
  local t = telescope()
  if not t then
    return vim.ui.select(items, opts, cb)
  end
  local label = label_of(opts)
  local done = false
  local function finish(value, prompt_bufnr)
    if done then return end
    done = true
    if prompt_bufnr and vim.api.nvim_buf_is_valid(prompt_bufnr) then
      pcall(t.actions.close, prompt_bufnr)
    end
    cb(value)
  end
  local picker = t.pickers.new({}, {
    prompt_title = opts.prompt or 'Select',
    finder = t.finders.new_table({
      results = items,
      entry_maker = function(item)
        local text = label(item)
        return { value = item, display = text, ordinal = text, text = text }
      end,
    }),
    sorter = t.conf.generic_sorter({}),
    previewer = previewer_for(opts) or false,
    layout_config = opts.layout_config,
    default_selection_index = opts.default_selection_index,
    attach_mappings = function(prompt_bufnr, map)
      -- `pickers.new` clears action replacements, so this holds for this
      -- picker only (and any key mapped to `select_default` selects).
      t.actions.select_default:replace(function(prompt_bufnr_)
        local entry = t.action_state.get_selected_entry()
        finish(entry and entry.value or nil, prompt_bufnr_ or prompt_bufnr)
      end)
      local function cancel()
        finish(nil, prompt_bufnr)
      end
      map('i', '<C-c>', cancel)
      map('i', '<Esc>', cancel)
      map('n', '<Esc>', cancel)
      map('n', 'q', cancel)
      -- Closed some other way (a custom close key, :q …): still answer.
      local win = vim.fn.bufwinid(prompt_bufnr)
      if win ~= -1 then
        vim.api.nvim_create_autocmd('WinClosed', {
          pattern = tostring(win),
          once = true,
          callback = function()
            if done then return end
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

return M
