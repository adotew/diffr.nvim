-- File tree of changed files, with +/- counts and stage state.
local api = vim.api
local cfg = require 'diffr.config'

local M = {}
local ns = api.nvim_create_namespace 'diffr.sidebar'

local status_hl = { ['?'] = 'DiffrAdded', A = 'DiffrAdded', D = 'DiffrRemoved', R = 'DiffrModified', C = 'DiffrModified' }

function M.render(view)
  local buf = view.bufs.files
  if not api.nvim_buf_is_valid(buf) or not view.state then return end
  local icons = cfg.options.icons
  local uncommitted = view.state.spec.mode == 'uncommitted'
  local lines, decos = {}, {}
  view.sidebar_rows = {}
  for _, row in ipairs(view.state.tree) do
    local indent = string.rep('  ', row.depth)
    local text, d
    if row.kind == 'dir' then
      text = ('%s%s %s'):format(indent, icons.folder, row.name)
      d = { hl = 'DiffrSidebarDir', from = #indent }
    else
      local f = row.file
      local icon, icon_hl = require('diffr.view').file_icon(f.path)
      local name = vim.fs.basename(f.path)
      local prefix = indent .. (icon and icon .. ' ' or '')
      text = prefix .. name
      local right = {
        { '+' .. f.added, 'DiffrAdded' },
        { ' −' .. f.removed, 'DiffrRemoved' },
      }
      if uncommitted then
        local st = f.stage
        table.insert(right, { ' ' .. icons[st] .. ' ', st == 'staged' and 'DiffrStaged' or st == 'partial' and 'DiffrPartial' or 'DiffrUnstaged' })
      else
        table.insert(right, { ' ', 'Normal' })
      end
      d = {
        icon = icon and { #indent, #indent + #icon, icon_hl },
        hl = status_hl[f.status] or (f.deleted and 'DiffrRemoved') or nil,
        from = #prefix,
        right = right,
        strike = f.deleted,
      }
    end
    table.insert(lines, text)
    decos[#lines] = d
    view.sidebar_rows[#lines] = row
  end
  if #lines == 0 then lines = { '  No changes' } end

  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for i, d in pairs(decos) do
    if d.icon then api.nvim_buf_set_extmark(buf, ns, i - 1, d.icon[1], { end_col = d.icon[2], hl_group = d.icon[3] }) end
    if d.hl then api.nvim_buf_set_extmark(buf, ns, i - 1, d.from, { end_col = #lines[i], hl_group = d.hl }) end
    if d.strike then api.nvim_buf_set_extmark(buf, ns, i - 1, d.from, { end_col = #lines[i], hl_group = '@markup.strikethrough' }) end
    if d.right then api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { virt_text = d.right, virt_text_pos = 'right_align' }) end
  end
  if view.wins.files and api.nvim_win_is_valid(view.wins.files) then view:update_winbars() end
end

--- Keep the sidebar cursor on the file under the cursor in a diff pane.
function M.follow(view, side)
  local win = view.wins.files
  if not win or not api.nvim_win_is_valid(win) or not view.sidebar_rows then return end
  local row = api.nvim_win_get_cursor(view.wins[side])[1]
  local info = view:row_info(side, row)
  if not info or not info.file then return end
  for r, srow in pairs(view.sidebar_rows) do
    if srow.file == info.file then
      if api.nvim_win_get_cursor(win)[1] ~= r then api.nvim_win_set_cursor(win, { r, 0 }) end
      return
    end
  end
end

function M.keymaps(view)
  local buf = view.bufs.files
  local function file()
    local row = view.sidebar_rows and view.sidebar_rows[api.nvim_win_get_cursor(0)[1]]
    return row and row.file
  end
  local function map(lhs, fn, desc)
    if lhs then vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true, desc = 'Diffr: ' .. desc }) end
  end
  local k = cfg.options.keymaps
  map('<CR>', function()
    local f = file()
    if f then view:goto_file(f) end
  end, 'Jump to file')
  map(k.toggle_stage_hunk, function()
    local f = file()
    if f then view:stage_file(f) end
  end, 'Stage/unstage file')
  map(k.stage_file, function()
    local f = file()
    if f then view:stage_file(f, true) end
  end, 'Stage file')
  map(k.unstage_file, function()
    local f = file()
    if f then view:stage_file(f, false) end
  end, 'Unstage file')
end

return M
