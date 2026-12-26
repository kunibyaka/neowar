-- Contextual help (`:Wc3Help`): the buffer's keymaps and the commands
-- that matter for what is in front of you, plus every command's own
-- description from the registered user commands.

local util = require('neowar.util')
local project = require('neowar.project')

local M = {}

local VIEW_KEYS = {
  wc3view = {
    'Trigger view keys:',
    '  <CR>      on a value: edit it / replace function',
    '  e         toggle on/off        x  delete       y copy    Y cut',
    '  p         paste after          <M-j>/<M-k> move line',
    '  o / O     new after / before   n  new variable',
    '  gc        convert to custom text (then opens its code)',
    '  gt        show in the text     q  close        ?  this help',
  },
  wc3tree = {
    'Trigger tree keys:',
    '  <CR>      pick trigger        nc  new category   nt  new trigger',
    '  dd        delete              rc  rename cat.    mv  move trigger',
    '  <M-k>/<M-j>  move trigger in its category',
    '  q         close',
  },
  wc3ai = {
    'AI editor keys:',
    '  <CR>      section action (condition menu / fields)',
    '  e         edit a field        c   condition menu',
    '  a         add section         d   delete section',
    '  J/K       move section        y/x copy / cut    p  paste',
    '  s         export AI script    r   refresh        ?  this help',
    '  q         close',
  },
  wc3field = {
    'Object field editor keys:',
    '  <CR>/e    edit a field value  a   add field',
    '  d         delete field        r   rename rawcode',
    '  t         go to the text      g   refresh      q  close',
  },
  wc3slk = {
    'SLK table keys:',
    '  <CR>/e/i  edit the cell       d   clear/delete cell',
    '  t         go to the text      q   close',
  },
  wc3log = {
    'Test Map log keys:',
    '  <CR>      jump to the source line of a diagnostic',
    '  :copen    the quickfix list      :q closes the split',
  },
  wc3state = {
    'JASS state (JSON) buffer:',
    '  TODO/read only preview; :q closes',
  },
  wc3hub = {
    'WC3 Hub keys (single full-window buffer in its own tab):',
    '  <CR>      open the thing at the cursor / toggle a section',
    '  b         Build & Test menu        t  Test Map',
    '  d         diagnostics picker       p  Project menu',
    '  m         Map tools menu           o  Objects menu (object editor)',
    '  s         settings form            g  refresh',
    '  ?         help                     q  close the hub tab',
    '  Files, diagnostics, the settings form and the object editor open',
    '  in the same window; q/back from the editors returns to the hub.',
  },
  wc3settings = {
    'Project Settings form keys:',
    '  <CR>/e    edit the row at the cursor',
    '  g         refresh                  q  close',
    '  ?         help',
  },
}

local CODE_FTS = {
  jass = true, vjass = true, zinc = true, lua = true, angelscript = true,
}

local OBJECT_FTS = {
  w3a = true, w3b = true, w3d = true, w3h = true,
  w3q = true, w3t = true, w3u = true, w3o = true,
}

local GENERIC_CMDS = {
  'Wc3Pick', 'Wc3Help', 'Wc3Diagnostics', 'Wc3Grep', 'Wc3ProjectSettings',
  'Wc3TestMap', 'Wc3TestLog', 'Wc3Build', 'Wc3Preflight', 'Wc3Status', 'Wc3ServerLog',
  'Wc3Hub',
}

local HUB_CMDS = {
  'Wc3Hub', 'Wc3Build', 'Wc3BuildLast', 'Wc3TestMap', 'Wc3TestLog',
  'Wc3Diagnostics', 'Wc3Grep', 'Wc3ProjectSettings', 'Wc3SettingsForm',
  'Wc3ProjectInfo', 'Wc3ChooseGame', 'Wc3AllSettings',
  'Wc3ObjectBrowser', 'Wc3ObjectEditor', 'Wc3ObjectNew', 'Wc3ObjectStandards',
  'Wc3ObjectFind', 'Wc3ObjectDiff', 'Wc3MapFiles', 'Wc3Units', 'Wc3Doodads',
  'Wc3Regions', 'Wc3Cameras', 'Wc3Sounds', 'Wc3Imports', 'Wc3MinimapIcons',
  'Wc3Wts', 'Wc3Preflight', 'Wc3MissingAssets', 'Wc3JassState', 'Wc3GamePlay',
  'Wc3TriggerSearch', 'Wc3TriggerView', 'Wc3AiEditor', 'Wc3SlkTable',
  'Wc3Ujapi', 'Wc3Pick', 'Wc3PickProject',
}

local SETTINGS_CMDS = {
  'Wc3SettingsForm', 'Wc3ProjectSettings', 'Wc3ProjectInfo', 'Wc3AllSettings',
  'Wc3ChooseGame', 'Wc3Build', 'Wc3TestMap', 'Wc3Grep', 'Wc3Pick',
}

local CODE_CMDS = {
  'Wc3Build', 'Wc3BuildLast', 'Wc3TestMap', 'Wc3TestMapLast',
  'Wc3TestLog', 'Wc3JassState', 'Wc3Fix', 'Wc3QuickFix', 'Wc3ExpandMacros',
  'Wc3Split', 'Wc3RefactorMove', 'Wc3RefactorExtractFunction',
  'Wc3RefactorExtractLocal', 'Wc3RefactorInline',
  'Wc3Diagnostics', 'Wc3Grep', 'Wc3ProjectSettings', 'Wc3Symbols', 'Wc3CodeActions',
  'Wc3TriggerFunctions', 'Wc3TriggerTypes', 'Wc3Natives',
  'Wc3Ujapi', 'Wc3UjapiInstall', 'Wc3NewAngelScriptProject', 'Wc3SwitchToAngelScript',
  'Wc3AsIncludes', 'Wc3AsApi',
}

local BNI_CMDS = {
  'Wc3ProjectInfo', 'Wc3ProjectSettings', 'Wc3ChooseGame',
  'Wc3AllSettings', 'Wc3Build', 'Wc3TestMap', 'Wc3ProjectRoot',
  'Wc3Grep', 'Wc3Diagnostics', 'Wc3Ujapi', 'Wc3UjapiInstall',
  'Wc3NewAngelScriptProject', 'Wc3SwitchToAngelScript', 'Wc3AsIncludes', 'Wc3AsApi',
}

local TRIGGER_CMDS = {
  'Wc3TriggerView', 'Wc3TriggerSearch', 'Wc3ExtractTriggers',
  'Wc3TakeCodeOut', 'Wc3CustomPiece', 'Wc3ConvertCustomText',
  'Wc3ShowJass', 'Wc3ShowLua', 'Wc3ShowAngelScript', 'Wc3Grep',
  'Wc3TriggerFunctions', 'Wc3TriggerTypes', 'Wc3Natives',
  'Wc3Ujapi', 'Wc3UjapiInstall', 'Wc3NewAngelScriptProject', 'Wc3SwitchToAngelScript',
  'Wc3AsIncludes', 'Wc3AsApi',
}

local MAP_CMDS = {
  'Wc3TestMap', 'Wc3TakeCodeOut', 'Wc3Wts', 'Wc3MapInfo',
  'Wc3MapFiles', 'Wc3MapToFolder', 'Wc3MapRestoreNames',
  'Wc3MapNewFile', 'Wc3MapRenameFile', 'Wc3MapDeleteFile',
  'Wc3MapImportFile', 'Wc3Units', 'Wc3Doodads', 'Wc3Regions',
  'Wc3Cameras', 'Wc3Sounds', 'Wc3Imports', 'Wc3MinimapIcons',
  'Wc3MapImage', 'Wc3MapDerive', 'Wc3IconSets', 'Wc3IconPreview',
  'Wc3MissingAssets', 'Wc3AssetAudit', 'Wc3Preflight',
  'Wc3ImageEdit', 'Wc3ImageConvert', 'Wc3ImageInfo', 'Wc3PreviewImage',
  'Wc3ImageGridCut', 'Wc3Grep',
}

local OBJ_CMDS = {
  'Wc3ObjectBrowser', 'Wc3ObjectInfo', 'Wc3ObjectEditor',
  'Wc3ObjectNew', 'Wc3ObjectStandards', 'Wc3ObjectDelete',
  'Wc3ObjectDuplicate', 'Wc3ObjectRename', 'Wc3ObjectCopy',
  'Wc3ObjectPaste', 'Wc3ObjectRefs', 'Wc3ObjectRenameRefs',
}

local WTS_CMDS = { 'Wc3Wts', 'Wc3Grep' }
local SCENARIO_CMDS = { 'Wc3GamePlay', 'Wc3Grep' }
local AI_CMDS = { 'Wc3AiEditor', 'Wc3AiCondition', 'Wc3AiScript', 'Wc3Grep' }
local SLK_CMDS = { 'Wc3SlkTable', 'Wc3Grep' }
local TXT2_CMDS = { 'Wc3Txt2Preview', 'Wc3Grep' }

local function is_context(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  local prefixes = {
    ['wc3view://'] = 'wc3view',
    ['wc3tree://'] = 'wc3tree',
    ['wc3ai://'] = 'wc3ai',
    ['wc3field://'] = 'wc3field',
    ['wc3slk://'] = 'wc3slk',
    ['wc3log://'] = 'wc3log',
    ['wc3state://'] = 'wc3state',
    ['wc3hub://'] = 'wc3hub',
    ['wc3settings://'] = 'wc3settings',
  }
  for p, k in pairs(prefixes) do
    if name:sub(1, #p) == p then return k end
  end
  return nil
end

--- The help lines for buffer `buf` (default current).
function M.lines(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local _, path = util.id_and_path(name)
  local ft = vim.bo[buf].filetype
  local ctx = is_context(buf)
  local manifest_path = path ~= '' and util.manifest_of(path) or nil
  if not manifest_path then manifest_path = util.manifest_of(vim.uv.cwd()) end
  local root = manifest_path and util.dirname(manifest_path) or nil

  local lines = { 'WC3 Help', '' }
  local what = name ~= '' and name or '(unnamed buffer)'
  if path ~= '' and path ~= name then what = path end
  lines[#lines + 1] = 'buffer:  ' .. what .. (ft ~= '' and ('  [' .. ft .. ']') or '')
  lines[#lines + 1] = 'project: ' .. (root or '(none)')
  if vim.b[buf].neowar_map_page then
    lines[#lines + 1] = 'context: map info page'
  end

  local cmds = {}
  local seen_cmd = {}
  local function add_cmds(list)
    for _, c in ipairs(list) do
      if not seen_cmd[c] then
        seen_cmd[c] = true
        cmds[#cmds + 1] = c
      end
    end
  end
  add_cmds(GENERIC_CMDS)
  if ctx == 'wc3view' then add_cmds(TRIGGER_CMDS)
  elseif ctx == 'wc3tree' then add_cmds(TRIGGER_CMDS)
  elseif ctx == 'wc3ai' then add_cmds(AI_CMDS)
  elseif ctx == 'wc3slk' then add_cmds(SLK_CMDS)
  elseif ctx == 'wc3field' then add_cmds(OBJ_CMDS)
  elseif ctx == 'wc3hub' then add_cmds(HUB_CMDS)
  elseif ctx == 'wc3settings' then add_cmds(SETTINGS_CMDS)
  elseif ctx == 'wc3log' or ctx == 'wc3state' then
    -- generic commands only
  end
  if not ctx then
    if CODE_FTS[ft] then add_cmds(CODE_CMDS)
    elseif ft == 'bni' then add_cmds(BNI_CMDS)
    elseif ft == 'trg' or ft == 'wtg' then add_cmds(TRIGGER_CMDS)
    elseif OBJECT_FTS[ft] then add_cmds(OBJ_CMDS)
    elseif ft == 'wts' then add_cmds(WTS_CMDS)
    elseif ft == 'wc3-scenario' then add_cmds(SCENARIO_CMDS)
    elseif ft == 'wai' then add_cmds(AI_CMDS)
    elseif ft == 'slk' then add_cmds(SLK_CMDS)
    elseif ft == 'txt2' then add_cmds(TXT2_CMDS)
    end
    if vim.b[buf].neowar_map_page or util.has_ext(path, 'w3x') or util.has_ext(path, 'w3m') then
      add_cmds(MAP_CMDS)
    end
  end

  -- Context key cheatsheet + any described buffer-local mappings.
  local keys = {}
  local function add_keys(list)
    for _, l in ipairs(list or {}) do keys[#keys + 1] = l end
  end
  if ctx and VIEW_KEYS[ctx] then add_keys(VIEW_KEYS[ctx]) end
  local lhs_seen = {}
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
    if type(m.desc) == 'string' and m.desc ~= '' and not lhs_seen[m.lhs] then
      lhs_seen[m.lhs] = true
      keys[#keys + 1] = ('  %-12s %s'):format(m.lhs, m.desc)
    end
  end
  if #keys > 0 then
    lines[#lines + 1] = ''
    for _, l in ipairs(keys) do lines[#lines + 1] = l end
  end

  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Commands for this buffer:'
  local registered = vim.api.nvim_get_commands({ builtin = false })
  for _, c in ipairs(cmds) do
    local info = registered[c]
    if info then
      local desc = type(info) == 'table' and tostring(info.desc or '') or ''
      lines[#lines + 1] = ('  :%-28s %s'):format(c, desc)
    end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'All commands with search: :Wc3Pick'
  lines[#lines + 1] = 'Problems: :Wc3Diagnostics   Text search: :Wc3Grep   Settings: :Wc3ProjectSettings'
  lines[#lines + 1] = 'q closes this help.'
  return lines
end

--- `:Wc3Help`: the current buffer's contextual command/key cheatsheet.
function M.open()
  util.float(M.lines(vim.api.nvim_get_current_buf()), {
    title = 'WC3: Help', enter = true, filetype = 'text',
  })
end

return M
