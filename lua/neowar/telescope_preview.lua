-- Telescope file previews for WC3 files: binary-as-text files (.doo,
-- .w3i, .w3r, .w3u ...) are decoded through the server's Objects
-- request (the same text form :edit shows), and BNI files use the
-- plugin's `bni` filetype/syntax instead of being left as raw bytes
-- or picked up as INI. Everything else is left to Telescope's own
-- previewer.
--
-- Telescope's default `buffer_previewer_maker` is wrapped in-place
-- (idempotent); call `require('neowar.telescope_preview').install()`
-- after Telescope is loaded, which setup does on `TelescopeFindPre`
-- and the Telescope extension does when loaded.

local util = require('neowar.util')
local lang = require('neowar.lang')

local M = {}

local function split_lines(text)
  if not text or text == '' then return { '' } end
  text = text:gsub('\r\n', '\n')
  local lines = {}
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    lines[#lines + 1] = line
  end
  if text:sub(-1) == '\n' then lines[#lines] = nil end
  if #lines == 0 then lines = { '' } end
  return lines
end
M._split_lines = split_lines

local TEXT_FT = {
  j = 'jass', pld = 'jass', ai = 'jass', vj = 'jass', zn = 'zinc',
  ['as'] = 'angelscript', scenario = 'wc3-scenario', wts = 'wts',
  txt2 = 'txt2', fdf = 'fdf', toc = 'wc3-toc', slk = 'slk', trg = 'trg',
  mdl = 'mdl',
  w3a = 'w3a', w3b = 'w3b', w3d = 'w3d', w3h = 'w3h', w3q = 'w3q',
  w3t = 'w3t', w3u = 'w3u', w3o = 'w3o', w3c = 'w3c', w3e = 'w3e',
  w3i = 'w3i', w3r = 'w3r', w3s = 'w3s', wai = 'wai', wct = 'wct',
  imp = 'imp', mmp = 'mmp', w3g = 'w3g', doo = 'doo', wtg = 'wtg',
  mdx = 'mdx',
}

local function ft_for(path)
  local base = util.basename(path):lower()
  local ext = util.ext_of(path)
  if base == 'war3mapunits.doo' then return 'wc3-units' end
  if ext == 'bni' or base == 'wc3.bni' then return 'bni' end
  if ext == 'txt' and lang.is_bni(path) then return 'bni' end
  return TEXT_FT[ext]
end
M._ft_for = ft_for

local function wants(path)
  if type(path) ~= 'string' or path == '' then return false end
  local ext = util.ext_of(path)
  if lang.BINARY_TEXT_EXTS[ext] then return true end
  if ext == 'bni' then return true end
  if util.basename(path):lower() == 'wc3.bni' then return true end
  if ext == 'txt' and lang.is_bni(path) then return true end
  return false
end
M._wants = wants

local function set_preview(bufnr, lines, ft, opts)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  pcall(vim.api.nvim_buf_set_lines, bufnr, 0, -1, false, lines)
  vim.b[bufnr].neowar_preview = true
  -- Filetype is set for statuslines/ftplugins; the `neowar_preview`
  -- flag above keeps our LSP shim from attaching to preview buffers.
  pcall(function() vim.bo[bufnr].filetype = ft end)
  local ok, putils = pcall(require, 'telescope.previewers.utils')
  if ok and type(putils) == 'table' and type(putils.highlighter) == 'function' then
    pcall(putils.highlighter, bufnr, ft, opts or {})
  else
    pcall(vim.api.nvim_set_option_value, 'syntax', ft, { buf = bufnr })
  end
  if type(opts) == 'table' and type(opts.callback) == 'function' then
    pcall(opts.callback, bufnr)
  end
end

--- Render one preview synchronously (scheduled by `handle`). Returns
--- true when the file is one this module previews.
function M.render(filepath, bufnr, opts)
  opts = opts or {}
  if not wants(filepath) then return false end
  local st = vim.uv.fs_stat(filepath)
  if not st or st.type ~= 'file' then return false end
  if not vim.api.nvim_buf_is_valid(bufnr) then return true end
  local bytes, rerr = util.read_file(filepath)
  if not bytes then
    set_preview(bufnr, {
      ('WC3: cannot read %s: %s'):format(util.basename(filepath), tostring(rerr)),
    }, 'text', opts)
    return true
  end
  local ext = util.ext_of(filepath)
  local ft = ft_for(filepath) or 'text'
  local text = bytes
  if lang.BINARY_TEXT_EXTS[ext] then
    local ok, form, cerr = pcall(function()
      return require('neowar.objects').text_form(filepath, bytes)
    end)
    if not ok or not form then
      set_preview(bufnr, {
        ('WC3: cannot preview %s as text: %s'):format(util.basename(filepath),
          tostring(ok and cerr or form)),
        '',
        'Open it with :edit to see the conversion error (:Wc3Hex shows its bytes).',
      }, 'text', opts)
      return true
    end
    text = form
  end
  set_preview(bufnr, split_lines(text), ft, opts)
  return true
end
M._render = M.render

--- Wrapper called as Telescope's `buffer_previewer_maker`. Returns true
--- when this module took the file (handled asynchronously), false when
--- the original Telescope maker should handle it.
function M.handle(filepath, bufnr, opts)
  if not wants(filepath) then return false end
  local st = vim.uv.fs_stat(filepath)
  if not st or st.type ~= 'file' then return false end
  vim.schedule(function() M.render(filepath, bufnr, opts) end)
  return true
end
M._handle = M.handle

--- Wrap Telescope's `buffer_previewer_maker` once. Returns true when
--- Telescope is loaded and the wrapper is installed.
function M.install()
  local ok, previewers = pcall(require, 'telescope.previewers')
  if not ok or type(previewers) ~= 'table' then return false end
  if previewers._neowar_preview_wrapped then return true end
  local orig = previewers.buffer_previewer_maker
  if type(orig) ~= 'function' then return false end
  local wrapper = function(filepath, bufnr, opts)
    local hok, handled = pcall(M.handle, filepath, bufnr, opts or {})
    if hok and handled then return end
    return orig(filepath, bufnr, opts)
  end
  previewers.buffer_previewer_maker = wrapper
  previewers._neowar_preview_wrapped = true
  M._wrapper = wrapper
  M._original = orig
  return true
end

return M
