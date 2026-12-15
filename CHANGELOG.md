# Changelog

## Unreleased

- Initial implementation: pure-Lua Neovim plugin over `wc3 server`
  (binary protocol client, in-process LSP shim, binary-files-as-text
  buffers, `:Wc3*` commands, warraft.org declarations, `:Wc3BuildServer`).
- Phase 2 (buffer UIs): trigger editor (`:Wc3TriggerView`, tree + view,
  ops/dialogs, custom-script pieces, convert to custom text), SLK table
  (`:Wc3SlkTable`), game-files storage picker (`:Wc3Storage` over the
  `wc3 model` backend), Extract Triggers (`:Wc3ExtractTriggers`).
- Removed from the plans (no TUI form): World Editor / model viewer /
  console / Edit-UI webviews, DAP debugger, RMBG, model previews,
  WarRaft publish.
