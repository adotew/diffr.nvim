-- Builds the review model: changed files, their hunks, excerpts and staging state.
local git = require 'diffr.git'

local M = {}

---@class diffr.Text
---@field lines string[]
---@field eol boolean  file ends with a newline
---@field crlf boolean

---@return diffr.Text
function M.split(text)
  if text == nil or text == '' then return { lines = {}, eol = true, crlf = false } end
  local eol = text:sub(-1) == '\n'
  if eol then text = text:sub(1, -2) end
  local lines = vim.split(text, '\n', { plain = true })
  local crlf = #lines > 0 and eol and text:sub(-1) == '\r'
  if crlf then
    for i, l in ipairs(lines) do
      lines[i] = l:gsub('\r$', '')
    end
  end
  return { lines = lines, eol = eol, crlf = crlf }
end

---@param t diffr.Text
function M.join(t)
  if #t.lines == 0 then return '' end
  local sep = t.crlf and '\r\n' or '\n'
  return table.concat(t.lines, sep) .. (t.eol and sep or '')
end

local function blob(lines)
  if #lines == 0 then return '' end
  return table.concat(lines, '\n') .. '\n'
end

--- Hunks normalised to { o0, oc, n0, nc }: lines o0+1..o0+oc replaced by n0+1..n0+nc.
function M.diff(a, b)
  if #a == 0 and #b == 0 then return {} end
  if #a == 0 then return { { o0 = 0, oc = 0, n0 = 0, nc = #b } } end
  if #b == 0 then return { { o0 = 0, oc = #a, n0 = 0, nc = 0 } } end
  local raw = vim.text.diff(blob(a), blob(b), { result_type = 'indices', algorithm = 'histogram', indent_heuristic = true })
  local hunks = {}
  for _, h in ipairs(raw) do
    table.insert(hunks, {
      o0 = h[2] == 0 and h[1] or h[1] - 1,
      oc = h[2],
      n0 = h[4] == 0 and h[3] or h[3] - 1,
      nc = h[4],
    })
  end
  return hunks
end

--- Do two line ranges (after-position + count) overlap? Empty ranges are points.
local function overlaps(a0, ac, b0, bc)
  if ac == 0 and bc == 0 then return a0 == b0 end
  if ac == 0 then return a0 >= b0 and a0 <= b0 + bc end
  if bc == 0 then return b0 >= a0 and b0 <= a0 + ac end
  return a0 < b0 + bc and b0 < a0 + ac
end
M.overlaps = overlaps

local function read_file(abs)
  local stat = vim.uv.fs_lstat(abs)
  if not stat then return nil end
  if stat.type == 'link' then return vim.uv.fs_readlink(abs) end
  if stat.type ~= 'file' then return nil, true end
  local fd = io.open(abs, 'rb')
  if not fd then return nil end
  local data = fd:read '*a'
  fd:close()
  return data
end
M.read_file = read_file

local function is_binary(s) return s ~= nil and s:sub(1, 8000):find('\0', 1, true) ~= nil end

--- Order files like a depth-first walk of their directory tree (dirs first, then files).
function M.tree(files)
  local root = { name = '', dirs = {}, files = {}, depth = -1 }
  for _, f in ipairs(files) do
    local node = root
    local parts = vim.split(f.path, '/', { plain = true })
    for i = 1, #parts - 1 do
      local name = parts[i]
      node.dirs[name] = node.dirs[name] or { name = name, dirs = {}, files = {}, depth = i - 1 }
      node = node.dirs[name]
    end
    table.insert(node.files, f)
  end
  local ordered, rows = {}, {}
  local function walk(node)
    local names = vim.tbl_keys(node.dirs)
    table.sort(names)
    for _, name in ipairs(names) do
      local d = node.dirs[name]
      table.insert(rows, { kind = 'dir', name = name, depth = d.depth })
      walk(d)
    end
    table.sort(node.files, function(a, b) return a.path < b.path end)
    for _, f in ipairs(node.files) do
      table.insert(ordered, f)
      table.insert(rows, { kind = 'file', file = f, depth = node.depth + 1 })
    end
  end
  walk(root)
  return ordered, rows
end

---@class diffr.Spec
---@field mode 'uncommitted'|'branch'
---@field ref? string

--- Load the full review state for a repository.
function M.load(root, spec)
  local has_head = git.rev(root, 'HEAD^{commit}') ~= nil
  local base
  if spec.mode == 'branch' then
    base = git.merge_base(root, spec.ref)
    if not base then error(('diffr: no merge-base between %s and HEAD'):format(spec.ref)) end
  else
    base = has_head and 'HEAD' or git.EMPTY_TREE
  end
  local uncommitted = spec.mode == 'uncommitted'

  local files = git.changes(root, base)
  local specs = {}
  for _, f in ipairs(files) do
    f.abs = root .. '/' .. f.path
    if f.old_path then
      table.insert(specs, base .. ':' .. f.old_path)
      f.old_spec = #specs
    end
    if uncommitted then
      table.insert(specs, ':' .. f.path)
      f.index_spec = #specs
    end
  end
  local blobs = git.cat_files(root, specs)
  local unstaged, staged = {}, {}
  if uncommitted then
    unstaged, staged = git.stage_state(root, has_head)
  end

  local totals = { added = 0, removed = 0 }
  for _, f in ipairs(files) do
    local old_raw = f.old_spec and blobs[f.old_spec] or nil
    local new_raw, is_dir = read_file(f.abs)
    f.new_raw = new_raw or ''
    f.binary = is_dir or is_binary(old_raw) or is_binary(new_raw)
    f.old = M.split(not f.binary and old_raw or nil)
    f.new = M.split(not f.binary and new_raw or nil)
    f.deleted = new_raw == nil and not is_dir
    f.hunks = f.binary and {} or M.diff(f.old.lines, f.new.lines)
    f.added, f.removed = 0, 0
    for _, h in ipairs(f.hunks) do
      f.added, f.removed = f.added + h.nc, f.removed + h.oc
    end
    totals.added, totals.removed = totals.added + f.added, totals.removed + f.removed

    if uncommitted then
      local index_raw = f.index_spec and blobs[f.index_spec] or nil
      f.index = index_raw and M.split(index_raw) or nil
      local u = unstaged[f.path] or f.status == '?'
      local s = staged[f.path] or (f.old_path and f.old_path ~= f.path and staged[f.old_path])
      f.stage = (s and u) and 'partial' or s and 'staged' or 'unstaged'
      M.hunk_states(f)
    end
  end

  local ordered, rows = M.tree(files)
  return {
    root = root,
    spec = spec,
    base = base,
    has_head = has_head,
    files = ordered,
    tree = rows,
    totals = totals,
  }
end

--- Classify each HEAD→worktree hunk as staged / unstaged / partial.
function M.hunk_states(f)
  f.hunk_state = {}
  if f.binary then return end
  if not f.index then
    -- Untracked (unstaged) or deletion already staged (staged).
    for i = 1, #f.hunks do
      f.hunk_state[i] = f.stage == 'staged' and 'staged' or 'unstaged'
    end
    return
  end
  f.iw = M.diff(f.index.lines, f.new.lines) -- index → worktree (unstaged parts)
  f.hi = M.diff(f.old.lines, f.index.lines) -- HEAD → index (staged parts)
  for i, h in ipairs(f.hunks) do
    local u, s = false, false
    for _, g in ipairs(f.iw) do
      if overlaps(h.n0, h.nc, g.n0, g.nc) then u = true end
    end
    for _, g in ipairs(f.hi) do
      if overlaps(h.o0, h.oc, g.o0, g.oc) then s = true end
    end
    f.hunk_state[i] = (u and s) and 'partial' or s and 'staged' or 'unstaged'
  end
end

--- Split hunks into excerpts with `ctx` lines of context. `extra` is a set of new-side
--- line numbers the user expanded.
function M.excerpts(f, ctx, extra)
  if #f.hunks == 0 then return {} end
  local units, o, n = {}, 0, 0
  local function equal_run(len, has_prev, has_next)
    for i = 1, len do
      local vis = (has_prev and i <= ctx) or (has_next and i > len - ctx) or extra[n + i] or false
      table.insert(units, { o + i - 1, 1, n + i - 1, 1, vis })
    end
    o, n = o + len, n + len
  end
  for k, h in ipairs(f.hunks) do
    equal_run(h.n0 - n, k > 1, true)
    table.insert(units, { h.o0, h.oc, h.n0, h.nc, true })
    o, n = h.o0 + h.oc, h.n0 + h.nc
  end
  equal_run(#f.new.lines - n, true, false)

  local out, cur, hidden = {}, nil, 0
  for _, u in ipairs(units) do
    if u[5] then
      if cur then
        cur.oc, cur.nc = cur.oc + u[2], cur.nc + u[4]
      else
        cur = { o0 = u[1], oc = u[2], n0 = u[3], nc = u[4], hidden_before = hidden }
        table.insert(out, cur)
      end
      hidden = 0
    else
      cur = nil
      hidden = hidden + 1
    end
  end
  out[#out].hidden_after = hidden
  return out
end

--- Map an old-side line to the closest new-side line.
function M.old_to_new(f, l)
  local delta = 0
  for _, h in ipairs(f.hunks) do
    if l <= h.o0 then break end
    if l <= h.o0 + h.oc then return math.max(1, h.n0 + math.min(l - h.o0, math.max(h.nc, 1))) end
    delta = (h.n0 + h.nc) - (h.o0 + h.oc)
  end
  return math.max(1, l + delta)
end

--- Index of the hunk covering line `l` on `side` ('old'|'new').
function M.hunk_at(f, side, l)
  for i, h in ipairs(f.hunks) do
    if side == 'old' then
      if h.oc > 0 and l > h.o0 and l <= h.o0 + h.oc then return i end
    else
      if h.nc > 0 and l > h.n0 and l <= h.n0 + h.nc then return i end
      if h.nc == 0 and (l == h.n0 or l == h.n0 + 1) then return i end
    end
  end
end

--- New index content after staging (or unstaging) the given HEAD→worktree hunks.
function M.index_after(f, hunk_ids, stage)
  local index = f.index or { lines = {}, eol = f.new.eol, crlf = f.new.crlf }
  local lines = vim.list_extend({}, index.lines)
  local edits = {}
  for _, id in ipairs(hunk_ids) do
    local h = f.hunks[id]
    for _, g in ipairs(stage and (f.iw or M.diff(lines, f.new.lines)) or f.hi or {}) do
      local hit = stage and overlaps(h.n0, h.nc, g.n0, g.nc) or (not stage and overlaps(h.o0, h.oc, g.o0, g.oc))
      if hit then edits[g] = true end
    end
  end
  local list = vim.tbl_keys(edits)
  -- staging edits are in index (old) coordinates of iw; unstaging in index (new) coordinates of hi.
  table.sort(list, function(a, b)
    if stage then return a.o0 > b.o0 end
    return a.n0 > b.n0
  end)
  for _, g in ipairs(list) do
    local at, count, src, from, n
    if stage then
      at, count, src, from, n = g.o0, g.oc, f.new.lines, g.n0, g.nc
    else
      at, count, src, from, n = g.n0, g.nc, f.old.lines, g.o0, g.oc
    end
    for _ = 1, count do
      table.remove(lines, at + 1)
    end
    for i = n, 1, -1 do
      table.insert(lines, at + 1, src[from + i])
    end
  end
  return M.join { lines = lines, eol = stage and f.new.eol or index.eol, crlf = index.crlf }
end

return M
