local ok, telescope = pcall(require, 'telescope')
if not ok then return {} end

local okp, pickers = pcall(require, 'telescope.pickers')
local okf, finders = pcall(require, 'telescope.finders')
local okc, confmod = pcall(require, 'telescope.config')
local oka, actions = pcall(require, 'telescope.actions')
local oks, action_state = pcall(require, 'telescope.actions.state')
if not (okp and okf and okc and oka and oks) then return {} end
local conf = confmod.values

local function simple_picker(title, items, on_select)
  pickers.new({}, {
    prompt_title = title,
    finder = finders.new_table({ results = items }),
    sorter = conf.generic_sorter({}),
    attach_mappings = function(prompt_bufnr)
      actions.select_default:replace(function()
        actions.close(prompt_bufnr)
        local sel = action_state.get_selected_entry()
        if sel and sel[1] then on_select(sel[1]) end
      end)
      return true
    end,
  }):find()
end

return telescope.register_extension({
  exports = {
    projects = function()
      local all = require('neowar.project').manifests(vim.uv.cwd(), 200)
      simple_picker('WC3 Projects', all, function(path)
        vim.cmd.edit(vim.fn.fnameescape(path))
      end)
    end,
    maps = function()
      local all = vim.fs.find(function(name)
        return name:match('%.w3x$') or name:match('%.w3m$')
      end, { path = vim.uv.cwd(), type = 'file', limit = 200 })
      simple_picker('WC3 Maps', all, function(path)
        vim.cmd.edit(vim.fn.fnameescape(path))
      end)
    end,
    builds = function()
      require('neowar.picker').build()
    end,
    objects = function()
      require('neowar.picker').object_codes()
    end,
  },
})
