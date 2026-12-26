-- Languages: Neovim filetypes, the server's language ids, and which
-- files open as binary-as-text (the VS Code extension's
-- `OBJECT_LANGUAGES` / `LANGUAGES` in `extension.js`, and its
-- `package.json` languages).

local M = {}

--- Extensions whose files are binary but open as their BNI/MDL text
--- form (`wc3obj:` there; here the buffer is renamed to
--- `wc3obj:///...`), converted both ways by the server's `Objects`
--- request. Keyed by lowercase extension.
M.BINARY_TEXT_EXTS = {
  w3a = 'w3a', w3b = 'w3b', w3d = 'w3d', w3h = 'w3h', w3q = 'w3q',
  w3t = 'w3t', w3u = 'w3u', w3o = 'w3o',
  w3c = 'w3c', w3e = 'w3e', w3i = 'w3i', w3r = 'w3r', w3s = 'w3s',
  wai = 'wai', wct = 'wct', imp = 'imp', mmp = 'mmp', w3g = 'w3g',
  doo = 'doo', wtg = 'wtg', mdx = 'mdx',
}

--- Filetypes (== server language ids, mostly) the shim attaches to:
--- code, BNI and the binary-as-text forms. Mirrors `LANGUAGES`.
M.SUPPORTED = {
  jass = true, vjass = true, zinc = true, lua = true, angelscript = true,
  bni = true, slk = true, wts = true, txt2 = true, fdf = true,
  ['wc3-toc'] = true, trg = true, mdl = true,
  w3a = true, w3b = true, w3d = true, w3h = true, w3q = true,
  w3t = true, w3u = true, w3c = true, w3e = true, w3i = true,
  w3r = true, w3s = true, wai = true, wct = true, imp = true,
  mmp = true, w3g = true, doo = true, ['wc3-units'] = true,
  wtg = true, w3o = true, mdx = true,
}

--- Neovim filetype -> server language id. Identity except where noted.
M.LANG_OF_FT = {
  ['wc3-toc'] = 'wc3-toc',
  -- vJASS has no server language id of its own (it is JASS; the
  -- dialect comes from wc3.bni). Accept the common `vjass` filetype
  -- but send it as JASS.
  vjass = 'jass',
}

function M.lang_of(ft)
  return M.LANG_OF_FT[ft] or ft
end

--- Is the shim allowed to attach to this filetype (respecting config)?
function M.supported(ft)
  if not ft or ft == '' then return false end
  local cfg = require('neowar.config').get()
  if cfg.languages then
    if cfg.languages[ft] == false then return false end
    if cfg.languages[ft] == true then return true end
  end
  if ft == 'lua' and cfg.lua == false then return false end
  return M.SUPPORTED[ft] == true
end

--- The game's BNI `.txt` files, lowercase (`bni-names.js` in the
--- extension, checked there against the server's list).
M.BNI_FILES = {
  'aieditordata.txt', 'campaignabilityfunc.txt', 'campaignabilitystrings.txt',
  'campaignstrings.txt', 'campaignstrings_exp.txt', 'campaignunitfunc.txt',
  'campaignunitstrings.txt', 'campaignupgradefunc.txt', 'campaignupgradestrings.txt',
  'commandfunc.txt', 'commandstrings.txt', 'commonabilityfunc.txt',
  'commonabilitystrings.txt', 'humanabilityfunc.txt', 'humanabilitystrings.txt',
  'humanunitfunc.txt', 'humanunitstrings.txt', 'humanupgradefunc.txt',
  'humanupgradestrings.txt', 'itemabilityfunc.txt', 'itemstrings.txt',
  'itemfunc.txt', 'macstrings.txt', 'macworldeditstrings.txt', 'miscdata.txt',
  'miscgame.txt', 'miscui.txt', 'neutralabilityfunc.txt',
  'neutralabilitystrings.txt', 'neutralunitfunc.txt', 'neutralunitstrings.txt',
  'neutralupgradefunc.txt', 'neutralupgradestrings.txt', 'orcabilityfunc.txt',
  'orcabilitystrings.txt', 'orcunitfunc.txt', 'orcunitstrings.txt',
  'orcupgradefunc.txt', 'orcupgradestrings.txt', 'telemetry.txt',
  'tipstrings.txt', 'triggerdata.txt', 'triggerstrings.txt',
  'undeadabilityfunc.txt', 'undeadabilitystrings.txt', 'undeadunitfunc.txt',
  'undeadunitstrings.txt', 'undeadupgradefunc.txt', 'undeadupgradestrings.txt',
  'uniteditordata.txt', 'unitglobalstrings.txt', 'war3skins.txt',
  'worldeditdata.txt', 'worldeditgamestrings.txt', 'worldeditlayout.txt',
  'worldeditstrings.txt',
}

local BNI_SET = {}
for _, n in ipairs(M.BNI_FILES) do BNI_SET[n] = true end

--- Is the file at `path` BNI by its name? (extension `isBni`)
function M.is_bni(path)
  local name = path:match('[^/\\]*$'):lower()
  if name:sub(-4) == '.bni' then return true end
  if name:sub(-10) == '.patch.txt' then
    name = name:sub(1, -11) .. '.txt'
  end
  return BNI_SET[name] == true
    or (name:sub(1, 7) == 'war3map' and name:sub(-4) == '.txt')
end

--- `'commentstring'` defaults for the filetypes this plugin registers
--- (VS Code's `comments.lineComment` of the same languages), so
--- Neovim's built-in `gcc`/`gc` commenting works. Lua keeps its
--- runtime default (`-- %s`). SLK and `imp` have no comments.
M.COMMENTSTRING = {
  jass = '// %s', vjass = '// %s', zinc = '// %s', angelscript = '// %s',
  lua = '-- %s',
  bni = '// %s', fdf = '// %s', txt2 = '// %s', wts = '// %s',
  trg = '// %s', ['wc3-toc'] = '// %s', mdl = '// %s', wc3piece = '// %s',
  ['wc3-scenario'] = '// %s',
}
for _, ft in ipairs({
  'w3a', 'w3b', 'w3d', 'w3h', 'w3q', 'w3t', 'w3u', 'w3o', 'w3c',
  'w3e', 'w3i', 'w3r', 'w3s', 'wai', 'wct', 'mmp', 'w3g', 'doo',
  'wtg', 'mdx', 'wc3-units',
}) do
  M.COMMENTSTRING[ft] = '// %s'
end

--- Give `buf` its language's commentstring unless the user (or a
--- ftplugin) already set one.
function M.apply_commentstring(buf)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local cs = M.COMMENTSTRING[vim.bo[buf].filetype]
  if cs and vim.bo[buf].commentstring == '' then
    vim.bo[buf].commentstring = cs
  end
end

--- Register filetypes with Neovim. Called once from `setup()`.
function M.register_filetypes()
  local ext = {
    j = 'jass', pld = 'jass', ai = 'jass',
    -- vJASS has no extension of its own upstream (it's JASS's family);
    -- maps and toolchains still write .vj, so read it as JASS too.
    vj = 'jass',
    zn = 'zinc',
    ['as'] = 'angelscript', angelscript = 'angelscript',
    scenario = 'wc3-scenario',
    bni = 'bni', wts = 'wts', txt2 = 'txt2', fdf = 'fdf', toc = 'wc3-toc',
    slk = 'slk', trg = 'trg',
    -- binary-as-text forms: the ft is the server language; content is
    -- the text form after BufReadCmd converts it (see objects.lua)
    w3a = 'w3a', w3b = 'w3b', w3d = 'w3d', w3h = 'w3h', w3q = 'w3q',
    w3t = 'w3t', w3u = 'w3u', w3o = 'w3o', w3c = 'w3c', w3e = 'w3e',
    w3i = 'w3i', w3r = 'w3r', w3s = 'w3s', wai = 'wai', wct = 'wct',
    imp = 'imp', mmp = 'mmp', w3g = 'w3g', doo = 'doo', wtg = 'wtg',
    mdx = 'mdx', mdl = 'mdl',
  }
  local cfg = require('neowar.config').get()
  if cfg.lua ~= false then
    ext.lua = 'lua'
  end
  vim.filetype.add({
    extension = ext,
    filename = {
      ['wc3.bni'] = 'bni',
    },
    pattern = {
      -- game BNI tables (TriggerData.txt and friends), any case
      ['%.txt$'] = function(path)
        if M.is_bni(path) then return 'bni' end
      end,
      ['war3mapUnits%.doo$'] = 'wc3-units',
      ['war3map%.doo$'] = 'doo',
    },
  })
end

return M
