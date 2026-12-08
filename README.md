# diffr.nvim

A Zed-style multi-file review view for Neovim. All changed files are stacked in one
scrolling side-by-side diff, each change shown with some unchanged lines around it.
Both panes are real Neovim buffers, and you can edit the right one: `:w` writes
your edits back to the real files.

Requires Neovim 0.12 or newer. No plugin dependencies. `cc` opens lazygit (in a
snacks.nvim float if snacks is installed). File icons come from mini.icons or nvim-web-devicons if either
is installed.

## Usage

```
:Diffr              " uncommitted changes (working tree vs HEAD, untracked included)
:Diffr main         " changes since the branch split off main (merge-base…working tree)
:Diffr close
```

## How it works

- Each pane is one generated buffer holding the changed regions of every file.
  A real **header line** per file and a **separator line** between regions keep
  the panes aligned. Neovim's own diff mode does the line alignment, padding lines
  (`╱`), word-level highlights, `]c`/`[c`, scrolling and cursor sync.
- Treesitter parses the **whole** file on each side, so every region is coloured
  correctly. Edited text is re-parsed shortly after you stop typing.
- A custom left-hand column shows the **real file line numbers** and a change bar.
  Staged hunks get a dimmed bar, partly staged hunks a yellow one.
- Diagnostics from files that are open in a buffer show up in the view.

## Editing

The right pane uses `buftype=acwrite`. Nothing autosaves. On `:w`, each edited
region is spliced back into its file:

- If the file is open in a buffer, the edit goes into that buffer, which is then
  saved. Undo history, LSP and format-on-save keep working.
- If that buffer has its own unsaved changes, or the file changed on disk since the
  view was built, **nothing** is written and you get an error.
- Deleting a header or separator line makes saves refuse until you undo it (or
  press `R` to discard your edits).

## Keys

| Key | Action |
|---|---|
| `]c` / `[c` | next / previous hunk |
| `]f` / `[f` | next / previous file |
| `s` | stage/unstage the hunk under the cursor (works on a visual selection). On a header line: the whole file |
| `S` / `U` | stage / unstage the file |
| `X` | revert hunk (asks to confirm) |
| `[e` / `]e` | reveal more unchanged lines above / below |
| `za` | collapse / expand file |
| `<CR>` | header: collapse · separator: reveal the hidden lines · code: open the real file |
| `<Tab>` | switch between the old and new panes |
| `gs` | toggle the file tree |
| `gm` | switch comparison (you can also click the tabs at the top) |
| `cc` | lazygit (view refreshes when it exits) |
| `R` | refresh (discards unsaved edits after asking) |
| `q` | close |

Staging and revert are only available in *Uncommitted Changes*, and only while the
view has no unsaved edits.

The view refreshes by itself when a repo file is saved, when Neovim regains focus,
and when you come back to its tab.

## Setup (lazy.nvim)

```lua
{
  dir = '~/projects/diffr.nvim',
  cmd = 'Diffr',
  keys = { { '<leader>gv', function() require('diffr').toggle() end, desc = 'Diff view' } },
  opts = {
    context = 5,              -- unchanged lines shown around each hunk
    expand_step = 5,          -- lines revealed per [e / ]e
    collapse_threshold = 1000,-- bigger files start collapsed
    default_ref = nil,        -- auto: main/master + origin's default branch
    sidebar = { width = 34, open = true },
    commit = nil,             -- function(root) to replace lazygit on `cc`
    keymaps = { --[[ any key can be remapped or set to false ]] },
  },
}
```

Highlight groups are all named `Diffr*`. They're computed from the colorscheme's
`Added` / `Removed` / `Changed` / `Normal` colours and recomputed on `ColorScheme`.
