-- commentstring for the plugin's filetypes: Neovim's gcc/gc work
-- (without it Neovim warns "Option 'commentstring' is empty.").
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
require('neowar').setup({ bin = bin, lazy = true, warraft_url = false })
local lang = require('neowar.lang')

local function finish()
  if failures > 0 then
    io.write(('spec_comment: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_comment: OK\n')
  io.flush()
  os.exit(0)
end

-- Opening a file of each language sets a usable commentstring.
local cases = {
  { 'x.as', 'angelscript', '// %s' },
  { 'x.j', 'jass', '// %s' },
  { 'x.zn', 'zinc', '// %s' },
  { 'x.lua', 'lua', '-- %s' },
  { 'wc3.bni', 'bni', '// %s' },
  { 'x.fdf', 'fdf', '// %s' },
  { 'x.wts', 'wts', '// %s' },
  { 'x.trg', 'trg', '// %s' },
  { 'x.mdl', 'mdl', '// %s' },
}
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, 'p')
for _, c in ipairs(cases) do
  local path = dir .. '/' .. c[1]
  vim.fn.writefile({ 'one' }, path)
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  check(vim.bo.filetype == c[2], c[1] .. ': filetype ' .. c[2])
  check(vim.bo.commentstring == c[3],
    c[1] .. ': commentstring ' .. vim.inspect(vim.bo.commentstring) .. ' == ' .. vim.inspect(c[3]))
end

-- Neovim's built-in gcc comments and uncomments a line.
vim.cmd('edit ' .. vim.fn.fnameescape(dir .. '/x.as'))
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'int value = 1;' })
vim.cmd('normal gcc')
local commented = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
check(commented == '// int value = 1;', 'gcc comments a line: ' .. vim.inspect(commented))
vim.cmd('normal gcc')
local uncommented = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
check(uncommented == 'int value = 1;', 'gcc uncomments a line: ' .. vim.inspect(uncommented))

-- A commentstring the user set is not overwritten.
local buf = vim.api.nvim_create_buf(true, false)
vim.bo[buf].commentstring = '/* %s */'
vim.bo[buf].filetype = 'angelscript'
lang.apply_commentstring(buf)
check(vim.bo[buf].commentstring == '/* %s */', 'user commentstring is kept')

-- Buffers already open before setup() get one too.
local late = vim.api.nvim_create_buf(true, false)
vim.bo[late].filetype = 'jass'
lang.apply_commentstring(late)
check(vim.bo[late].commentstring == '// %s', 'apply_commentstring sets an open buffer')

vim.fn.delete(dir, 'rf')
finish()
