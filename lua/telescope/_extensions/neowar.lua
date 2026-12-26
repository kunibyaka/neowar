-- Telescope extension over the plugin's own pickers (`neowar.pick`).
local ok, telescope = pcall(require, 'telescope')
if not ok then return {} end

return telescope.register_extension({
  exports = {
    projects = function() require('neowar.picker').open_project() end,
    maps = function() require('neowar.picker').maps_picker() end,
    builds = function() require('neowar.picker').build() end,
    objects = function() require('neowar.picker').object_codes() end,
    transitions = function() require('neowar.transitions').open({}) end,
    transitions_last = function() require('neowar.transitions').last({}) end,
    games = function()
      require('neowar.game').pick({ prompt = 'WC3 Game folders' }, function(folder)
        if folder then require('neowar.cli').game_check({ folder }) end
      end)
    end,
    tools = function() require('neowar.cli').tool({}) end,
  },
})
