-- Minimal init for the headless specs: this plugin on the runtimepath,
-- no user config, no auto-setup (specs call setup() themselves).
local root = os.getenv('NEOWAR_ROOT')
assert(root, 'NEOWAR_ROOT not set (run via tests/run.sh)')
vim.opt.runtimepath:prepend(root)
vim.g.neowar_no_auto_setup = 1
vim.opt.swapfile = false
