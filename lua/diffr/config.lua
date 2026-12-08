local M = {}

---@class diffr.Config
M.defaults = {
  -- Unchanged lines shown around each hunk.
  context = 5,
  -- Lines revealed per [e / ]e press.
  expand_step = 5,
  -- Files with more changed lines than this start collapsed.
  collapse_threshold = 1000,
  -- Ref for "Changes since <ref>". nil = auto-detect (main/master and origin's default branch).
  default_ref = nil,
  sidebar = { width = 34, open = true },
  -- What `cc` does. nil = open lazygit (snacks.nvim float if installed). Or function(root).
  commit = nil,
  icons = {
    expanded = '▼',
    collapsed = '▶',
    staged = '󰄲',
    unstaged = '󰄱',
    partial = '󰡖',
    bar = '▎', -- left edge of the tinted box, one cell before the code
    folder = '',
  },
  -- Buffer-local maps in the diff panes. Set any to false to disable.
  keymaps = {
    next_hunk = ']c',
    prev_hunk = '[c',
    next_file = ']f',
    prev_file = '[f',
    toggle_stage_hunk = 's', -- also works on a visual selection
    stage_file = 'S',
    unstage_file = 'U',
    revert_hunk = 'X',
    expand_up = '[e',
    expand_down = ']e',
    toggle_file = 'za',
    open = '<CR>', -- header: collapse, separator: expand, code: open the real file
    switch_pane = '<Tab>',
    toggle_sidebar = 'gs',
    switch_mode = 'gm',
    commit = 'cc',
    refresh = 'R',
    close = 'q',
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts) M.options = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), opts or {}) end

return M
