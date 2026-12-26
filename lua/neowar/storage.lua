-- The game's files (storage explorer) as a picker: list every file of
-- the project's game layers through the model backend (`wc3 model`
-- LIST/READ), filter, open (model as MDL text, binary-as-text forms
-- converted, images previewed as PNG, sounds/others to a temp file),
-- or copy into the project to change it. The TUI form of the
-- extension's tile explorer (`storage-explorer.js`); opened files are
-- read-only `wc3game://` buffers, highlighted by the server like any
-- other document.

local util = require('neowar.util')
local lang = require('neowar.lang')
local server = require('neowar.server')
local backend = require('neowar.modelbackend')
local project = require('neowar.project')

local pick = require('neowar.pick')

local M = {}

local IMAGE_EXTS = {
  blp = true, dds = true, tga = true, png = true, jpg = true,
  jpeg = true, gif = true, webp = true, bmp = true, tif = true, tiff = true,
}
local SOUND_EXTS = { wav = true, mp3 = true, flac = true, ogg = true, mid = true }

local FT_BY_EXT = {
  j = 'jass', pld = 'jass', ai = 'jass', vj = 'jass', zn = 'zinc', lua = 'lua',
  ['as'] = 'angelscript', bni = 'bni', slk = 'slk', wts = 'wts',
  txt2 = 'txt2', fdf = 'fdf', toc = 'wc3-toc', trg = 'trg', mdl = 'mdl',
  mdx = 'mdx',
}

local function ft_for(name)
  local ext = util.ext_of(name)
  if ext == 'txt' and lang.is_bni(name) then return 'bni' end
  if lang.BINARY_TEXT_EXTS[ext] then return lang.BINARY_TEXT_EXTS[ext] end
  return FT_BY_EXT[ext] or vim.filetype.match({ filename = name }) or 'text'
end

local function open_scratch(manifest_path, name, text, ft)
  local uri = 'wc3game://' .. util.dirname(manifest_path) .. '/'
    .. name:gsub('\\', '/')
  local buf = util.scratch(uri, text, ft, true)
  vim.cmd('vsplit')
  vim.api.nvim_win_set_buf(0, buf)
  require('neowar.lsp').start_client(buf)
  return buf
end

local function sync_bytes(fn)
  return server.wait_for(fn, 120000)
end

local function open_with_default(path, use_image_cmd)
  local cmd = use_image_cmd and require('neowar.config').get().image_command or nil
  if cmd and #cmd > 0 then
    local argv = vim.deepcopy(cmd)
    argv[#argv + 1] = path
    vim.system(argv, {}, function() end)
  elseif vim.ui.open then
    vim.ui.open('file://' .. path)
  else
    util.info('WC3: written to ' .. path)
  end
end

--- Open (or copy) one storage file. `action`: 'open' | 'copy'.
function M.open_file(manifest_path, graphics, name, action)
  local root = util.dirname(manifest_path)
  local ext = util.ext_of(name)
  local as_mdl = ext == 'mdx' or ext == 'mdl'
  backend.read(manifest_path, graphics, name, as_mdl, function(bytes, err)
    if not bytes then
      return util.error(('WC3: %s: %s'):format(name, err or 'not read'))
    end
    if action == 'copy' then
      local rel = name:gsub('\\', '/')
      local dest = util.join(root, rel)
      local ok, werr = util.write_file(dest, bytes)
      if not ok then return util.error('WC3: ' .. tostring(werr)) end
      util.info(('WC3: %s copied to %s (close the read-only copy if open)'):format(name, dest))
      vim.cmd.edit(vim.fn.fnameescape(dest))
      return
    end
    if as_mdl then
      open_scratch(manifest_path, name, bytes, 'mdx')
      return
    end
    if lang.BINARY_TEXT_EXTS[ext] then
      server.ensure()
      local args = sync_bytes(function(cb)
        server.objects(require('neowar.protocol').OBJECTS_OP.TO_TEXT, name, bytes, cb)
      end)
      if not args then return util.error('WC3: the language server did not answer') end
      if args[1] then return util.error('WC3: ' .. args[1]) end
      open_scratch(manifest_path, name, args[2], ft_for(name))
      return
    end
    if IMAGE_EXTS[ext] then
      server.ensure()
      local args = sync_bytes(function(cb)
        server.convert(name, 'png', 90, 0, bytes, cb)
      end)
      if not args or not args[2] then
        return util.error('WC3: ' .. tostring(args and args[1] or 'convert failed'))
      end
      local tmp = vim.fn.tempname() .. '.png'
      util.write_file(tmp, args[2])
      open_with_default(tmp, true)
      util.info('WC3: preview of ' .. name .. ' (' .. tmp .. ')')
      return
    end
    if SOUND_EXTS[ext] then
      local tmp = vim.fn.tempname() .. '.' .. ext
      util.write_file(tmp, bytes)
      open_with_default(tmp)
      util.info('WC3: ' .. name .. ' written to ' .. tmp)
      return
    end
    local ft = ft_for(name)
    if ft ~= 'text' or ext == 'txt' then
      -- Text-like: open as a (read-only) game buffer.
      local is_text = true
      for i = 1, math.min(#bytes, 4096) do
        local b = bytes:byte(i)
        if b < 9 or (b > 13 and b < 32) then is_text = false break end
      end
      if is_text then
        open_scratch(manifest_path, name, bytes, ft)
        return
      end
    end
    local tmp = vim.fn.tempname() .. (ext ~= '' and ('.' .. ext) or '')
    util.write_file(tmp, bytes)
    open_with_default(tmp)
    util.info(('WC3: %s written to %s'):format(name, tmp))
  end)
end

--- Browse the project's game files: filter, pick, open/copy.
function M.open(arg)
  project.pick_manifest(arg, "The game's files of which project?", function(manifest_path)
    if not manifest_path then return end
    pick.select({ "The project's graphics", 'SD', 'HD' }, { prompt = 'Graphics:' }, function(choice)
      if not choice then return end
      local graphics = choice == 'SD' and 'sd' or choice == 'HD' and 'hd' or ''
      backend.list(manifest_path, graphics, function(names, err)
        if not names then
          return util.error('WC3: ' .. tostring(err))
        end
        local function filter_and_pick()
          vim.ui.input({ prompt = 'Filter game files (substring; empty = all): ' }, function(filter)
            if filter == nil then return end
            local items = {}
            local lower = filter:lower()
            for _, n in ipairs(names) do
              if lower == '' or n:lower():find(lower, 1, true) then
                items[#items + 1] = n
              end
            end
            if #items == 0 then
              util.notify('WC3: no game file matches "' .. filter .. '"')
              return filter_and_pick()
            end
            if #items > 5000 then
              util.notify(('WC3: %d files match; refine the filter'):format(#items), vim.log.levels.WARN)
              return filter_and_pick()
            end
            pick.select(items, { prompt = ('Game files (%d):'):format(#items) }, function(picked)
              if not picked then return filter_and_pick() end
              pick.select({ 'Open', 'Copy into the project', 'Back' }, { prompt = picked .. ':' }, function(action)
                if action == 'Open' then
                  M.open_file(manifest_path, graphics, picked, 'open')
                elseif action == 'Copy into the project' then
                  M.open_file(manifest_path, graphics, picked, 'copy')
                else
                  filter_and_pick()
                end
              end)
            end)
          end)
        end
        filter_and_pick()
      end)
    end)
  end)
end

return M
