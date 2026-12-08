local M = {}

---@param opts? diffr.Config
function M.setup(opts) require('diffr.config').setup(opts) end

--- Open the review tab.
---@param spec? {mode:'uncommitted'|'branch', ref?:string}
function M.open(spec) return require('diffr.view').open(spec) end

function M.close()
  local view = require('diffr.view').current
  if view then view:close() end
end

function M.toggle()
  local view = require('diffr.view').current
  if view and view:valid() and vim.api.nvim_get_current_tabpage() == view.tab then
    view:close()
  else
    M.open()
  end
end

--- `:Diffr [uncommitted | <ref>]`
function M.command(args)
  local arg = vim.trim(args or '')
  if arg == '' or arg == 'uncommitted' then return M.open(arg == '' and nil or { mode = 'uncommitted' }) end
  if arg == 'close' then return M.close() end
  return M.open { mode = 'branch', ref = arg }
end

return M
