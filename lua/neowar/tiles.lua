-- A map's own `Terrain.slk` gone: its tiles' pathing (walking, flying,
-- building) may differ from the table that counts now. As `askTiles` in
-- the VS Code extension: ask whether to keep them in the project's
-- `tiles.bni`, and on yes answer the server's `TilesLost` with
-- `KeepTiles` (`server.keep_tiles`).

local server = require('neowar.server')
local util = require('neowar.util')

local pick = require('neowar.pick')

local M = {}

local KEEP = 'Keep in tiles.bni'
local USE_GAME = "Use the Game's"

--- The list shown in the prompt: up to 8 lines, then the rest counted.
function M.summary(tiles)
  local shown = {}
  for i = 1, math.min(#tiles, 8) do shown[#shown + 1] = tiles[i] end
  local text = table.concat(shown, '; ')
  if #tiles > 8 then
    text = text .. ('; and %d more'):format(#tiles - 8)
  end
  return text
end

--- A `TilesLost` push (`{root, table, tiles}`): ask, then keep or not.
function M.lost(msg)
  local root, table_path = msg.root or '', msg.table or ''
  local tiles = msg.tiles or {}
  -- A file saved by deleting it first is back in a moment (as
  -- extension.js); ask only if it's still gone.
  vim.defer_fn(function()
    if table_path ~= '' and vim.uv.fs_stat(table_path) then return end
    local prompt = ("%s: the map's Terrain.slk is gone. Tiles whose pathing "
      .. "differed from the game's: %d (walking, flying, building; 1 forbids): "
      .. "%s. Keep it in tiles.bni?"):format(util.basename(root), #tiles, M.summary(tiles))
    pick.select({ KEEP, USE_GAME }, { prompt = prompt }, function(choice)
      if choice ~= KEEP then return end
      if not server.is_running() then
        return util.error("WC3: the server isn't running, tiles.bni isn't written.")
      end
      server.keep_tiles(root, function(err)
        if err then util.error('WC3: ' .. err) end
      end)
    end)
  end, 500)
end

return M
