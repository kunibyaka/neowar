# Changelog

## Unreleased

- Initial implementation: pure-Lua Neovim plugin over `wc3 server`
  (binary protocol client, in-process LSP shim, binary-files-as-text
  buffers, `:Wc3*` commands, warraft.org declarations, `:Wc3BuildServer`).
  The visual editors (trigger grid, SLK table, storage explorer, World
  Editor/model viewers) are phase-2 stubs; their files edit as text.
