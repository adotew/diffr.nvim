-- Highlight groups (derived from the colorscheme) and off-buffer treesitter highlighting.
local M = {}

local function get(name) return vim.api.nvim_get_hl(0, { name = name, link = false }) end

local function pick(attr, names, fallback)
  for _, name in ipairs(names) do
    local v = get(name)[attr]
    if v then return v end
  end
  return fallback
end

local function blend(fg, bg, alpha)
  local function ch(c, shift) return bit.band(bit.rshift(c, shift), 0xff) end
  local out = 0
  for _, shift in ipairs { 16, 8, 0 } do
    local v = math.floor(ch(fg, shift) * alpha + ch(bg, shift) * (1 - alpha) + 0.5)
    out = out + bit.lshift(v, shift)
  end
  return out
end

function M.setup()
  local bg = pick('bg', { 'Normal' }, 0x1a1b26)
  local fg = pick('fg', { 'Normal' }, 0xc0caf5)
  local green = pick('fg', { 'Added', 'diffAdded', 'GitSignsAdd' }, 0x9ece6a)
  local red = pick('fg', { 'Removed', 'diffRemoved', 'GitSignsDelete' }, 0xf7768e)
  local yellow = pick('fg', { 'Changed', 'diffChanged', 'GitSignsChange' }, 0xe0af68)
  local dim = pick('fg', { 'LineNr', 'Comment' }, 0x3b4261)
  local comment = pick('fg', { 'Comment' }, 0x565f89)

  local header_bg = blend(fg, bg, 0.17)
  local groups = {
    DiffrAdd = { bg = blend(green, bg, 0.12) },
    DiffrDelete = { bg = blend(red, bg, 0.12) },
    DiffrTextAdd = { bg = blend(green, bg, 0.32) },
    DiffrTextDelete = { bg = blend(red, bg, 0.32) },
    DiffrFiller = { fg = blend(dim, bg, 0.55), bg = blend(fg, bg, 0.015) },
    -- Bars sit on the tinted box (bg = line tint) so the box starts at the bar.
    DiffrBarAdd = { fg = green, bg = blend(green, bg, 0.12) },
    DiffrBarDelete = { fg = red, bg = blend(red, bg, 0.12) },
    DiffrBarStagedAdd = { fg = blend(green, bg, 0.4), bg = blend(green, bg, 0.12) },
    DiffrBarStagedDelete = { fg = blend(red, bg, 0.4), bg = blend(red, bg, 0.12) },
    DiffrBarPartialAdd = { fg = yellow, bg = blend(green, bg, 0.12) },
    DiffrBarPartialDelete = { fg = yellow, bg = blend(red, bg, 0.12) },
    DiffrLineNr = { fg = dim },
    DiffrLineNrChanged = { fg = fg },
    DiffrHeader = { bg = header_bg },
    DiffrHeaderEdge = { fg = header_bg, bg = bg },
    DiffrHeaderName = { fg = fg, bg = header_bg, bold = true },
    DiffrHeaderPath = { fg = blend(fg, bg, 0.6), bg = header_bg },
    DiffrHeaderIcon = { fg = blend(fg, bg, 0.6), bg = header_bg },
    DiffrSeparator = { fg = blend(fg, bg, 0.5), bg = blend(fg, bg, 0.06), italic = true },
    DiffrAdded = { fg = green },
    DiffrRemoved = { fg = red },
    DiffrModified = { fg = yellow },
    DiffrStaged = { fg = green },
    DiffrPartial = { fg = yellow },
    DiffrUnstaged = { fg = comment },
    DiffrTab = { fg = comment },
    DiffrTabActive = { fg = fg, bold = true, underline = true, sp = blend(fg, bg, 0.6) },
    DiffrMuted = { fg = comment },
    DiffrSidebarDir = { fg = comment },
  }
  for name, spec in pairs(groups) do
    vim.api.nvim_set_hl(0, name, spec)
  end
end

M.winhl = {
  old = 'DiffAdd:DiffrDelete,DiffChange:DiffrDelete,DiffText:DiffrTextDelete,DiffTextAdd:DiffrTextDelete,DiffDelete:DiffrFiller',
  new = 'DiffAdd:DiffrAdd,DiffChange:DiffrAdd,DiffText:DiffrTextAdd,DiffTextAdd:DiffrTextAdd,DiffDelete:DiffrFiller',
}

---------------------------------------------------------------------------
-- Treesitter: parse a whole file (so context is correct) but only collect
-- captures for the requested line ranges. Result: line (1-based) → spans.
---------------------------------------------------------------------------

local lang_cache = {}

function M.lang_for(path, lines)
  local ft = vim.filetype.match { filename = path, contents = lines }
  if not ft then return nil end
  if lang_cache[ft] ~= nil then return lang_cache[ft] or nil end
  local lang = vim.treesitter.language.get_lang(ft) or ft
  local ok, res = pcall(vim.treesitter.language.add, lang)
  local query = ok and res and vim.treesitter.query.get(lang, 'highlights')
  lang_cache[ft] = query and lang or false
  return lang_cache[ft] or nil
end

---@param ranges {[1]:integer,[2]:integer}[] 1-based inclusive line ranges
---@return table<integer, {[1]:integer,[2]:integer,[3]:string,[4]:integer}[]>
function M.captures(lang, lines, ranges)
  local out = {}
  if not lang or #lines == 0 or #ranges == 0 then return out end
  local src = table.concat(lines, '\n')
  local ok, parser = pcall(vim.treesitter.get_string_parser, src, lang)
  if not ok or not parser then return out end
  local ranges0 = {}
  for _, r in ipairs(ranges) do
    table.insert(ranges0, { r[1] - 1, 0, r[2], 0 })
  end
  pcall(function() parser:parse(ranges0) end)

  parser:for_each_tree(function(tree, ltree)
    local query = vim.treesitter.query.get(ltree:lang(), 'highlights')
    if not query then return end
    local root = tree:root()
    local tlang = ltree:lang()
    for _, r in ipairs(ranges) do
      for id, node, metadata in query:iter_captures(root, src, r[1] - 1, r[2]) do
        local name = query.captures[id]
        if name:sub(1, 1) ~= '_' and name ~= 'spell' and name ~= 'nospell' and name ~= 'conceal' then
          local hl = '@' .. name .. '.' .. tlang
          local prio = tonumber(metadata.priority or (metadata[id] and metadata[id].priority)) or 100
          local sr, sc, er, ec = node:range()
          for row = math.max(sr, r[1] - 1), math.min(er, r[2] - 1) do
            local line = lines[row + 1] or ''
            local s = row == sr and sc or 0
            local e = row == er and ec or #line
            if e > s then
              out[row + 1] = out[row + 1] or {}
              table.insert(out[row + 1], { s, e, hl, prio })
            end
          end
        end
      end
    end
  end)
  return out
end

return M
