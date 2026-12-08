if vim.g.loaded_diffr then return end
vim.g.loaded_diffr = true

if vim.fn.has 'nvim-0.12' == 0 then
  vim.notify('diffr.nvim requires Neovim 0.12+', vim.log.levels.ERROR)
  return
end

require('diffr.highlight').setup()
vim.api.nvim_create_autocmd('ColorScheme', {
  group = vim.api.nvim_create_augroup('diffr.highlight', { clear = true }),
  callback = function() require('diffr.highlight').setup() end,
})

vim.api.nvim_create_user_command('Diffr', function(o) require('diffr').command(o.args) end, {
  nargs = '?',
  desc = 'Review changes (uncommitted, or since <ref>)',
  complete = function(lead)
    local out = vim.system({ 'git', 'for-each-ref', '--format=%(refname:short)', 'refs/heads', 'refs/remotes', 'refs/tags' }, { text = true }):wait()
    local refs = vim.split(out.stdout or '', '\n', { trimempty = true })
    table.insert(refs, 1, 'uncommitted')
    table.insert(refs, 2, 'close')
    return vim.tbl_filter(function(r) return r:find(lead, 1, true) == 1 end, refs)
  end,
})
