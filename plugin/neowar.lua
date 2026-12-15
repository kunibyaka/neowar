-- neowar entry point. Calls `setup()` with defaults unless
-- `vim.g.neowar_no_auto_setup` is set (then call
-- `require('neowar').setup({...})` yourself, e.g. from lazy.nvim's
-- `config`/`opts` -- in which case a second `setup()` only updates
-- the configuration).
if vim.g.loaded_neowar then return end
vim.g.loaded_neowar = 1
if not vim.g.neowar_no_auto_setup then
  require('neowar').setup()
end
