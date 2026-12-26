-- Binary map files as text: `.w3a` object data, cameras, regions,
-- sounds, terrain header, map info, doodads/units, replays, imports,
-- minimap icons, the custom script, triggers, AI data and models
-- (`.mdx` as MDL) open as their text form and save back into the
-- binary file -- the VS Code extension's `wc3obj:` file system, as
-- Neovim buffers (`wc3obj:///abs/path`, `wc3map:///abs/map.w3x/inner`).
--
-- Conversion both ways is the server's `Objects` request (kind 9),
-- dispatched by the file's name there (objects, cameras, terrain,
-- mapinfo, regions, sounds, ai, imports, minimap, replays, placement,
-- triggers, customtext, models). Saving refuses what does not convert,
-- with the server's reason, and the buffer stays modified.
--
-- Two behaviours of the extension are kept: a map's triggers
-- (`war3map.wtg`) and custom script (`war3map.wct`) save together
-- (the code of custom-text triggers is in the one by their places in
-- the other), and a file the server cannot read says so in the buffer
-- with `:Wc3Hex` as the way to its bytes (the hex editor there).

local util = require('neowar.util')
local lang = require('neowar.lang')
local server = require('neowar.server')

local M = {}

local PAIRED = { ['war3map.wtg'] = 'war3map.wct', ['war3map.wct'] = 'war3map.wtg' }

-- Images opened as an info page instead of binary garbage (`image_page`).
-- Only WC3's own formats: PNG/JPEG are general-purpose (an image plugin
-- may own them), the commands still read every picture.
local IMAGE_PAGE_EXTS = { blp = true, dds = true, tga = true }

local function cfg()
  return require('neowar.config').get()
end

local function ft_for_path(path)
  local base = util.basename(path):lower()
  local ext = util.ext_of(path)
  if base == 'war3mapunits.doo' then return 'wc3-units' end
  if ext == 'doo' then return 'doo' end
  if lang.BINARY_TEXT_EXTS[ext] then
    if ext == 'mdx' then return 'mdx' end
    return lang.BINARY_TEXT_EXTS[ext]
  end
  local ft = vim.filetype.match({ filename = path })
  return ft
end

local function set_lines(buf, text)
  local lines = {}
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    lines[#lines + 1] = line:gsub('\r$', '')
  end
  if text:sub(-1) == '\n' and lines[#lines] == '' then lines[#lines] = nil end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
end

local function fail_read(buf, path, err)
  local lines = {
    '-- WC3: cannot read ' .. util.basename(path) .. ': ' .. err,
    '-- Its bytes: :Wc3Hex ' .. path,
  }
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  vim.bo[buf].filetype = 'text'
  vim.b[buf].neowar_read_error = err
  vim.bo[buf].modified = false
  vim.schedule(function() util.error(lines[1]) end)
end

local function proto()
  return require('neowar.protocol')
end

--- Convert bytes of `name` to text (server `Objects`, TO_TEXT).
--- Returns text, or nil + error. Blocks (BufReadCmd context).
local function to_text(name, bytes)
  local args = server.wait_for(function(cb)
    server.objects(proto().OBJECTS_OP.TO_TEXT, name, bytes, cb)
  end, 60000)
  if not args then return nil, 'the language server did not answer' end
  if args[1] then return nil, args[1] end
  return args[2]
end

--- Convert bytes of `name` to its text form (for callers outside a
--- BufReadCmd, e.g. Telescope previews). Returns text, or nil + error.
function M.text_form(name, bytes)
  local ok, reason = server.ensure()
  if not ok then return nil, reason or 'cannot start wc3 server' end
  return to_text(name, bytes)
end

--- Convert text of `name` to bytes (TO_BYTES). Returns bytes, or nil+err.
local function to_bytes(name, text)
  local args = server.wait_for(function(cb)
    server.objects(proto().OBJECTS_OP.TO_BYTES, name, text, cb)
  end, 60000)
  if not args then return nil, 'the language server did not answer' end
  if args[1] then return nil, args[1] end
  return args[2]
end

local function fs_sync(op, path, to, flags, data)
  local args = server.wait_for(function(cb)
    server.fs(op, path, to, flags, data, function(ans, err)
      cb(ans, err)
    end)
  end, 60000)
  if not args then return nil, 'the language server did not answer' end
  return args[1], args[2]
end

local function ensure_server()
  if server.is_running() then return true end
  local ok, reason = server.ensure()
  if not ok then
    util.error('neowar: ' .. (reason or 'cannot start wc3 server'))
    return false
  end
  return true
end

local function read_plain_binary(buf, path)
  local bytes, err = util.read_file(path)
  if not bytes then
    -- A new file: empty buffer, the conversion happens on save.
    set_lines(buf, '')
    vim.bo[buf].filetype = ft_for_path(path) or 'text'
    pcall(vim.api.nvim_buf_set_name, buf, 'wc3obj://' .. path)
    return
  end
  if not ensure_server() then return fail_read(buf, path, err or 'no server') end
  local text, cerr = to_text(path, bytes)
  if not text then return fail_read(buf, path, cerr) end
  set_lines(buf, text)
  vim.bo[buf].fileformat = 'unix'
  vim.bo[buf].filetype = ft_for_path(path) or 'text'
  -- The doc id on the wire is the wc3obj URI (as in the extension);
  -- the file the server finds its project through is the real path.
  pcall(vim.api.nvim_buf_set_name, buf, 'wc3obj://' .. path)
  vim.b[buf].neowar_binary_path = path
end

local function read_wc3map(buf, uri)
  local inner = select(2, util.id_and_path(uri))
  vim.b[buf].neowar_map_path = inner
  if not ensure_server() then
    return fail_read(buf, inner, 'no server')
  end
  local protocol = require('neowar.protocol')
  local ans, err = fs_sync(protocol.FS_OP.STAT, inner, '', 0, '')
  if not ans then return fail_read(buf, inner, err or 'stat failed') end
  if ans.error == 1 then
    -- Not in the map (yet): a new file, empty.
    set_lines(buf, '')
    vim.bo[buf].filetype = ft_for_path(inner) or vim.filetype.match({ filename = inner }) or 'text'
    if lang.BINARY_TEXT_EXTS[util.ext_of(inner)] then
      -- A new binary-as-text file starts as its (empty) text form.
    end
    return
  end
  if ans.error then
    return fail_read(buf, inner, 'Fs stat: ' .. tostring(ans.error_message or ans.error))
  end
  if ans.stat and ans.stat.kind == 2 then
    set_lines(buf, '-- ' .. inner .. ' is a folder in the map.\n-- :Wc3MapFiles lists a map\'s files.')
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = 'text'
    return
  end
  local rd = fs_sync(protocol.FS_OP.READ, inner, '', 0, '')
  if not rd or rd.error then
    return fail_read(buf, inner, tostring(rd and rd.error_message or 'read failed'))
  end
  local ext = util.ext_of(inner)
  if lang.BINARY_TEXT_EXTS[ext] then
    local text, cerr = to_text(inner, rd.data)
    if not text then return fail_read(buf, inner, cerr) end
    set_lines(buf, text)
    vim.bo[buf].filetype = ft_for_path(inner) or 'text'
  else
    set_lines(buf, rd.data)
    vim.bo[buf].filetype = vim.filetype.match({ filename = inner }) or 'text'
  end
end

--- An image as an info page: what `wc3 texture` reads of it, and the
--- commands that work on it. The TUI form of the extension's image
--- viewer (no picture can be drawn in a terminal buffer).
local function read_image_page(buf, path)
  vim.b[buf].neowar_image_page = path
  local lines = { 'Warcraft III image: ' .. path, '' }
  local bytes = util.read_file(path)
  if bytes and ensure_server() then
    local args = server.wait_for(function(cb) server.texture(path, bytes, cb) end)
    if args and args[1] then
      lines[#lines + 1] = 'error: ' .. tostring(args[1])
      lines[#lines + 1] = ''
    elseif args and type(args[2]) == 'table' then
      local t = args[2]
      lines[#lines + 1] = ('%-10s %s %s'):format('format:',
        t.version ~= '' and t.version or '?', t.encoding ~= '' and t.encoding or '?')
      lines[#lines + 1] = ('%-10s %d×%d, alpha %d bits'):format('size:', t.width, t.height, t.alpha_bits)
      for i, m in ipairs(t.mips or {}) do
        lines[#lines + 1] = ('%-10s mip %d: %d×%d%s'):format('', i - 1, m.width, m.height,
          m.error ~= '' and (' — ' .. m.error .. ' (damaged)') or '')
      end
      if t.cells and #t.cells > 0 then
        lines[#lines + 1] = ('%-10s %d pathing cells'):format('', #t.cells)
      end
      lines[#lines + 1] = ''
    end
  elseif not bytes then
    lines[#lines + 1] = 'error: cannot read the file'
    lines[#lines + 1] = ''
  end
  for _, l in ipairs({
    'Commands:',
    '  :Wc3PreviewImage  open it in the picture viewer',
    '  :Wc3ImageInfo     this info in a float',
    '  :Wc3ImageConvert  convert to BLP/PNG/JPEG/TGA',
    '  :Wc3ImageGridCut  cut a sheet into cells',
    '  :Wc3Hex           its bytes in a hex buffer',
  }) do
    lines[#lines + 1] = l
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  -- No write: a page is not the file (the bytes are :Wc3Hex's).
  vim.bo[buf].buftype = 'nowrite'
  vim.bo[buf].filetype = 'text'
  vim.bo[buf].modified = false
end

local function read_map_page(buf, path)  vim.b[buf].neowar_map_page = path
  local lines = { 'Warcraft III map: ' .. path, '' }
  if ensure_server() then
    local protocol = require('neowar.protocol')
    local ans = fs_sync(protocol.FS_OP.INFO, path, '', 0, '')
    if ans and not ans.error and ans.data and ans.data ~= '' then
      local ok, info = pcall(vim.json.decode, ans.data)
      if ok and type(info) == 'table' then
        for _, key in ipairs({ 'name', 'author', 'tileset', 'size', 'players', 'files', 'unnamed' }) do
          if info[key] ~= nil then
            lines[#lines + 1] = ('%-10s %s'):format(key .. ':', tostring(info[key]))
          end
        end
        for key, value in pairs(info) do
          local known = false
          for _, k in ipairs({ 'name', 'author', 'tileset', 'size', 'players', 'files', 'unnamed' }) do
            if k == key then known = true end
          end
          if not known and type(value) ~= 'table' then
            lines[#lines + 1] = ('%-10s %s'):format(key .. ':', tostring(value))
          end
        end
        lines[#lines + 1] = ''
      else
        lines[#lines + 1] = ans.data
        lines[#lines + 1] = ''
      end
    end
  end
  for _, l in ipairs({
    'Commands:',
    '  :Wc3MapFiles    its files (open one)',
    '  :Wc3MapInfo     this page again',
    '  :Wc3MapRestoreNames [--deep]   names for its nameless files ((listfile))',
    '  :Wc3MapToFolder convert its named files into a folder project',
    '  :Wc3Hex         its bytes in a hex buffer',
    '  :Wc3Build       once it is a project root (wc3.bni)',
    '',
    'Edit its files as text: commands and .wtg/.wct above are the text forms.',
  }) do
    lines[#lines + 1] = l
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  vim.bo[buf].filetype = 'text'
  vim.bo[buf].modified = false
end

local writing = {}

--- Write one buffer through its conversion. True on success (the
--- buffer is unmodified), nil + reason on failure.
function M.write_buffer(buf)
  if writing[buf] then return true end
  local name = vim.api.nvim_buf_get_name(buf)
  if vim.b[buf].neowar_map_page then
    util.error('neowar: a map page is not saved; use :Wc3MapFiles for its files')
    return nil, 'map page'
  end
  local id, path = util.id_and_path(name)
  local is_map = name:sub(1, 9) == 'wc3map://'
  local is_obj = name:sub(1, 9) == 'wc3obj://'
  if path == '' then return nil, 'no file for this buffer' end
  local base_lower = util.basename(path):lower()
  local twin_name = PAIRED[base_lower]

  writing[buf] = true
  local ok, reason = pcall(function()
    -- Paired save first: the twin dirty buffer goes with this one.
    if twin_name and (is_obj or is_map) then
      for _, other in ipairs(vim.api.nvim_list_bufs()) do
        if other ~= buf and vim.api.nvim_buf_is_loaded(other) and vim.bo[other].modified then
          local oname = vim.api.nvim_buf_get_name(other)
          local opath = select(2, util.id_and_path(oname))
          if util.basename(opath):lower() == twin_name
            and util.dirname(opath) == util.dirname(path) then
            M.write_buffer(other)
          end
        end
      end
    end
    if not ensure_server() then error('no server') end
    local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') .. '\n'
    local ext = util.ext_of(path)
    local bytes = text
    if lang.BINARY_TEXT_EXTS[ext] or is_obj then
      local converted, cerr = to_bytes(path, text)
      if not converted then error(cerr or 'conversion failed') end
      bytes = converted
    end
    local protocol = require('neowar.protocol')
    if is_map then
      local flags = protocol.FS_FLAG.CREATE + protocol.FS_FLAG.OVERWRITE
      local ans, err = fs_sync(protocol.FS_OP.WRITE, path, '', flags, bytes)
      if not ans then error(err or 'Fs write failed') end
      if ans.error then
        error('Fs write: ' .. tostring(ans.error_message ~= '' and ans.error_message or ans.error))
      end
    else
      local written, werr = util.write_file(path, bytes)
      if not written then error(werr or 'write failed') end
    end
    vim.bo[buf].modified = false
    return true
  end)
  writing[buf] = nil
  if not ok then
    util.error(("WC3: can't save %s: %s"):format(util.basename(path), tostring(reason)))
    return nil, reason
  end
  _ = id
  return true
end

function M.register()
  local group = vim.api.nvim_create_augroup('neowar-objects', { clear = true })
  local binary_patterns = {}
  for ext in pairs(lang.BINARY_TEXT_EXTS) do
    binary_patterns[#binary_patterns + 1] = '*.' .. ext
  end
  local read_patterns = vim.list_extend(vim.deepcopy(binary_patterns),
    { 'wc3obj://*', 'wc3map://*' })
  if cfg().map_page then
    read_patterns[#read_patterns + 1] = '*.w3x'
    read_patterns[#read_patterns + 1] = '*.w3m'
  end
  if cfg().image_page then
    local image_patterns = {}
    for ext in pairs(IMAGE_PAGE_EXTS) do image_patterns[#image_patterns + 1] = '*.' .. ext end
    vim.api.nvim_create_autocmd('BufReadCmd', {
      group = group,
      pattern = image_patterns,
      callback = function(ev)
        read_image_page(ev.buf, vim.api.nvim_buf_get_name(ev.buf))
      end,
    })
  end
  vim.api.nvim_create_autocmd('BufReadCmd', {
    group = group,
    pattern = read_patterns,
    callback = function(ev)
      local buf = ev.buf
      local name = vim.api.nvim_buf_get_name(buf)
      if name:sub(1, 9) == 'wc3map://' then
        read_wc3map(buf, name)
      elseif name:sub(1, 9) == 'wc3obj://' then
        local path = select(2, util.id_and_path(name))
        read_plain_binary(buf, path)
      elseif util.has_ext(name, 'w3x') or util.has_ext(name, 'w3m') then
        if cfg().map_page then
          read_map_page(buf, name)
        end
      else
        read_plain_binary(buf, name)
      end
    end,
  })
  local write_patterns = vim.list_extend(vim.deepcopy(binary_patterns),
    { 'wc3obj://*', 'wc3map://*', '*.w3x', '*.w3m' })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = group,
    pattern = write_patterns,
    callback = function(ev)
      local buf = ev.buf
      -- A plain text buffer (no conversion pending) writes normally:
      -- binary-as-text buffers are renamed wc3obj://, maps are pages.
      if vim.b[buf].neowar_map_page then
        M.write_buffer(buf)
        vim.bo[buf].modified = true
        return
      end
      local name = vim.api.nvim_buf_get_name(buf)
      local is_binary = name:sub(1, 9) == 'wc3obj://' or name:sub(1, 9) == 'wc3map://'
        or lang.BINARY_TEXT_EXTS[util.ext_of(name)]
      if not is_binary then return end
      M.write_buffer(buf)
      if vim.bo[buf].modified then
        -- write_buffer kept it modified on failure; nothing more to do.
      end
    end,
  })
end

return M
