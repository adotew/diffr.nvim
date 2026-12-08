-- The review tab: two synthetic buffers in native diff mode, holding every changed region
-- of every file, separated by real header/separator lines that anchor the alignment.
local api = vim.api
local cfg = require 'diffr.config'
local git = require 'diffr.git'
local model = require 'diffr.model'
local hl = require 'diffr.highlight'

local M = {}

local ns_struct = api.nvim_create_namespace 'diffr.struct'
local ns_deco = api.nvim_create_namespace 'diffr.deco'
local ns_ts = api.nvim_create_namespace 'diffr.ts'
local ns_diag = api.nvim_create_namespace 'diffr.diagnostics'
local ns_cursor = api.nvim_create_namespace 'diffr.cursorline'

---@type table<integer, diffr.View>
local by_buf = {}

---@class diffr.View
local View = {}
View.__index = View

local function notify(msg, level) vim.notify('diffr: ' .. msg, level or vim.log.levels.INFO) end

local function slice(t, from, to)
  local out = {}
  for i = from, to do
    out[#out + 1] = t[i]
  end
  return out
end

local function realpath(p) return vim.uv.fs_realpath(p) or p end

--- A loaded buffer showing `abs`, if any.
local function find_buf(abs)
  local target = realpath(abs)
  for _, b in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(b)
    if name ~= '' and api.nvim_buf_is_loaded(b) and (name == abs or realpath(name) == target) then return b end
  end
end

local function set_win_opts(win, opts)
  for k, v in pairs(opts) do
    api.nvim_set_option_value(k, v, { win = win, scope = 'local' })
  end
end

local function file_icon(path)
  if _G.MiniIcons then
    local ok, icon, group = pcall(_G.MiniIcons.get, 'file', path)
    if ok then return icon, group end
  end
  local ok, dev = pcall(require, 'nvim-web-devicons')
  if ok then return dev.get_icon(vim.fs.basename(path), nil, { default = true }) end
end
M.file_icon = file_icon

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

---@type diffr.View?
M.current = nil

function M.open(spec)
  local view = M.current
  if view and view:valid() then
    api.nvim_set_current_tabpage(view.tab)
    if spec then
      view:set_spec(spec)
    else
      view:refresh()
    end
    return view
  end
  local name = api.nvim_buf_get_name(0)
  local dir = name ~= '' and vim.fn.isdirectory(vim.fs.dirname(name)) == 1 and vim.fs.dirname(name) or vim.fn.getcwd()
  local root = git.root(dir) or git.root(vim.fn.getcwd())
  if not root then return notify('not inside a git repository', vim.log.levels.ERROR) end

  view = setmetatable({
    root = root,
    spec = spec or { mode = 'uncommitted' },
    refs = git.default_refs(root, cfg.options.default_ref),
    collapsed = {},
    extra = {},
    ts = {},
  }, View)
  M.current = view
  view:create_layout()
  view:refresh { force = true, initial = true }
  return view
end

function View:valid() return self.tab and api.nvim_tabpage_is_valid(self.tab) and api.nvim_buf_is_valid(self.bufs.new) end

function View:create_layout()
  -- The review lives in its own tabpage; don't let that pop up the tabline.
  self.saved_showtabline = vim.o.showtabline
  vim.o.showtabline = 0
  vim.cmd 'tabnew'
  self.tab = api.nvim_get_current_tabpage()
  local placeholder = api.nvim_get_current_buf()
  local bufs = {}
  for _, key in ipairs { 'old', 'new', 'files' } do
    local b = api.nvim_create_buf(false, true)
    vim.bo[b].swapfile = false
    vim.bo[b].bufhidden = key == 'files' and 'hide' or 'wipe'
    pcall(api.nvim_buf_set_name, b, ('diffr://%s/%s'):format(key, self.root))
    by_buf[b] = self
    bufs[key] = b
  end
  vim.bo[bufs.new].buftype = 'acwrite'
  vim.bo[bufs.old].modifiable = false
  self.bufs = bufs

  local w_old = api.nvim_get_current_win()
  api.nvim_win_set_buf(w_old, bufs.old)
  if placeholder ~= bufs.old and api.nvim_buf_is_valid(placeholder) then pcall(api.nvim_buf_delete, placeholder, { force = true }) end
  local w_new = api.nvim_open_win(bufs.new, false, { split = 'right', win = w_old })
  self.wins = { old = w_old, new = w_new }
  if cfg.options.sidebar.open then self:open_sidebar() end
  self:equalize()

  for _, side in ipairs { 'old', 'new' } do
    local win = self.wins[side]
    api.nvim_win_call(win, function() vim.cmd 'diffthis' end)
    set_win_opts(win, {
      number = false,
      relativenumber = false,
      signcolumn = 'no',
      foldcolumn = '0',
      foldenable = false,
      wrap = false,
      list = false,
      spell = false,
      cursorline = false, -- drawn by View:draw_cursorline()
      statuscolumn = "%!v:lua.require'diffr.view'.statuscolumn()",
      fillchars = 'diff:╱,eob: ',
      winhighlight = hl.winhl[side],
    })
  end

  self:setup_keymaps()
  self:setup_autocmds()
  api.nvim_set_current_win(w_new)
end

function View:equalize()
  local side = self.wins.files and api.nvim_win_is_valid(self.wins.files) and cfg.options.sidebar.width + 1 or 0
  api.nvim_win_set_width(self.wins.old, math.floor((vim.o.columns - side) / 2))
end

function View:open_sidebar()
  if self.wins.files and api.nvim_win_is_valid(self.wins.files) then return end
  local win = api.nvim_open_win(self.bufs.files, false, { split = 'left', win = self.wins.old, width = cfg.options.sidebar.width })
  set_win_opts(win, {
    diff = false,
    scrollbind = false,
    cursorbind = false,
    foldenable = false,
    winhighlight = '',
    number = false,
    relativenumber = false,
    signcolumn = 'no',
    foldcolumn = '0',
    statuscolumn = '',
    wrap = false,
    list = false,
    spell = false,
    cursorline = true,
    winfixwidth = true,
    fillchars = 'eob: ',
  })
  self.wins.files = win
  if self.state then require('diffr.sidebar').render(self) end
end

function View:toggle_sidebar()
  local win = self.wins.files
  if win and api.nvim_win_is_valid(win) then
    api.nvim_win_close(win, true)
    self.wins.files = nil
  else
    self:open_sidebar()
  end
  self:equalize()
end

function View:close()
  if not self:valid() then return self:destroy() end
  if vim.bo[self.bufs.new].modified then
    if vim.fn.confirm('diffr: discard unsaved edits?', '&Discard\n&Cancel', 2) ~= 1 then return end
    vim.bo[self.bufs.new].modified = false
  end
  if #api.nvim_list_tabpages() == 1 then vim.cmd 'tabnew' end
  api.nvim_set_current_tabpage(self.tab)
  vim.cmd 'tabclose'
  self:destroy()
end

function View:destroy()
  if self.destroyed then return end
  self.destroyed = true
  if self.saved_showtabline and vim.o.showtabline == 0 then vim.o.showtabline = self.saved_showtabline end
  pcall(api.nvim_del_augroup_by_id, self.augroup)
  for _, b in pairs(self.bufs or {}) do
    by_buf[b] = nil
    if api.nvim_buf_is_valid(b) then pcall(api.nvim_buf_delete, b, { force = true }) end
  end
  if self.ts_timer then self.ts_timer:close() end
  if M.current == self then M.current = nil end
end

---------------------------------------------------------------------------
-- Loading & rendering
---------------------------------------------------------------------------

function View:is_collapsed(f)
  local c = self.collapsed[f.path]
  if c ~= nil then return c end
  return f.added + f.removed > cfg.options.collapse_threshold
end

function View:set_spec(spec)
  if vim.bo[self.bufs.new].modified then return notify('save (:w) or discard (R) your edits before switching', vim.log.levels.WARN) end
  self.spec = spec
  self:refresh { force = true }
end

---@param opts? {force?:boolean, initial?:boolean, reload?:boolean}
function View:refresh(opts)
  opts = opts or {}
  if not self:valid() then return end
  if vim.bo[self.bufs.new].modified and not opts.force then return end
  local anchor = not opts.initial and self:anchor() or nil
  if opts.reload ~= false then
    local ok, state = pcall(model.load, self.root, self.spec)
    if not ok then return notify(tostring(state), vim.log.levels.ERROR) end
    self.state = state
    self:compute_ts()
  end
  self:render()
  if anchor then self:restore(anchor) end
  self:draw_cursorline()
  require('diffr.sidebar').render(self)
  self:update_winbars()
  self:mirror_diagnostics()
end

--- Re-render from the current state (after expand / collapse) without asking git again.
function View:rerender()
  if vim.bo[self.bufs.new].modified then return notify('save (:w) or discard (R) your edits first', vim.log.levels.WARN) end
  self:refresh { reload = false }
end

local function header_text(f)
  local name = vim.fs.basename(f.path)
  local dir = vim.fs.dirname(f.path)
  local text = name
  if dir ~= '.' then text = text .. '  ' .. dir .. '/' end
  if f.old_path and f.old_path ~= f.path then text = text .. '  ← ' .. f.old_path end
  return text, #name
end

local function set_lines(buf, lines, modifiable)
  vim.bo[buf].modifiable = true
  local ul = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = ul
  vim.bo[buf].modifiable = modifiable
  vim.bo[buf].modified = false
end

function View:render()
  local o = cfg.options
  local old_lines, new_lines, lmap = {}, {}, {}
  local structs = {}
  local maxl = 0

  local function push_struct(s, text)
    table.insert(old_lines, text)
    table.insert(new_lines, text)
    s.text, s.old_row, s.new_row = text, #old_lines, #new_lines
    lmap[#old_lines] = { kind = s.kind, file = s.file, excerpt = s.excerpt }
    table.insert(structs, s)
  end

  for _, f in ipairs(self.state.files) do
    maxl = math.max(maxl, #f.old.lines, #f.new.lines)
    local collapsed = self:is_collapsed(f)
    f.collapsed = collapsed
    f.excerpts = (collapsed or f.binary) and {} or model.excerpts(f, o.context, self.extra[f.path] or {})
    local text, name_len = header_text(f)
    -- A header is a 3-row block: half-block edges above and below make it a
    -- two-row band with half a row of air on either side.
    -- `excerpt` = excerpt the row refers to; `body` = excerpt whose lines follow it.
    local first = f.excerpts[1]
    push_struct({ kind = 'edge_top', file = f, excerpt = first }, ' ')
    push_struct({ kind = 'header', file = f, excerpt = first, name_len = name_len }, text)
    push_struct({ kind = 'edge_bottom', file = f, excerpt = first, body = first }, ' ')
    for k, ex in ipairs(f.excerpts) do
      if k > 1 then
        local n = ex.hidden_before
        push_struct({ kind = 'sep', file = f, excerpt = ex, body = ex }, ('  ⋯ %d unchanged line%s'):format(n, n == 1 and '' or 's'))
      end
      for i = 1, ex.oc do
        table.insert(old_lines, f.old.lines[ex.o0 + i])
        lmap[#old_lines] = { kind = 'line', file = f, excerpt = ex, lnum = ex.o0 + i }
      end
      for i = 1, ex.nc do
        table.insert(new_lines, f.new.lines[ex.n0 + i])
      end
    end
  end
  if #structs == 0 then
    old_lines = { '  No changes' }
    new_lines = { '  No changes' }
  end

  self.numw = math.max(3, #tostring(maxl))
  self.lmap = lmap
  self.structs = structs
  self.rmap = nil

  set_lines(self.bufs.old, old_lines, false)
  set_lines(self.bufs.new, new_lines, #structs > 0)

  local new = self.bufs.new
  api.nvim_buf_clear_namespace(new, ns_struct, 0, -1)
  self.struct_by_id = {}
  for _, s in ipairs(structs) do
    local id = api.nvim_buf_set_extmark(new, ns_struct, s.new_row - 1, 0, {
      end_row = s.new_row - 1,
      end_col = #s.text,
      invalidate = true,
    })
    self.struct_by_id[id] = s
  end
  self:decorate()
  for _, w in pairs { self.wins.old, self.wins.new } do
    if api.nvim_win_is_valid(w) then api.nvim_win_call(w, function() vim.cmd 'silent! diffupdate' end) end
  end
end

--- Half-block strip that extends the header band into the row above / below.
function M.edge(kind, width) return string.rep(kind == 'edge_top' and '▄' or '▀', width) end

function View:decorate()
  local icons = cfg.options.icons
  local uncommitted = self.state.spec.mode == 'uncommitted'
  for _, side in ipairs { 'old', 'new' } do
    local buf = self.bufs[side]
    api.nvim_buf_clear_namespace(buf, ns_deco, 0, -1)
    for _, s in ipairs(self.structs) do
      local row = (side == 'old' and s.old_row or s.new_row) - 1
      local f = s.file
      if s.kind == 'header' then
        local prefix = { { ' ' .. (f.collapsed and icons.collapsed or icons.expanded) .. ' ', 'DiffrHeaderIcon' } }
        if uncommitted then
          local st = f.stage
          table.insert(prefix, { icons[st] .. ' ', st == 'staged' and 'DiffrStaged' or st == 'partial' and 'DiffrPartial' or 'DiffrUnstaged' })
        end
        local icon, icon_hl = file_icon(f.path)
        if icon then table.insert(prefix, { icon .. ' ', { 'DiffrHeader', icon_hl } }) end

        local note
        if f.binary then
          note = 'binary'
        elseif f.deleted then
          note = 'deleted'
        elseif f.status == '?' or f.status == 'A' then
          note = 'new file'
        elseif #f.hunks == 0 then
          note = 'no content changes'
        end
        local right = {}
        if note then table.insert(right, { note .. '  ', 'DiffrHeaderPath' }) end
        if side == 'new' then
          table.insert(right, { '+' .. f.added, { 'DiffrHeader', 'DiffrAdded' } })
          table.insert(right, { ' −' .. f.removed .. ' ', { 'DiffrHeader', 'DiffrRemoved' } })
        end
        api.nvim_buf_set_extmark(buf, ns_deco, row, 0, {
          virt_text = prefix,
          virt_text_pos = 'inline',
          line_hl_group = 'DiffrHeader',
          priority = 200,
          right_gravity = false,
        })
        api.nvim_buf_set_extmark(buf, ns_deco, row, 0, { end_col = s.name_len, hl_group = 'DiffrHeaderName', priority = 200 })
        api.nvim_buf_set_extmark(buf, ns_deco, row, s.name_len, { end_col = #s.text, hl_group = 'DiffrHeaderPath', priority = 200 })
        if #right > 0 then api.nvim_buf_set_extmark(buf, ns_deco, row, 0, { virt_text = right, virt_text_pos = 'right_align', priority = 200 }) end
      elseif s.kind == 'edge_top' or s.kind == 'edge_bottom' then
        -- Drawn per window by the decoration provider (needs the window width).
      else
        api.nvim_buf_set_extmark(buf, ns_deco, row, 0, { end_col = #s.text, hl_group = 'DiffrSeparator', line_hl_group = 'DiffrSeparator', priority = 200 })
      end
    end
  end
end

--- Row → info for the editable side, derived from the structural extmarks so it stays
--- correct while the user inserts and deletes lines.
function View:right_map()
  local buf = self.bufs.new
  local tick = api.nvim_buf_get_changedtick(buf)
  if self.rmap and self.rmap_tick == tick then return self.rmap end
  local marks = api.nvim_buf_get_extmarks(buf, ns_struct, 0, -1, { details = true })
  local n = api.nvim_buf_line_count(buf)
  local map = { rows = {}, spans = {}, file_rows = {}, broken = false, orphans = false }
  local valid = {}
  for _, m in ipairs(marks) do
    if m[4].invalid then
      map.broken = true
    elseif self.struct_by_id[m[1]] then
      table.insert(valid, m)
    end
  end
  if #valid ~= #self.structs then map.broken = true end
  local first = valid[1] and valid[1][2] or n
  for r = 1, first do
    map.rows[r] = { kind = 'orphan' }
    if #self.structs > 0 then map.orphans = true end
  end
  local delta, cur_file = 0, nil
  for i, m in ipairs(valid) do
    local s = self.struct_by_id[m[1]]
    local a = m[2]
    local b = valid[i + 1] and valid[i + 1][2] or n
    if s.file ~= cur_file then
      cur_file, delta = s.file, 0
      map.file_rows[s.file] = {}
    end
    map.rows[a + 1] = { kind = s.kind, file = s.file, excerpt = s.excerpt }
    local ex = s.body
    local len = b - a - 1
    if ex then
      map.spans[ex] = { a + 2, b, delta }
      for r = a + 2, b do
        local lnum = ex.n0 + delta + (r - a - 1)
        map.rows[r] = { kind = 'line', file = s.file, excerpt = ex, lnum = lnum }
        map.file_rows[s.file][lnum] = r
      end
      delta = delta + len - ex.nc
    else
      for r = a + 2, b do
        map.rows[r] = { kind = 'orphan', file = s.file }
        map.orphans = true
      end
    end
  end
  self.rmap, self.rmap_tick = map, tick
  return map
end

function View:row_info(side, row)
  if side == 'old' then return self.lmap and self.lmap[row] end
  return self:right_map().rows[row]
end

--- The file's new content with the (possibly edited) excerpts spliced in.
---@return string[] lines, boolean changed, {[1]:integer,[2]:integer}[] ranges
function View:spliced(f, map)
  local lines, changed, ranges = vim.list_extend({}, f.new.lines), false, {}
  local buf = self.bufs.new
  for k = #f.excerpts, 1, -1 do
    local ex = f.excerpts[k]
    local span = map.spans[ex]
    if span then
      local cur = span[2] >= span[1] and api.nvim_buf_get_lines(buf, span[1] - 1, span[2], false) or {}
      local orig = slice(f.new.lines, ex.n0 + 1, ex.n0 + ex.nc)
      if not vim.deep_equal(cur, orig) then
        changed = true
        for _ = 1, ex.nc do
          table.remove(lines, ex.n0 + 1)
        end
        for i = #cur, 1, -1 do
          table.insert(lines, ex.n0 + 1, cur[i])
        end
      end
      if #cur > 0 then table.insert(ranges, 1, { ex.n0 + span[3] + 1, ex.n0 + span[3] + #cur }) end
    end
  end
  return lines, changed, ranges
end

---------------------------------------------------------------------------
-- Treesitter highlighting via a decoration provider
---------------------------------------------------------------------------

function View:compute_ts()
  self.ts = {}
  local ctx = cfg.options.context
  for _, f in ipairs(self.state.files) do
    if not f.binary then
      local lang = hl.lang_for(f.path, f.new.lines[1] and f.new.lines or f.old.lines)
      f.lang = lang
      if lang then
        -- Highlight generously around hunks so expanding context stays coloured.
        local function ranges(side)
          local out, total = {}, side == 'old' and #f.old.lines or #f.new.lines
          for _, h in ipairs(f.hunks) do
            local s0 = side == 'old' and h.o0 or h.n0
            local c = side == 'old' and h.oc or h.nc
            local from, to = math.max(1, s0 - ctx - 50), math.min(total, s0 + c + ctx + 50)
            if to >= from then table.insert(out, { from, to }) end
          end
          return out
        end
        self.ts[f] = {
          old = hl.captures(lang, f.old.lines, ranges 'old'),
          new = hl.captures(lang, f.new.lines, ranges 'new'),
        }
      end
    end
  end
end

--- Re-highlight files whose excerpts were edited in the review buffer.
function View:update_edited_ts()
  if not self:valid() or not self.state then return end
  local map = self:right_map()
  for _, f in ipairs(self.state.files) do
    if f.lang and f.excerpts and #f.excerpts > 0 then
      local lines, changed, ranges = self:spliced(f, map)
      if changed or f.ts_edited then
        f.ts_edited = changed
        self.ts[f].new = hl.captures(f.lang, lines, ranges)
      end
    end
  end
  api.nvim__redraw { buf = self.bufs.new, valid = false }
end

api.nvim_set_decoration_provider(ns_ts, {
  on_win = function(_, _, buf)
    local view = by_buf[buf]
    return view ~= nil and buf ~= view.bufs.files and view.state ~= nil
  end,
  on_line = function(_, win, buf, row)
    local view = by_buf[buf]
    local side = buf == view.bufs.old and 'old' or 'new'
    local info = view:row_info(side, row + 1)
    if not info then return end
    if info.kind == 'edge_top' or info.kind == 'edge_bottom' then
      -- Window-anchored (immune to horizontal scroll) and exactly as wide as the window.
      api.nvim_buf_set_extmark(buf, ns_ts, row, 0, {
        virt_text = { { M.edge(info.kind, api.nvim_win_get_width(win)), 'DiffrHeaderEdge' } },
        virt_text_win_col = 0,
        priority = 200,
        ephemeral = true,
      })
      return
    end
    if info.kind ~= 'line' then return end
    local spans = view.ts[info.file] and view.ts[info.file][side][info.lnum]
    if not spans then return end
    local len = #(api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or '')
    for _, s in ipairs(spans) do
      if s[1] < len then
        api.nvim_buf_set_extmark(buf, ns_ts, row, s[1], {
          end_col = math.min(s[2], len),
          hl_group = s[3],
          priority = s[4],
          ephemeral = true,
        })
      end
    end
  end,
})

---------------------------------------------------------------------------
-- Status column: change bar + real file line numbers
---------------------------------------------------------------------------

function M.statuscolumn()
  local win = vim.g.statusline_winid
  local buf = api.nvim_win_get_buf(win)
  local view = by_buf[buf]
  if not view or not view.state then return '' end
  local side = buf == view.bufs.old and 'old' or 'new'
  local pad = string.rep(' ', view.numw + 4)
  if vim.v.virtnum ~= 0 then return '%#DiffrFiller#' .. pad end
  local lnum = vim.v.lnum
  local info = view:row_info(side, lnum)
  if not info then return pad end
  if info.kind == 'header' then return '%#DiffrHeader#' .. pad end
  if info.kind == 'edge_top' or info.kind == 'edge_bottom' then return '%#DiffrHeaderEdge#' .. M.edge(info.kind, #pad) end
  if info.kind == 'sep' then return '%#DiffrSeparator#' .. pad end
  if info.kind ~= 'line' then return pad end

  local changed = api.nvim_win_call(win, function() return vim.fn.diff_hlID(lnum, 1) end) ~= 0
  -- Last two gutter cells: the bar on the left edge of the tinted box, then one
  -- tinted cell of padding before the code.
  local bar = '  '
  local num_hl = 'DiffrLineNr'
  if changed then
    num_hl = 'DiffrLineNrChanged'
    local kind = side == 'old' and 'Delete' or 'Add'
    local group = 'DiffrBar' .. kind
    local f = info.file
    if f.hunk_state and not vim.bo[view.bufs.new].modified then
      local st = f.hunk_state[model.hunk_at(f, side, info.lnum) or 0]
      if st == 'staged' then
        group = 'DiffrBarStaged' .. kind
      elseif st == 'partial' then
        group = 'DiffrBarPartial' .. kind
      end
    end
    bar = '%#' .. group .. '#' .. cfg.options.icons.bar .. ' '
  end
  if lnum == api.nvim_win_get_cursor(win)[1] then num_hl = 'CursorLineNr' end
  return ('%%#%s# %' .. view.numw .. 'd %s'):format(num_hl, info.lnum, bar)
end

--- Native 'cursorline' turns into an underline on diff-highlighted lines, so the
--- panes draw their own cursor line instead (in both panes, as they're cursorbound).
function View:draw_cursorline()
  for _, side in ipairs { 'old', 'new' } do
    local buf, win = self.bufs[side], self.wins[side]
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, ns_cursor, 0, -1)
      if win and api.nvim_win_is_valid(win) then
        local row = api.nvim_win_get_cursor(win)[1] - 1
        local info = self.state and self:row_info(side, row + 1)
        if not info or info.kind == 'line' or info.kind == 'orphan' then
          api.nvim_buf_set_extmark(buf, ns_cursor, row, 0, { line_hl_group = 'CursorLine', priority = 10 })
        end
      end
    end
  end
end

---------------------------------------------------------------------------
-- Cursor anchoring across refreshes
---------------------------------------------------------------------------

function View:pane()
  local win = api.nvim_get_current_win()
  if win == self.wins.old then return 'old', win end
  if win == self.wins.new then return 'new', win end
end

function View:anchor()
  local side, win = self:pane()
  side, win = side or 'new', win or self.wins.new
  if not api.nvim_win_is_valid(win) or not self.state then return end
  local row = api.nvim_win_get_cursor(win)[1]
  local info = self:row_info(side, row)
  if not info or not info.file then return end
  local winline = api.nvim_win_call(win, vim.fn.winline)
  return { side = side, path = info.file.path, kind = info.kind, lnum = info.lnum, winline = winline }
end

function View:restore(a)
  local win = self.wins[a.side]
  if not win or not api.nvim_win_is_valid(win) then return end
  local rows = a.side == 'old' and self.lmap or self:right_map().rows
  local header, best
  for r, info in pairs(rows) do
    if info.file and info.file.path == a.path then
      if info.kind == 'header' then header = r end
      if a.lnum and info.kind == 'line' and info.lnum then
        if not best or math.abs(info.lnum - a.lnum) < math.abs(rows[best].lnum - a.lnum) then best = r end
      end
    end
  end
  local row = (a.kind == 'line' and best) or header or best
  if not row then return end
  api.nvim_win_set_cursor(win, { row, 0 })
  api.nvim_win_call(win, function() vim.fn.winrestview { topline = math.max(1, row - a.winline + 1) } end)
end

---------------------------------------------------------------------------
-- Writing edits back to the real files
---------------------------------------------------------------------------

--- Check that `f` can be overwritten. Returns buffer (if loaded) or an error.
function View:check_writable(f)
  if f.binary then return nil, 'binary file' end
  local disk = model.read_file(f.abs) or ''
  if disk ~= f.new_raw then return nil, 'changed on disk since the view was built (press R)' end
  local b = find_buf(f.abs)
  if b then
    if vim.bo[b].modified then return nil, 'has unsaved changes in another buffer' end
    if not vim.deep_equal(api.nvim_buf_get_lines(b, 0, -1, false), f.new.lines) then return nil, 'its buffer is out of sync with disk' end
  end
  return b or false
end

--- Write `lines` as the new content of `f` (through its buffer when loaded).
function View:write_file(f, lines, b)
  self.writing = true
  local ok, err = pcall(function()
    if b then
      local cur = api.nvim_buf_get_lines(b, 0, -1, false)
      local hunks = model.diff(cur, lines)
      for i = #hunks, 1, -1 do
        local h = hunks[i]
        api.nvim_buf_set_lines(b, h.o0, h.o0 + h.oc, false, slice(lines, h.n0 + 1, h.n0 + h.nc))
      end
      api.nvim_buf_call(b, function() vim.cmd 'silent write' end)
    else
      vim.fn.mkdir(vim.fs.dirname(f.abs), 'p')
      local out = {}
      for i, l in ipairs(lines) do
        out[i] = f.new.crlf and l .. '\r' or l
      end
      local eol = f.new.eol or (#f.new.lines == 0 and f.old.eol)
      if eol and #out > 0 then table.insert(out, '') end
      if vim.fn.writefile(out, f.abs, 'b') ~= 0 then error('could not write ' .. f.abs) end
    end
  end)
  self.writing = false
  return ok, err
end

function View:write()
  local map = self:right_map()
  if map.broken then return notify('a file header or separator line was deleted. Undo it (u), or press R to discard your edits', vim.log.levels.ERROR) end
  local todo, errors = {}, {}
  for _, f in ipairs(self.state.files) do
    local lines, changed = self:spliced(f, map)
    if changed then
      if f.deleted then
        table.insert(errors, f.path .. ': file is deleted in the working tree')
      else
        local b, err = self:check_writable(f)
        if b == nil then
          table.insert(errors, f.path .. ': ' .. err)
        else
          table.insert(todo, { f = f, lines = lines, buf = b or nil })
        end
      end
    end
  end
  if #errors > 0 then return notify('nothing written:\n' .. table.concat(errors, '\n'), vim.log.levels.ERROR) end
  if map.orphans then notify('lines outside any file region were ignored', vim.log.levels.WARN) end
  for _, t in ipairs(todo) do
    local ok, err = self:write_file(t.f, t.lines, t.buf)
    if not ok then notify(t.f.path .. ': ' .. tostring(err), vim.log.levels.ERROR) end
  end
  vim.bo[self.bufs.new].modified = false
  if #todo > 0 then notify(('wrote %d file%s'):format(#todo, #todo == 1 and '' or 's')) end
  self:refresh { force = true }
end

---------------------------------------------------------------------------
-- Diagnostics mirrored from the real buffers
---------------------------------------------------------------------------

function View:mirror_diagnostics()
  if not self:valid() or not self.state then return end
  local map = self:right_map()
  local out = {}
  for _, f in ipairs(self.state.files) do
    local b = map.file_rows[f] and find_buf(f.abs)
    if b and b ~= self.bufs.new then
      for _, d in ipairs(vim.diagnostic.get(b)) do
        local row = map.file_rows[f][d.lnum + 1]
        if row then
          table.insert(out, {
            lnum = row - 1,
            col = d.col,
            end_lnum = row - 1,
            end_col = d.end_lnum == d.lnum and d.end_col or nil,
            severity = d.severity,
            message = d.message,
            source = d.source,
            code = d.code,
          })
        end
      end
    end
  end
  vim.diagnostic.set(ns_diag, self.bufs.new, out)
end

---------------------------------------------------------------------------
-- Winbars
---------------------------------------------------------------------------

function View:modes()
  local list = { { mode = 'uncommitted', label = 'Uncommitted Changes' } }
  for _, ref in ipairs(self.refs) do
    table.insert(list, { mode = 'branch', ref = ref, label = 'Changes since ' .. ref })
  end
  local s = self.spec
  local found = false
  for _, m in ipairs(list) do
    if m.mode == s.mode and m.ref == s.ref then found = true end
  end
  if not found then table.insert(list, { mode = s.mode, ref = s.ref, label = 'Changes since ' .. s.ref }) end
  return list
end

function M.click_mode(idx)
  local view = M.current
  if not view then return end
  local m = view:modes()[idx]
  if m then view:set_spec { mode = m.mode, ref = m.ref } end
end

function View:update_winbars()
  local esc = function(s) return (s:gsub('%%', '%%%%')) end
  local tabs = {}
  for i, m in ipairs(self:modes()) do
    local active = m.mode == self.spec.mode and m.ref == self.spec.ref
    table.insert(tabs, ('%%%d@v:lua.DiffrClickMode@%%#%s# %s %%X'):format(i, active and 'DiffrTabActive' or 'DiffrTab', esc(m.label)))
  end
  local t = self.state.totals
  api.nvim_set_option_value('winbar', table.concat(tabs, '%#DiffrMuted#│'), { win = self.wins.old, scope = 'local' })
  api.nvim_set_option_value(
    'winbar',
    ('%%#DiffrModified#%%m%%=%%#DiffrAdded#+%d %%#DiffrRemoved#−%d '):format(t.added, t.removed),
    { win = self.wins.new, scope = 'local' }
  )
  local files = self.wins.files
  if files and api.nvim_win_is_valid(files) then
    api.nvim_set_option_value('winbar', ('%%#DiffrTabActive# Changes%%#DiffrMuted# (%d)'):format(#self.state.files), { win = files, scope = 'local' })
  end
end

-- Winbar click handlers must be globally reachable.
function _G.DiffrClickMode(minwid)
  vim.schedule(function() M.click_mode(minwid) end)
end

---------------------------------------------------------------------------
-- Autocmds
---------------------------------------------------------------------------

function View:setup_autocmds()
  local group = api.nvim_create_augroup('diffr.view', { clear = true })
  self.augroup = group
  local au = function(ev, opts)
    opts.group = group
    api.nvim_create_autocmd(ev, opts)
  end
  local function here() return api.nvim_get_current_tabpage() == self.tab end

  au('BufWriteCmd', { buffer = self.bufs.new, callback = function() self:write() end })
  au('BufWritePost', {
    callback = function(ev)
      if self.writing or by_buf[ev.buf] then return end
      local name = realpath(api.nvim_buf_get_name(ev.buf))
      if name:sub(1, #self.root + 1) ~= self.root .. '/' then return end
      if here() then
        vim.schedule(function() self:refresh() end)
      else
        self.stale = true
      end
    end,
  })
  au({ 'FocusGained', 'TabEnter' }, {
    callback = function()
      if here() then vim.schedule(function() self:refresh() end) end
    end,
  })
  au('TermClose', {
    callback = function()
      -- lazygit (or any terminal) exiting may have staged / committed.
      vim.schedule(function()
        if here() then self:refresh() end
      end)
    end,
  })
  au('TabClosed', {
    callback = function()
      if not api.nvim_tabpage_is_valid(self.tab) then self:destroy() end
    end,
  })
  au('DiagnosticChanged', {
    callback = function(ev)
      if by_buf[ev.buf] then return end
      vim.schedule(function() self:mirror_diagnostics() end)
    end,
  })
  for _, side in ipairs { 'old', 'new' } do
    au({ 'CursorMoved', 'CursorMovedI' }, {
      buffer = self.bufs[side],
      callback = function()
        self:draw_cursorline()
        require('diffr.sidebar').follow(self, side)
      end,
    })
  end

  -- Debounced re-highlight + diagnostics remap while editing.
  self.ts_timer = vim.uv.new_timer()
  api.nvim_buf_attach(self.bufs.new, false, {
    on_lines = function()
      if self.destroyed then return true end
      self.ts_timer:stop()
      self.ts_timer:start(
        150,
        0,
        vim.schedule_wrap(function()
          if self.destroyed then return end
          self:update_edited_ts()
          self:mirror_diagnostics()
        end)
      )
    end,
  })
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

function View:cursor_info()
  local side, win = self:pane()
  if not side then return end
  local row = api.nvim_win_get_cursor(win)[1]
  return self:row_info(side, row), side, row, win
end

function M.is_header(kind) return kind == 'header' or kind == 'edge_top' or kind == 'edge_bottom' end

--- Scroll so the header at `row` is at the top with its top edge still visible.
function M.top_with_edge(win, row)
  api.nvim_win_call(win, function() vim.fn.winrestview { topline = math.max(1, row - 1) } end)
end

function View:jump_file(dir)
  local side, win = self:pane()
  if not side then return end
  local row = api.nvim_win_get_cursor(win)[1]
  local n = api.nvim_buf_line_count(self.bufs[side])
  local r = row + dir
  while r >= 1 and r <= n do
    local info = self:row_info(side, r)
    if info and info.kind == 'header' then
      api.nvim_win_set_cursor(win, { r, 0 })
      M.top_with_edge(win, r)
      return
    end
    r = r + dir
  end
end

--- Put the cursor on the header of `f` in the new pane.
function View:goto_file(f)
  local map = self:right_map()
  for r, info in pairs(map.rows) do
    if info.kind == 'header' and info.file == f then
      api.nvim_set_current_win(self.wins.new)
      api.nvim_win_set_cursor(self.wins.new, { r, 0 })
      M.top_with_edge(self.wins.new, r)
      return
    end
  end
end

function View:can_git()
  if self.state.spec.mode ~= 'uncommitted' then
    notify('staging is only available in Uncommitted Changes', vim.log.levels.WARN)
    return false
  end
  if vim.bo[self.bufs.new].modified then
    notify('save (:w) or discard (R) your edits first', vim.log.levels.WARN)
    return false
  end
  return true
end

local function paths(f)
  local p = { f.path }
  if f.old_path and f.old_path ~= f.path then table.insert(p, f.old_path) end
  return p
end

function View:git_action(fn)
  local ok, err = pcall(fn)
  if not ok then notify(tostring(err), vim.log.levels.ERROR) end
  self:refresh()
end

function View:stage_file(f, stage)
  if not self:can_git() then return end
  if stage == nil then stage = f.stage ~= 'staged' end
  local root, has_head = self.state.root, self.state.has_head
  self:git_action(function()
    if stage then
      git.add(root, paths(f))
    elseif f.status ~= '?' then
      git.unstage(root, paths(f), has_head)
    end
  end)
end

--- Stage or unstage hunks. `sel` maps file → list of hunk ids.
function View:stage_hunks(sel)
  if not self:can_git() then return end
  local root, has_head = self.state.root, self.state.has_head
  self:git_action(function()
    for f, ids in pairs(sel) do
      local all_staged = true
      for _, id in ipairs(ids) do
        if f.hunk_state[id] ~= 'staged' then all_staged = false end
      end
      local stage = not all_staged
      if f.binary or f.deleted or (#ids == #f.hunks and stage) then
        if stage then
          git.add(root, paths(f))
        else
          git.unstage(root, paths(f), has_head)
        end
      elseif stage then
        if not f.index then
          git.intent_to_add(root, f.path)
          f.index = { lines = {}, eol = f.new.eol, crlf = false }
          f.iw = nil
        end
        git.write_index(root, f.path, model.index_after(f, ids, true), git.in_index(root, f.path))
      elseif f.status == 'A' or f.status == '?' or not f.old_path then
        git.unstage(root, paths(f), has_head)
      else
        git.write_index(root, f.path, model.index_after(f, ids, false), git.in_index(root, f.path))
      end
    end
  end)
end

function View:hunks_in_rows(side, r1, r2)
  local sel, seen = {}, {}
  for r = math.min(r1, r2), math.max(r1, r2) do
    local info = self:row_info(side, r)
    if info and info.kind == 'line' then
      local id = model.hunk_at(info.file, side, info.lnum)
      local key = id and tostring(info.file) .. id
      if id and not seen[key] then
        seen[key] = true
        sel[info.file] = sel[info.file] or {}
        table.insert(sel[info.file], id)
      end
    end
  end
  return sel
end

function View:toggle_stage(visual)
  local side, win = self:pane()
  if not side then return end
  local r1, r2
  if visual then
    r1, r2 = vim.fn.line 'v', vim.fn.line '.'
    api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
  else
    r1 = api.nvim_win_get_cursor(win)[1]
    r2 = r1
    local info = self:row_info(side, r1)
    if info and M.is_header(info.kind) then return self:stage_file(info.file) end
  end
  local sel = self:hunks_in_rows(side, r1, r2)
  if next(sel) == nil then return notify 'no hunk under cursor' end
  self:stage_hunks(sel)
end

function View:revert_hunk()
  if not self:can_git() then return end
  local info, side = self:cursor_info()
  if not info or info.kind ~= 'line' then return notify 'no hunk under cursor' end
  local f = info.file
  local id = model.hunk_at(f, side, info.lnum)
  if not id then return notify 'no hunk under cursor' end
  local h = f.hunks[id]
  local whole_new_file = #f.old.lines == 0 and h.nc == #f.new.lines
  local prompt = whole_new_file and ('Delete %s?'):format(f.path) or ('Revert this hunk in %s?'):format(f.path)
  if vim.fn.confirm(prompt, '&Yes\n&No', 2) ~= 1 then return end
  self:git_action(function()
    if whole_new_file then
      local b = find_buf(f.abs)
      if b and vim.bo[b].modified then error(f.path .. ' has unsaved changes') end
      os.remove(f.abs)
      if b then pcall(api.nvim_buf_delete, b, { force = true }) end
      return
    end
    local b, err = f.deleted and false or self:check_writable(f)
    if b == nil then error(f.path .. ': ' .. err) end
    local lines = vim.list_extend({}, f.new.lines)
    for _ = 1, h.nc do
      table.remove(lines, h.n0 + 1)
    end
    for i = h.oc, 1, -1 do
      table.insert(lines, h.n0 + 1, f.old.lines[h.o0 + i])
    end
    local ok, werr = self:write_file(f, lines, b or nil)
    if not ok then error(werr) end
  end)
end

function View:expand(dir)
  local info = self:cursor_info()
  if not info or not info.file then return end
  local f, ex = info.file, info.excerpt
  if not ex then return end
  local step = cfg.options.expand_step
  local extra = self.extra[f.path] or {}
  self.extra[f.path] = extra
  local from, to
  if dir < 0 then
    from, to = math.max(1, ex.n0 - step + 1), ex.n0
  else
    from, to = ex.n0 + ex.nc + 1, math.min(#f.new.lines, ex.n0 + ex.nc + step)
  end
  if to < from then return end
  for l = from, to do
    extra[l] = true
  end
  self:rerender()
end

function View:open_under_cursor()
  local info, side = self:cursor_info()
  if not info or not info.file then return end
  local f = info.file
  if M.is_header(info.kind) then
    self.collapsed[f.path] = not f.collapsed
    return self:rerender()
  end
  if info.kind == 'sep' then
    local ex = info.excerpt
    local extra = self.extra[f.path] or {}
    self.extra[f.path] = extra
    for l = ex.n0 - ex.hidden_before + 1, ex.n0 do
      extra[l] = true
    end
    return self:rerender()
  end
  if info.kind ~= 'line' then return end
  if f.deleted then return notify(f.path .. ' is deleted in the working tree') end
  local lnum = side == 'old' and model.old_to_new(f, info.lnum) or info.lnum
  if side == 'new' and vim.bo[self.bufs.new].modified then lnum = lnum - (self:right_map().spans[info.excerpt] or { 0, 0, 0 })[3] end
  -- Jump to the most recent other tabpage, or a new one.
  local target
  local prev = vim.fn.tabpagenr '#'
  local tabs = api.nvim_list_tabpages()
  if prev > 0 and tabs[prev] ~= self.tab then target = tabs[prev] end
  if not target then
    for _, t in ipairs(tabs) do
      if t ~= self.tab then
        target = t
        break
      end
    end
  end
  if target then
    api.nvim_set_current_tabpage(target)
    vim.cmd.edit(vim.fn.fnameescape(f.abs))
  else
    vim.cmd.tabedit(vim.fn.fnameescape(f.abs))
  end
  pcall(api.nvim_win_set_cursor, 0, { lnum, 0 })
  vim.cmd 'normal! zz'
end

function View:toggle_file()
  local info = self:cursor_info()
  if not info or not info.file then return end
  self.collapsed[info.file.path] = not info.file.collapsed
  self:rerender()
  for r, i in pairs(self:right_map().rows) do
    if i.kind == 'header' and i.file.path == info.file.path then
      local side, win = self:pane()
      if side == 'old' then
        for lr, li in pairs(self.lmap) do
          if li.kind == 'header' and li.file.path == info.file.path then r = lr end
        end
      end
      api.nvim_win_set_cursor(win, { r, 0 })
      return
    end
  end
end

function View:switch_mode()
  local items = self:modes()
  table.insert(items, { custom = true, label = 'Changes since…' })
  vim.ui.select(items, {
    prompt = 'Diffr',
    format_item = function(m) return m.label end,
  }, function(choice)
    if not choice then return end
    if choice.custom then
      vim.ui.input({ prompt = 'Compare against ref: ' }, function(ref)
        if ref and ref ~= '' then self:set_spec { mode = 'branch', ref = ref } end
      end)
    else
      self:set_spec { mode = choice.mode, ref = choice.ref }
    end
  end)
end

--- Hand off to lazygit (snacks.nvim's float if available, else a terminal tab).
--- The view refreshes when lazygit exits (TermClose).
function View:commit()
  local custom = cfg.options.commit
  if type(custom) == 'function' then return custom(self.root) end
  if vim.fn.executable 'lazygit' == 0 then return notify('lazygit is not installed', vim.log.levels.WARN) end
  local ok, snacks = pcall(require, 'snacks')
  if ok and snacks.lazygit then return snacks.lazygit { cwd = self.root } end
  vim.cmd 'tabnew'
  vim.fn.jobstart({ 'lazygit' }, { cwd = self.root, term = true })
  vim.cmd 'startinsert'
end

function View:force_refresh()
  if vim.bo[self.bufs.new].modified and vim.fn.confirm('diffr: discard unsaved edits?', '&Discard\n&Cancel', 2) ~= 1 then return end
  self:refresh { force = true }
end

function View:switch_pane()
  local side = self:pane()
  api.nvim_set_current_win(side == 'old' and self.wins.new or self.wins.old)
end

function View:setup_keymaps()
  local k = cfg.options.keymaps
  local function map(mode, lhs, fn, desc, bufs)
    if not lhs then return end
    for _, b in ipairs(bufs or { self.bufs.old, self.bufs.new }) do
      vim.keymap.set(mode, lhs, fn, { buffer = b, nowait = true, silent = true, desc = 'Diffr: ' .. desc })
    end
  end
  map('n', k.next_hunk, function() vim.cmd 'normal! ]c' end, 'Next hunk')
  map('n', k.prev_hunk, function() vim.cmd 'normal! [c' end, 'Previous hunk')
  map('n', k.next_file, function() self:jump_file(1) end, 'Next file')
  map('n', k.prev_file, function() self:jump_file(-1) end, 'Previous file')
  map('n', k.toggle_stage_hunk, function() self:toggle_stage(false) end, 'Stage/unstage hunk')
  map('x', k.toggle_stage_hunk, function() self:toggle_stage(true) end, 'Stage/unstage hunks')
  map('n', k.stage_file, function()
    local i = self:cursor_info()
    if i and i.file then self:stage_file(i.file, true) end
  end, 'Stage file')
  map('n', k.unstage_file, function()
    local i = self:cursor_info()
    if i and i.file then self:stage_file(i.file, false) end
  end, 'Unstage file')
  map('n', k.revert_hunk, function() self:revert_hunk() end, 'Revert hunk')
  map('n', k.expand_up, function() self:expand(-1) end, 'Expand context up')
  map('n', k.expand_down, function() self:expand(1) end, 'Expand context down')
  map('n', k.toggle_file, function() self:toggle_file() end, 'Collapse/expand file')
  map('n', k.open, function() self:open_under_cursor() end, 'Open / expand / collapse')
  map('n', k.switch_pane, function() self:switch_pane() end, 'Switch pane')
  local all = { self.bufs.old, self.bufs.new, self.bufs.files }
  map('n', k.toggle_sidebar, function() self:toggle_sidebar() end, 'Toggle file tree', all)
  map('n', k.switch_mode, function() self:switch_mode() end, 'Switch comparison', all)
  map('n', k.commit, function() self:commit() end, 'Commit (lazygit)', all)
  map('n', k.refresh, function() self:force_refresh() end, 'Refresh', all)
  map('n', k.close, function() self:close() end, 'Close', all)
  require('diffr.sidebar').keymaps(self)
end

M.View = View
return M
