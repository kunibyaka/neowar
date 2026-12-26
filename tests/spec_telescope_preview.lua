-- Telescope preview integration: WC3 binary-as-text files are decoded
-- (not shown as raw bytes), BNI files get the bni filetype/syntax, and
-- unrelated files still go to Telescope's own previewer.
local failures = 0
local function check(cond, msg)
  if not cond then
    failures = failures + 1
    io.write('FAIL: ' .. msg .. '\n')
  else
    io.write('ok: ' .. msg .. '\n')
  end
  io.flush()
end

local bin = assert(os.getenv('NEOWAR_TEST_BIN'), 'NEOWAR_TEST_BIN not set')
local notifications = {}
vim.notify = function(msg) notifications[#notifications + 1] = tostring(msg) end

-- Fake Telescope previewer modules (tests run without user plugins).
local default_calls = {}
local orig_previewer = function(path, buf, opts)
  default_calls[#default_calls + 1] = { path = path, buf = buf, opts = opts }
end
package.loaded['telescope.previewers'] = { buffer_previewer_maker = orig_previewer }
local highlighted = {}
package.loaded['telescope.previewers.utils'] = {
  highlighter = function(buf, ft, opts)
    _ = opts
    highlighted[#highlighted + 1] = { buf = buf, ft = ft }
  end,
}

require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local util = require('neowar.util')
local agent = require('neowar.agent')
local tp = require('neowar.telescope_preview')

local function finish()
  if failures > 0 then
    io.write(('spec_telescope_preview: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_telescope_preview: OK\n')
  io.flush()
  os.exit(0)
end

local function call_tool(name, args)
  local res, err = nil, nil
  agent.call_tool(name, args, {}, function(r, e)
    res, err = r, e
  end)
  vim.wait(15000, function() return res ~= nil or err ~= nil end, 10, false)
  assert(not err, 'tool ' .. name .. ': ' .. tostring(err))
  return res
end

local function preview(path)
  local buf = vim.api.nvim_create_buf(false, true)
  local done = false
  local wrapper = package.loaded['telescope.previewers'].buffer_previewer_maker
  wrapper(path, buf, { callback = function() done = true end })
  vim.wait(8000, function() return done end, 10, false)
  return buf, done
end

-- Helper predicates.
check(tp._wants('/p/foo.bni') and tp._wants('/p/war3map.w3r')
  and tp._wants('/p/war3mapUnits.doo') and not tp._wants('/p/foo.lua'),
  'preview: recognizes bni and binary-as-text files')
check(tp._ft_for('/p/foo.bni') == 'bni' and tp._ft_for('/p/war3map.w3r') == 'w3r'
  and tp._ft_for('/p/war3mapUnits.doo') == 'wc3-units',
  'preview: filetypes are bni, w3r and wc3-units')

-- Install wraps the previewer once.
local stub = package.loaded['telescope.previewers']
check(tp.install(), 'preview: install wraps telescope.previewers')
local wrapped = stub.buffer_previewer_maker
check(wrapped ~= orig_previewer and stub._neowar_preview_wrapped == true,
  'preview: buffer_previewer_maker replaced and marked')
check(tp.install() and stub.buffer_previewer_maker == wrapped,
  'preview: second install is a no-op')

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/root', 'p')
local bni_path = dir .. '/wc3.bni'
util.write_file(bni_path, '[code]\nsources=src\n\n[map]\nroot=root\n')
local w3r_path = dir .. '/root/war3map.w3r'
call_tool('w3r_new', {
  path = w3r_path,
  values = { name = 'Spawn', left = -10, bottom = -20, right = 30, top = 40 },
})
local plain_path = dir .. '/notes.txt'
util.write_file(plain_path, 'hello\n')

-- BNI: rendered as text with bni filetype/syntax.
local bbuf, bdone = preview(bni_path)
local blines = vim.api.nvim_buf_get_lines(bbuf, 0, -1, false)
check(bdone and vim.tbl_contains(blines, '[code]') and vim.tbl_contains(blines, 'root=root'),
  'preview: .bni file shows its text lines')
check(vim.bo[bbuf].filetype == 'bni' and vim.b[bbuf].neowar_preview == true,
  'preview: .bni file gets bni filetype (got ' .. tostring(vim.bo[bbuf].filetype) .. ')')
local bhl = highlighted[#highlighted]
check(bhl and bhl.buf == bbuf and bhl.ft == 'bni',
  'preview: .bni file highlighted as bni')
check(#vim.lsp.get_clients({ bufnr = bbuf }) == 0,
  'preview: preview buffer does not attach the LSP shim')
check(#default_calls == 0, 'preview: .bni does not delegate to Telescope binary preview')

-- Binary-as-text file: decoded through the server Objects request.
local wbuf, wdone = preview(w3r_path)
local wtext = table.concat(vim.api.nvim_buf_get_lines(wbuf, 0, -1, false), '\n')
check(wdone and wtext:find('[w3r]', 1, true) ~= nil
  and wtext:find('[Spawn]', 1, true) ~= nil and wtext:find('left=-10', 1, true) ~= nil,
  'preview: .w3r file is shown decoded, not as binary: ' .. wtext:gsub('\n', ' | '):sub(1, 100))
check(vim.bo[wbuf].filetype == 'w3r'
  and (highlighted[#highlighted] or {}).ft == 'w3r',
  'preview: decoded .w3r gets w3r filetype and highlighting')
check(#default_calls == 0, 'preview: decoded binary did not reach the raw previewer')

-- Unrelated text file: Telescope's own previewer runs.
local pbuf = vim.api.nvim_create_buf(false, true)
wrapped(plain_path, pbuf, {})
check(#default_calls == 1 and default_calls[1].path == plain_path
  and default_calls[1].buf == pbuf,
  'preview: other files delegate to Telescope previewer')

-- The User autocmd path also installs the wrapper (lazy Telescope).
local fresh_orig = function() end
package.loaded['telescope.previewers'] = { buffer_previewer_maker = fresh_orig }
vim.api.nvim_exec_autocmds('User', { pattern = 'TelescopeFindPre' })
check(package.loaded['telescope.previewers'].buffer_previewer_maker ~= fresh_orig,
  'preview: TelescopeFindPre autocmd installs the wrapper')

vim.fn.delete(dir, 'rf')
finish()
