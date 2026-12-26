-- Public `User` events for the UI and external integrations
-- (`:h neowar-events`):
--   NeowarFile            the server pushed a decoded File message
--   NeowarStatus          the server's busy steps changed
--   NeowarBuildDone       a `:Wc3Build` finished (or was stopped)
--   NeowarTestStarted     Test Map built and its game terminal opened
--   NeowarTestDone        Test Map preparation failed or the game ended
--   NeowarSettingsChanged a project settings file was written
--   NeowarUiRefresh       ask open views to refresh (any source)
--
-- `emit` never throws into its caller (events fire from server/file
-- callbacks, where an error would abort the triggering command).

local M = {}

M.FILE = 'NeowarFile'
M.STATUS = 'NeowarStatus'
M.BUILD_DONE = 'NeowarBuildDone'
M.TEST_STARTED = 'NeowarTestStarted'
M.TEST_DONE = 'NeowarTestDone'
M.SETTINGS_CHANGED = 'NeowarSettingsChanged'
M.REFRESH = 'NeowarUiRefresh'

M.ALL = {
  M.FILE, M.STATUS, M.BUILD_DONE, M.TEST_STARTED, M.TEST_DONE,
  M.SETTINGS_CHANGED, M.REFRESH,
}

--- Fire `name` with `data` as `ev.data` on the `User` event.
function M.emit(name, data)
  return pcall(vim.api.nvim_exec_autocmds, 'User', {
    pattern = name,
    data = data or {},
  })
end

--- Run `fn(data)` on `User` `name`; returns the autocmd id.
function M.on(name, fn)
  return vim.api.nvim_create_autocmd('User', {
    pattern = name,
    callback = function(ev)
      fn(ev.data or {})
    end,
  })
end

return M
