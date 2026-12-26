-- neowar configuration: `require('neowar').setup({...})`.
--
-- Every key is optional; the defaults below are the whole surface.

local M = {}

--- @class NeowarConfig
M.defaults = {
  --- The `wc3` binary (the one binary: `wc3 server` is the language
  --- backend, `wc3 build`/`test`/`settings`/`split` ride along).
  --- Resolution when nil: `$WC3_BIN`, `<plugin>/bin/wc3`,
  --- `<plugin>/bin/wc3-server`, then `wc3` / `wc3-server` on PATH.
  --- A `wc3-server` binary serves the LSP only; build/test commands
  --- then say so (see `:Wc3BuildServer`).
  bin = nil,
  --- The full `wc3` CLI binary for build/test/settings/split, when it
  --- differs from `bin` (e.g. `bin` is a `wc3-server`).
  cli_bin = nil,
  --- UjAPI folder (`UjAPI.dll`, `UjAPI.mpq`, `Modules/AngelScript.dll`):
  --- overrides `$WC3_UJAPI`, `<plugin>/ujapi` and `~/.wc3/ujapi`.
  ujapi = nil,
  --- Workspace roots sent to the server (`Init`). Nil: the current
  --- directory (re-sent on `:Wc3RootsChanged` / directory change).
  --- The server also loads the project of any file opened outside them.
  roots = nil,
  --- Start the server lazily, on the first supported buffer (default),
  --- or right away in `setup()`.
  lazy = true,
  --- Register the Lua filetype override: `.lua` files are analyzed by
  --- the server as map Lua. Set false to keep Neovim's Lua handling and
  --- leave Lua to a Lua language server (the shim then still attaches
  --- to `lua` buffers: set `lua = false` under `languages` instead if
  --- you want it off entirely; see `languages` below).
  lua = true,
  --- Languages the shim attaches to, by Neovim filetype. Nil: all of
  --- `lang.SUPPORTED`. Set a key to false to exclude it.
  languages = nil,
  --- Open a `.w3x`/`.w3m` as an info page (map name, files, commands)
  --- instead of binary garbage. `:Wc3Hex` still views the bytes.
  map_page = true,
  --- Open a WC3 image (`.blp`, `.dds`, `.tga`) as an info page instead of
  --- binary garbage (a terminal buffer cannot draw it). PNG/JPEG are left
  --- to image plugins; `:Wc3PreviewImage` reads every picture either way.
  image_page = true,
  --- Open the hub in this way: `tab`, `split`, `vsplit`, `split_above`,
  --- `float`, `replace` or `auto` (`vsplit` when wide, else `split`).
  --- `:Wc3Hub [project]` opens the optional overview on the current
  --- project (default: `tab`, a single full-window buffer like neogit).
  hub = {
    kind = 'tab',
  },
  --- WarRaft's site for the game's declarations (hover descriptions,
  --- `@pure`, post links). `false` turns the fetching off.
  warraft_url = 'https://warraft.org',
  --- How long a query waits for the server's answer (ms). Outlines and
  --- Fix get longer waits of their own, as in the VS Code extension.
  query_timeout_ms = 5000,
  --- Warn before a rename rewrites a map (edits inside `.w3x` archives).
  rename_warn_in_maps = true,
  --- Open image previews with this command (argv); nil: `vim.ui.open`.
  image_command = nil,
  --- Directory `:Wc3BuildServer` clones the sibling WarRaft repos into
  --- and builds there. Nil: `<plugin>/build-src` sibling `wc3-build-src`
  --- next to the plugin (`../wc3-build-src`).
  build_dir = nil,
  --- Rebuild the map (debounced) after a project file is written.
  --- Writes during a running build are skipped, not queued.
  build_on_save = false,
  --- Rebuild the map (debounced) when a project file changes on disk
  --- outside Neovim (the server watches and pushes File messages).
  build_on_external_change = false,
  --- Close a block on Enter after its opener (`loop` → `endloop`,
  --- `if x` → `if x then` … `endif`, `{}`, Lua `end`; JASS/Zinc/Lua/
  --- AngelScript). Enter inserts its newline normally first (indent and
  --- auto-pair plugins keep working); the closer is added after it.
  close_blocks = true,
  --- Log level for `vim.notify` diagnostics of the plugin itself.
  log_level = vim.log.levels.WARN,
  --- Keymaps for buffer editors and views. Set a key to false to disable it.
  --- trigger_view keys: context,toggle,delete,copy,cut,paste,move_up,move_down,
  --- move_up_alt,move_down_alt,new_after,new_before,new_variable,convert,text,help,close
  --- hub keys: open,build,test,diagnostics,project,map,objects,settings,refresh,help,close
  --- settings_form keys: edit,edit_alt,refresh,help,close
  keymaps = {
    trigger_view = {},
    objeditor = {},
    slk = {},
    ai = {},
    hub = {},
    settings_form = {},
  },
}

M.current = vim.deepcopy(M.defaults)

function M.apply(user)
  M.current = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), user or {})
  return M.current
end

function M.get()
  return M.current
end

--- Resolve a keymap from config.keymaps[group][name].
--- Returns nil when disabled (false), default when unset.
function M.key(group, name, default)
  local g = M.current.keymaps and M.current.keymaps[group]
  local k = g and g[name]
  if k == false then return nil end
  if type(k) == 'string' and k ~= '' then return k end
  return default
end

return M
