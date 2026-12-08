-- Thin synchronous wrapper around the git CLI.
local M = {}

M.EMPTY_TREE = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'

---@return boolean ok, string stdout, string stderr
function M.run(root, args, stdin)
  local cmd = { 'git', '-c', 'core.quotepath=false', '--no-optional-locks' }
  if root then vim.list_extend(cmd, { '-C', root }) end
  vim.list_extend(cmd, args)
  local res = vim.system(cmd, { stdin = stdin }):wait()
  return res.code == 0, res.stdout or '', res.stderr or ''
end

local function trim(s) return (s:gsub('%s+$', '')) end

function M.root(dir)
  local ok, out = M.run(nil, { '-C', dir or vim.fn.getcwd(), 'rev-parse', '--show-toplevel' })
  if not ok then return nil end
  return trim(out)
end

function M.rev(root, spec)
  local ok, out = M.run(root, { 'rev-parse', '--verify', '-q', spec })
  return ok and trim(out) or nil
end

function M.merge_base(root, ref)
  local ok, out = M.run(root, { 'merge-base', ref, 'HEAD' })
  return ok and trim(out) or nil
end

--- Branch refs worth offering as "Changes since <ref>".
function M.default_refs(root, configured)
  if configured then return { configured } end
  local refs = {}
  local ok, out = M.run(root, { 'symbolic-ref', '-q', '--short', 'refs/remotes/origin/HEAD' })
  local remote = ok and trim(out) or nil -- e.g. origin/main
  local branch = remote and remote:gsub('^origin/', '') or nil
  for _, name in ipairs { branch or 'main', 'master' } do
    if M.rev(root, 'refs/heads/' .. name) then
      table.insert(refs, name)
      break
    end
  end
  remote = remote or (M.rev(root, 'refs/remotes/origin/main') and 'origin/main') or (M.rev(root, 'refs/remotes/origin/master') and 'origin/master')
  if remote then table.insert(refs, remote) end
  return refs
end

local function split_z(s)
  local out = {}
  for tok in s:gmatch '([^%z]+)' do
    table.insert(out, tok)
  end
  return out
end

--- Files changed between `base` (a tree-ish) and the working tree, plus untracked files.
---@return {status:string, path:string, old_path:string}[]
function M.changes(root, base)
  local ok, out, err = M.run(root, { 'diff', '--name-status', '-z', '-M', base, '--' })
  if not ok then error('git diff failed: ' .. err) end
  local toks, files, i = split_z(out), {}, 1
  while i <= #toks do
    local status = toks[i]:sub(1, 1)
    if status == 'R' or status == 'C' then
      table.insert(files, { status = status, old_path = toks[i + 1], path = toks[i + 2] })
      i = i + 3
    else
      table.insert(files, { status = status, old_path = toks[i + 1], path = toks[i + 1] })
      i = i + 2
    end
  end
  local _, untracked = M.run(root, { 'ls-files', '--others', '--exclude-standard', '-z' })
  for _, path in ipairs(split_z(untracked)) do
    table.insert(files, { status = '?', path = path })
  end
  return files
end

--- Paths with unstaged (index→worktree) and staged (HEAD→index) changes.
function M.stage_state(root, has_head)
  local set = function(out)
    local s = {}
    for _, p in ipairs(split_z(out)) do
      s[p] = true
    end
    return s
  end
  local _, unstaged = M.run(root, { 'diff', '--name-only', '-z', '--' })
  local _, staged = M.run(root, { 'diff', '--cached', '--name-only', '-z', '--no-renames', has_head and 'HEAD' or M.EMPTY_TREE, '--' })
  return set(unstaged), set(staged)
end

--- Read many blobs at once. specs are rev-paths like "HEAD:src/a.rs" or ":src/a.rs" (index).
--- Returns a table indexed like specs; missing objects are nil.
function M.cat_files(root, specs)
  local results = {}
  if #specs == 0 then return results end
  local ok, out = M.run(root, { 'cat-file', '--batch' }, table.concat(specs, '\n') .. '\n')
  if not ok then return results end
  local pos = 1
  for i = 1, #specs do
    local nl = out:find('\n', pos, true)
    if not nl then break end
    local size = tonumber(out:sub(pos, nl - 1):match '^%x+ %a+ (%d+)$')
    if size then
      results[i] = out:sub(nl + 1, nl + size)
      pos = nl + size + 2
    else
      pos = nl + 1
    end
  end
  return results
end

function M.in_index(root, path)
  local _, out = M.run(root, { 'ls-files', '-s', '--', path })
  local mode = out:match '^(%d+) '
  return mode
end

--- Replace the index entry for `path` with `content`.
function M.write_index(root, path, content, mode)
  local ok, sha, err = M.run(root, { 'hash-object', '-w', '--stdin', '--path=' .. path }, content)
  if not ok then error(err) end
  ok, _, err = M.run(root, { 'update-index', '--add', '--cacheinfo', (mode or '100644') .. ',' .. trim(sha) .. ',' .. path })
  if not ok then error(err) end
end

function M.add(root, paths)
  local args = { 'add', '-A', '--' }
  vim.list_extend(args, paths)
  local ok, _, err = M.run(root, args)
  if not ok then error(err) end
end

function M.intent_to_add(root, path) M.run(root, { 'add', '-N', '--', path }) end

function M.unstage(root, paths, has_head)
  local args = has_head and { 'reset', '-q', '--' } or { 'rm', '--cached', '-q', '-r', '--' }
  vim.list_extend(args, paths)
  local ok, _, err = M.run(root, args)
  if not ok then error(err) end
end

return M
