-- The game's folder: remembered between runs, checked with `wc3 game`
-- (version, classic/Reforged, whether Test Map runs it), and picked in
-- the shared picker with its version in each row and a preview of the
-- full answer (`game-folder.js` in the VS Code extension).

local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local pick = require('neowar.pick')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function clean(v)
  if type(v) ~= 'table' then return v end
  local out = {}
  for k, item in pairs(v) do
    if item ~= vim.NIL then out[k] = clean(item) end
  end
  return out
end

local function games_file()
  return vim.fn.stdpath('state') .. '/neowar/games.json'
end

--- The remembered game folders that are still there, latest first.
function M.remembered()
  local text = util.read_file(games_file())
  if not text then return {} end
  local ok, decoded = pcall(vim.json.decode, text)
  local out = {}
  if ok and type(decoded) == 'table' then
    for _, g in ipairs(decoded) do
      if util.is_game_dir(g) then out[#out + 1] = g end
    end
  end
  return out
end

--- Put `game` first among the remembered ones (at most 20).
function M.remember(game)
  if not game then return end
  local all = { game }
  for _, g in ipairs(M.remembered()) do
    if g ~= game then all[#all + 1] = g end
  end
  for i = 21, #all do all[i] = nil end
  vim.fn.mkdir(util.dirname(games_file()), 'p')
  util.write_file(games_file(), vim.json.encode(all))
end

--- The remembered folders and those the workspace's projects name (only
--- folders that look like a game's at a glance).
function M.known_folders()
  local out, seen = {}, {}
  local function add(g)
    if g and util.is_game_dir(g) and not seen[g] then
      seen[g] = true
      out[#out + 1] = g
    end
  end
  for _, g in ipairs(M.remembered()) do add(g) end
  for _, f in ipairs(project.manifests(nil, 50)) do
    local text = util.read_file(f)
    if text then
      for _, raw in ipairs(manifest.get(text, 'project', 'game')) do
        local g = manifest.unvalue(raw)
        if g ~= '' then
          if g:sub(1, 1) ~= '/' and not g:match('^%a:') then
            g = util.join(util.dirname(f), g)
          end
          add(g)
        end
      end
    end
  end
  return out
end

--- `1.26.0.6401` / `Reforged 3.0.1.24371`, as the extension shows it.
function M.version_of(c)
  local version = c.version
  if version == nil or version == vim.NIL or version == '' then
    version = 'version not known'
  end
  if c.kind == 'reforged' then return 'Reforged ' .. tostring(version) end
  return tostring(version)
end

--- UjAPI marker files in `folder`: `{dll=, mpq=, module=, any=}`.
function M.ujapi_flags(folder)
  local function file(rel)
    local st = vim.uv.fs_stat(util.join(folder, rel))
    return st ~= nil and st.type == 'file'
  end
  local f = {
    dll = file('UjAPI.dll'),
    mpq = file('UjAPI.mpq'),
    module = file('Modules/AngelScript.dll'),
  }
  f.any = f.dll or f.mpq or f.module
  return f
end

function M.is_ujapi_folder(folder)
  return folder and M.ujapi_flags(folder).any or false
end

--- One checked folder as the lines a float/preview shows.
function M.format_result(c)
  local lines = {}
  if c.error and c.error ~= vim.NIL and c.error ~= '' then
    lines[#lines + 1] = '✗ ' .. tostring(c.folder)
    lines[#lines + 1] = '  ' .. tostring(c.error)
    return lines
  end
  lines[#lines + 1] = '✓ ' .. tostring(c.folder)
  lines[#lines + 1] = '  ' .. M.version_of(c)
  if c.runs and c.runs ~= vim.NIL and c.runs ~= '' then
    lines[#lines + 1] = '  Test Map: ' .. tostring(c.runs)
  else
    lines[#lines + 1] = '  Test Map: ok'
  end
  local uj = M.ujapi_flags(c.folder)
  if uj.any then
    local files = {}
    if uj.dll then files[#files + 1] = 'UjAPI.dll' end
    if uj.mpq then files[#files + 1] = 'UjAPI.mpq' end
    if uj.module then files[#files + 1] = 'Modules/AngelScript.dll' end
    lines[#lines + 1] = '  UjAPI: ' .. table.concat(files, ', ')
  end
  return lines
end

--- Check `folders` with `wc3 game`: `cb(checked[]|nil, error)`.
function M.check(folders, cb)
  if not folders or #folders == 0 then return cb({}) end
  project.run_wc3(vim.list_extend({ 'game' }, folders), {}, function(r)
    if r.code ~= 0 then
      local e = trim(r.err)
      if e == '' then e = trim(r.out) end
      if e == '' then e = 'exit code ' .. tostring(r.code) end
      return cb(nil, e)
    end
    local ok, list = pcall(vim.json.decode, r.out or '')
    if not ok or type(list) ~= 'table' then
      return cb(nil, 'wc3 game: the answer is not JSON')
    end
    for i, c in ipairs(list) do list[i] = clean(c) end
    cb(list)
  end)
end

--- Pick a game's folder: known ones with their versions, or browse to
--- one (checked with `wc3 game`). `opts.later`: offer Later (new project);
--- `opts.prompt`: picker title. `cb(game|nil, cancelled)` (cancelled is
--- false for Later, true for a cancelled dialog).
function M.pick(opts, cb)
  opts = opts or {}
  cb = cb or function() end
  local function preview(item)
    if item.check then
      if item.check.unchecked then
        return { tostring(item.check.folder or ''), '(not checked: wc3 game failed)' }
      end
      return M.format_result(item.check)
    end
    return { item.label or '' }
  end
  local function ask_folder()
    vim.ui.input({
      prompt = "The game's folder (Warcraft III 1.26a or Reforged): ",
      default = vim.uv.cwd() .. '/',
    }, function(folder)
      if not folder or trim(folder) == '' then return cb(nil, true) end
      folder = vim.fn.expand(folder)
      M.check({ folder }, function(checked, err)
        local c = checked and checked[1]
        local why = err
        if c and c.error and c.error ~= vim.NIL and c.error ~= '' then why = c.error end
        if not c and not why then why = folder .. " isn't a game's folder" end
        if why then
          pick.select({ 'Choose Another…', 'Cancel' }, {
            prompt = 'WC3: ' .. tostring(why),
          }, function(choice)
            if choice == 'Choose Another…' then ask_folder() else cb(nil, true) end
          end)
        else
          M.remember(folder)
          cb(folder, false)
        end
      end)
    end)
  end
  local function show(checked)
    local items = {}
    for _, c in ipairs(checked or {}) do
      local label
      if c.unchecked then
        label = '📁 ' .. tostring(c.folder or '')
      else
        label = ('📁 %s — %s%s  %s'):format(util.basename(c.folder or ''), M.version_of(c),
          M.is_ujapi_folder(c.folder) and ' [UjAPI]' or '',
          tostring(c.folder or ''))
      end
      items[#items + 1] = { label = label, game = c.folder, check = c }
    end
    items[#items + 1] = { label = "📂 Choose the Game's Folder…", browse = true }
    if opts.later then
      items[#items + 1] = { label = 'Later (game= in wc3.bni, when you have it)', later = true }
    end
    pick.select(items, {
      prompt = opts.prompt or "The game the project is for (its files are under the map's)",
      format_item = function(it) return it.label end,
      preview = preview,
      preview_title = 'Game',
    }, function(item)
      if not item then return cb(nil, true) end
      if item.later then return cb(nil, false) end
      if item.browse then return ask_folder() end
      M.check({ item.game }, function(checked, err)
        local c = checked and checked[1]
        local why = err
        if c and c.error and c.error ~= vim.NIL and c.error ~= '' then why = c.error end
        if why or not c then
          util.notify('WC3: ' .. tostring(why or ('not a game\'s folder: ' .. tostring(item.game))),
            vim.log.levels.WARN)
          return M.pick(opts, cb)
        end
        M.remember(item.game)
        cb(item.game, false)
      end)
    end)
  end
  local known = M.known_folders()
  if #known == 0 then return show({}) end
  M.check(known, function(checked)
    if not checked then
      -- No versions to show (CLI error): still list the folders by path.
      local fallback = {}
      for _, g in ipairs(known) do fallback[#fallback + 1] = { folder = g, unchecked = true } end
      return show(fallback)
    end
    show(checked)
  end)
end

return M
