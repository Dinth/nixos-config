{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;

  # Language servers for neovim's built-in LSP client, in the shape
  # vim.lsp.config() takes. Referenced by store path, so each one listed is
  # installed on every host this applies to: nix, shell and YAML everywhere
  # (what gets edited over SSH on the server), the rest only where Kate
  # already pulls the very same packages in (modules/apps/kate), so they
  # cost nothing extra there.
  lspServers =
    {
      nil_ls = {
        cmd = ["${pkgs.nil}/bin/nil"];
        filetypes = ["nix"];
        root_markers = ["flake.nix" ".git"];
        # alejandra, as in Kate and the flake's `nix fmt`.
        settings.nil.formatting.command = ["${lib.getExe pkgs.alejandra}" "-q" "-"];
      };
      bashls = {
        cmd = ["${pkgs.bash-language-server}/bin/bash-language-server" "start"];
        filetypes = ["sh" "bash"];
      };
      yamlls = {
        cmd = ["${pkgs.yaml-language-server}/bin/yaml-language-server" "--stdio"];
        filetypes = ["yaml"];
      };
    }
    // lib.optionalAttrs (config.kde.enable or false) {
      jsonls = {
        cmd = ["${pkgs.vscode-json-languageserver}/bin/vscode-json-languageserver" "--stdio"];
        filetypes = ["json" "jsonc"];
      };
      pylsp = {
        cmd = ["${pkgs.python3.withPackages (ps: [ps.python-lsp-server ps.python-lsp-ruff])}/bin/pylsp" "--check-parent-process"];
        filetypes = ["python"];
        root_markers = ["pyproject.toml" "setup.py" ".git"];
        settings.pylsp.plugins = {
          ruff.enabled = true;
          pycodestyle.enabled = false;
        };
      };
      lemminx = {
        cmd = ["${pkgs.lemminx}/bin/lemminx"];
        filetypes = ["xml" "xsd" "xsl" "svg"];
      };
      intelephense = {
        cmd = ["${pkgs.intelephense}/bin/intelephense" "--stdio"];
        filetypes = ["php"];
        root_markers = ["composer.json" ".git"];
      };
    };
in {
  config = mkIf cfg.enable {
    # Make neovim available system-wide (root, etc.)
    environment.systemPackages = [pkgs.neovim];

    # root gets the same editor as the user. doas keeps EDITOR=nvim and points
    # HOME at /root (modules/system/security.nix), and root's mc opens files
    # in $EDITOR, so with no init.lua there root was left in stock modal
    # neovim. Not on macOS, where root has no Home Manager profile
    # (hosts/common.nix, which sets one up, is NixOS-only).
    home-manager.users = lib.genAttrs ([primaryUsername] ++ lib.optional (!isDarwin) "root") (_: {
      catppuccin.nvim.enable = true;
      programs.neovim = {
        enable = true;
        defaultEditor = true;
        # `vi` and `vim` run this neovim too.
        viAlias = true;
        vimAlias = true;
        withRuby = false;
        withPython3 = false;

        # Treesitter parsers and their highlight queries, for the languages
        # that get edited here. Only the grammars: the plugin is not set up
        # in Lua, the FileType autocmd in initLua starts the highlighter
        # that is built into neovim.
        plugins = [
          (pkgs.vimPlugins.nvim-treesitter.withPlugins (p: [
            p.bash
            p.c
            p.css
            p.diff
            p.dockerfile
            p.git_config
            p.git_rebase
            p.gitcommit
            p.gitignore
            p.go
            p.html
            p.ini
            p.javascript
            p.json
            p.lua
            p.make
            p.markdown
            p.markdown_inline
            p.nginx
            p.nix
            p.php
            p.python
            p.query
            p.regex
            p.rust
            p.sql
            p.ssh_config
            p.toml
            p.typescript
            p.udev
            p.vim
            p.vimdoc
            p.xml
            p.yaml
          ]))
        ];

        initLua = ''
          -- ============================================================
          -- mcedit-like neovim configuration (catppuccin theme)
          -- ============================================================

          -- Visual
          vim.opt.termguicolors = true      -- true-colour (required for catppuccin)
          vim.opt.number        = true      -- absolute line numbers
          vim.opt.mouse         = 'a'       -- mouse support
          vim.opt.wrap          = false     -- no word wrap (mcedit default)
          vim.opt.showmode      = false     -- the status line flags it instead
          vim.opt.laststatus    = 2
          vim.opt.cursorline    = false
          vim.opt.signcolumn    = 'no'
          vim.opt.scrolloff     = 3         -- lines kept visible around the cursor
          vim.opt.title         = true      -- file name in the window/tab title

          -- Show tabs and trailing spaces (mcedit editor_visible_tabs/spaces)
          vim.opt.list      = true
          vim.opt.listchars = { tab = '» ', trail = '·', nbsp = '␣' }

          -- Status line: filename + flags on left, line/col on right. Typing
          -- (insert mode) is the normal state and shows nothing extra; any
          -- other state is flagged at the far left, so it is never a mystery
          -- why the keys stopped typing.
          function _G.mcedit_mode_flag()
            local labels = {
              n = vim.bo.modifiable and 'COMMAND MODE  Esc: back to typing' or 'VIEWING  F10: close',
              v = 'MARK', V = 'MARK LINES', ['\22'] = 'MARK COLUMN',
              s = 'SELECT', S = 'SELECT', ['\19'] = 'SELECT',
              R = 'OVERWRITE  Insert: back to inserting',
            }
            local label = labels[vim.api.nvim_get_mode().mode:sub(1, 1)]
            return label and ('%#IncSearch# ' .. label .. ' %* ') or ""
          end
          vim.opt.statusline = '%{%v:lua.mcedit_mode_flag()%}  %f %m%r%h  %=%l/%L  Col:%-3c  '

          -- Function-key hint bar (tabline, mimicking mcedit's bottom keybar)
          vim.opt.showtabline = 2
          vim.opt.tabline = '%#TabLine#  F2:Save  F3:Mark  F4:Replace  F5:Copy  F6:Move  F7:Search  F8:Delete  F9:Cmd  F10:Quit  %#TabLineFill#'

          -- Shift+arrows select, as in mcedit: in insert mode they start a
          -- selection in which typing replaces the text, and an unshifted
          -- arrow ends it and goes back to typing. Dragging with the mouse
          -- makes the same kind of selection ('mouse'); without it the drag
          -- gave vim's Visual mode, where a typed letter runs a command.
          vim.opt.keymodel   = { 'startsel', 'stopsel' }
          vim.opt.selectmode = { 'key', 'mouse' }

          -- Left at the start of a line goes to the end of the one above, and
          -- Right at the end to the start of the one below, as in mcedit;
          -- vim stops at the line ends unless the arrow keys are listed here.
          vim.opt.whichwrap:append('<,>,[,]')

          -- Editing (mirrors mc editor settings: tab=2, fill with spaces)
          vim.opt.tabstop     = 2
          vim.opt.shiftwidth  = 2
          vim.opt.expandtab   = true   -- editor_fill_tabs_with_spaces = true
          vim.opt.autoindent  = true
          vim.opt.backspace   = { 'indent', 'eol', 'start' }

          -- Search
          vim.opt.ignorecase = true
          vim.opt.smartcase  = true
          vim.opt.hlsearch   = true
          vim.opt.incsearch  = true

          -- Undo history survives closing the file (kept under
          -- ~/.local/state/nvim/undo), so Ctrl+Z still works the next day.
          vim.opt.undofile = true
          -- No swap files: nothing here is edited from two places at once, and
          -- a leftover one answers the next open with vim's "swap file
          -- already exists" dialog.
          vim.opt.swapfile = false

          -- Files in temporary directories leave nothing behind. `ragenix -e`
          -- decrypts a secret into /tmp and opens it here, zsh's Ctrl+X Ctrl+E
          -- does the same with the command line; an undo file would keep the
          -- replaced lines in plain text under ~/.local/state/nvim/undo for
          -- good, and the session file (shada) keeps deleted and copied text.
          -- For such a file: no undo file, and this nvim writes no shada.
          do
            local temp_dirs = { '/tmp/*', '/private/tmp/*', '/var/tmp/*', '/dev/shm/*', '/run/*', '/var/folders/*', '/private/var/folders/*' }
            if vim.env.TMPDIR and vim.env.TMPDIR ~= "" then
              table.insert(temp_dirs, (vim.env.TMPDIR:gsub('/+$', "")) .. '/*')
            end
            vim.api.nvim_create_autocmd({ 'BufNewFile', 'BufReadPre', 'BufWritePre' }, {
              pattern = temp_dirs,
              callback = function()
                vim.opt_local.undofile = false
                vim.opt.shadafile = 'NONE'
              end,
            })
          end

          -- Reopen a file where it was left (mcedit's "save file position").
          -- Not for git's commit and rebase files, which are new every time.
          vim.api.nvim_create_autocmd('BufReadPost', {
            callback = function(ev)
              local name = vim.fn.fnamemodify(ev.file, ':t')
              if name:match('_EDITMSG$') or name == 'MERGE_MSG' or name == 'git-rebase-todo' or vim.wo.diff then return end
              local mark = vim.api.nvim_buf_get_mark(ev.buf, '"')
              if mark[1] > 1 and mark[1] <= vim.api.nvim_buf_line_count(ev.buf) then
                pcall(vim.api.nvim_win_set_cursor, 0, mark)
              end
            end,
          })

          -- Clipboard over SSH: there is no clipboard program on the remote
          -- side, so F5/F6 copy through the terminal instead (OSC 52), which
          -- lands in the clipboard of the machine being typed on, also from
          -- inside tmux. Paste stays local to neovim: terminals refuse or
          -- ask before handing their clipboard out, which makes a paste hang.
          if vim.env.SSH_TTY then
            local osc52 = require('vim.ui.clipboard.osc52')
            local function paste_local()
              return { vim.fn.split(vim.fn.getreg('"'), '\n'), vim.fn.getregtype('"') }
            end
            vim.g.clipboard = {
              name  = 'OSC 52 (copy only)',
              copy  = { ['+'] = osc52.copy('+'), ['*'] = osc52.copy('*') },
              paste = { ['+'] = paste_local, ['*'] = paste_local },
            }
          end

          -- Treesitter highlighting for every filetype that has a parser and
          -- highlight queries installed (the plugins list); anything else
          -- keeps the classic syntax highlighting.
          vim.api.nvim_create_autocmd('FileType', {
            callback = function(ev)
              local lang = vim.treesitter.language.get_lang(ev.match)
              if not lang then return end
              local has_parser, parser = pcall(vim.treesitter.get_parser, ev.buf, lang)
              if not (has_parser and parser) then return end
              local has_query, query = pcall(vim.treesitter.query.get, lang, 'highlights')
              if has_query and query then
                pcall(vim.treesitter.start, ev.buf, lang)
              end
            end,
          })

          -- Language servers (list at the top of this file): errors and
          -- warnings shown at the end of the line, and a completion menu
          -- after a trigger character such as ".". Nothing in the menu is
          -- preselected, so Enter still just starts a new line.
          if vim.lsp.config then
            local servers = ${lib.generators.toLua {} lspServers}
            for name, server in pairs(servers) do
              vim.lsp.config(name, server)
              vim.lsp.enable(name)
            end
            vim.diagnostic.config({ virtual_text = true, severity_sort = true })
            vim.opt.completeopt = { 'menuone', 'noselect', 'popup' }
            vim.api.nvim_create_autocmd('LspAttach', {
              callback = function(ev)
                local client = vim.lsp.get_client_by_id(ev.data.client_id)
                if client and client:supports_method('textDocument/completion') then
                  vim.lsp.completion.enable(true, client.id, ev.buf, { autotrigger = true })
                end
              end,
            })
          end

          -- Start regular files in insert mode (mcedit opens directly for editing)
          vim.api.nvim_create_autocmd({ 'BufRead', 'BufNewFile' }, {
            pattern = '*',
            callback = function()
              if vim.bo.buftype == "" and not vim.bo.readonly then
                vim.schedule(function() vim.cmd('startinsert') end)
              end
            end,
          })
          -- `nvim` with no file opens an empty buffer that neither event above
          -- fires for; start that one in insert mode too.
          vim.api.nvim_create_autocmd('VimEnter', {
            callback = function()
              if vim.fn.argc() == 0 and vim.bo.buftype == "" and vim.fn.expand('%') == "" then
                vim.cmd('startinsert')
              end
            end,
          })

          -- ============================================================
          -- Key bindings  (mcedit function-key layout)
          -- ============================================================
          local opts = { noremap = true, silent = true }

          -- Show a brief status message (visible in any mode; not swallowed by silent maps)
          local function echo_msg(msg, hl)
            vim.api.nvim_echo({ { msg, hl or 'ModeMsg' } }, false, {})
          end

          -- The mcedit keys below all leave the user typing, wherever they
          -- were pressed: an mcedit user has no reason to know normal mode.
          local function back_to_insert()
            vim.schedule(function()
              if vim.bo.modifiable and not vim.bo.readonly then vim.cmd('startinsert') end
            end)
          end

          -- Esc and Ctrl+C do not leave typing for vim's command mode: they
          -- close the completion menu and clear the search highlight, nothing
          -- more. This is the stand-in for the removed 'insertmode' option
          -- that :help vim_diff gives. Ctrl+L is the way into command mode
          -- for whoever wants it; Esc there, or with a block marked, goes
          -- back to typing.
          vim.keymap.set('i', '<Esc>', '<C-x><C-z><C-]><Cmd>nohlsearch<CR>', opts)
          vim.keymap.set('i', '<C-c>', '<C-x><C-z>', opts)
          vim.keymap.set('i', '<C-l>', '<C-x><C-z><C-]><Esc>', opts)
          vim.on_key(function(key)
            if key ~= '\27' or vim.fn.getcmdtype() ~= "" then return end
            if vim.api.nvim_get_mode().mode:find('^[nvV\22sS\19]') then back_to_insert() end
          end)

          -- Save the current buffer, prompting for a name if it's unnamed.
          -- Nix files are formatted first by the language server (nil, which
          -- runs alejandra), the same formatter `nix fmt` uses.
          local function save_file()
            if vim.bo.filetype == 'nix' and #vim.lsp.get_clients({ bufnr = 0, name = 'nil_ls' }) > 0 then
              pcall(vim.lsp.buf.format, { name = 'nil_ls', async = false, timeout_ms = 3000 })
            end
            if vim.fn.expand('%') == "" then
              local name = vim.fn.input('Save as: ', "", 'file')
              if name == "" then return end
              local ok_sa, err_sa = pcall(vim.cmd, 'saveas ' .. vim.fn.fnameescape(name))
              if not ok_sa then echo_msg('  Save failed: ' .. tostring(err_sa), 'ErrorMsg') return end
            end
            local ok, err = pcall(vim.cmd, 'write')
            if ok then
              echo_msg('  Saved: ' .. vim.fn.expand('%') .. '  (' .. vim.fn.line('$') .. ' lines)')
            else
              echo_msg('  Save failed: ' .. tostring(err), 'ErrorMsg')
            end
          end

          -- F1: Help
          vim.keymap.set({ 'n', 'i', 'v' }, '<F1>', function()
            vim.cmd('stopinsert')
            vim.cmd('help')
          end, opts)

          -- F2: Save (with explicit feedback so it works the same in insert mode)
          vim.keymap.set({ 'n', 'i', 'v' }, '<F2>', save_file, opts)

          -- Shift-F2: Save as (the name is escaped, so spaces, % and # in it
          -- are taken literally)
          vim.keymap.set({ 'n', 'i' }, '<S-F2>', function()
            local name = vim.fn.input('Save as: ', vim.fn.expand('%'), 'file')
            if name ~= "" then
              local ok, err = pcall(vim.cmd, 'saveas ' .. vim.fn.fnameescape(name))
              if ok then
                echo_msg('  Saved as: ' .. vim.fn.expand('%'))
              else
                echo_msg('  Save failed: ' .. tostring(err), 'ErrorMsg')
              end
            end
            back_to_insert()
          end, opts)

          -- F3: Toggle block marking (visual mode on / off)
          vim.keymap.set('i', '<F3>', '<Esc>v',  opts)
          vim.keymap.set('n', '<F3>', 'v',       opts)
          vim.keymap.set('v', '<F3>', '<Esc>i',  opts)

          -- Shift-F3: Column (block) selection
          vim.keymap.set('i', '<S-F3>', '<Esc><C-v>', opts)
          vim.keymap.set('n', '<S-F3>', '<C-v>',      opts)

          -- F4: Find and replace (interactive, like mcedit's Replace dialog).
          -- Both strings are literal text: \V turns off every pattern
          -- character in the search, and & and ~ are escaped in the
          -- replacement, where they would otherwise insert the match.
          vim.keymap.set({ 'n', 'i' }, '<F4>', function()
            local search = vim.fn.input('Search: ')
            if search == "" then back_to_insert() return end
            local replace = vim.fn.input('Replace with: ')
            local esc_s = vim.fn.escape(search,  '/\\')
            local esc_r = vim.fn.escape(replace, '/\\&~')
            pcall(vim.cmd, string.format('%%s/\\V%s/%s/gc', esc_s, esc_r))
            back_to_insert()
          end, opts)

          -- F5 / Ctrl+Ins: Copy selection to system clipboard. With nothing
          -- selected F5 copies the current line (as F8 deletes it); left
          -- unmapped while typing, the key wrote the text "<F5>" into the file.
          vim.keymap.set('v', '<F5>', '"+yi',                  opts)
          vim.keymap.set({ 'n', 'i' }, '<F5>', function()
            vim.cmd('normal! "+yy')
            echo_msg('  Line copied')
          end, opts)
          vim.keymap.set('v', '<C-Insert>', '"+yi',            opts)

          -- F6 / Shift+Del: Move / cut selection; with nothing selected F6
          -- cuts the current line.
          vim.keymap.set('v', '<F6>', '"+di', opts)
          vim.keymap.set({ 'n', 'i' }, '<F6>', '<Cmd>normal! "+dd<CR>', opts)
          vim.keymap.set('v', '<S-Del>', '"+di', opts)

          -- Shift+Ins: Paste from the clipboard (Ctrl+R Ctrl+O inserts the
          -- text as it is, without re-indenting it)
          vim.keymap.set('i', '<S-Insert>', '<C-r><C-o>+', opts)
          vim.keymap.set('n', '<S-Insert>', '"+P',         opts)

          -- F7: Find (search). Asked for here rather than by dropping into
          -- vim's / prompt, which ends in normal mode.
          vim.keymap.set({ 'n', 'i' }, '<F7>', function()
            local pat = vim.fn.input('Search: ')
            if pat ~= "" then
              vim.fn.setreg('/', '\\V' .. vim.fn.escape(pat, '\\'))
              vim.opt.hlsearch = true
              if vim.fn.search(vim.fn.getreg('/'), 'w') == 0 then
                echo_msg('  Not found: ' .. pat, 'WarningMsg')
              end
            end
            back_to_insert()
          end, opts)

          -- Shift-F7: Find next
          vim.keymap.set({ 'n', 'i' }, '<S-F7>', '<Cmd>normal! n<CR>', opts)

          -- F8: Delete line or selection
          vim.keymap.set('n', '<F8>', '<Cmd>normal! dd<CR>', opts)
          vim.keymap.set('i', '<F8>', '<Cmd>normal! dd<CR>', opts)
          vim.keymap.set('v', '<F8>', 'di',                  opts)

          -- F9: Run a command (mcedit menu equivalent), then back to typing
          vim.keymap.set({ 'n', 'i' }, '<F9>', function()
            local cmd = vim.fn.input(':', "", 'command')
            if cmd ~= "" then
              local ok, err = pcall(vim.cmd, cmd)
              if not ok then echo_msg('  ' .. tostring(err), 'ErrorMsg') end
            end
            back_to_insert()
          end, opts)

          -- F10: Quit with unsaved-changes prompt. Yes goes through save_file,
          -- so an unnamed buffer asks for a name instead of failing.
          vim.keymap.set({ 'n', 'i', 'v' }, '<F10>', function()
            if vim.bo.modified then
              local choice = vim.fn.confirm('File modified. Save before quitting?', '&Yes\n&No\n&Cancel', 1)
              if choice == 1 then
                save_file()
                if not vim.bo.modified then vim.cmd('q') end
              elseif choice == 2 then
                vim.cmd('q!')
              end
            else
              vim.cmd('q')
            end
          end, opts)

          -- Ctrl+S: Save
          vim.keymap.set({ 'n', 'i', 'v' }, '<C-s>', save_file, opts)

          -- Ctrl+Z: Undo, Alt+R: Redo (mcedit)
          vim.keymap.set('n', '<C-z>', 'u',      opts)
          vim.keymap.set('i', '<C-z>', '<C-o>u', opts)
          -- Also with text selected, where vim's own Ctrl+Z suspends the
          -- editor to the shell ("suspended", back with fg). Esc drops the
          -- selection first, and the Esc hook above returns to typing.
          vim.keymap.set('v', '<C-z>', '<Esc><Cmd>undo<CR>', opts)
          vim.keymap.set('n', '<M-r>', '<C-r>',      opts)
          vim.keymap.set('i', '<M-r>', '<C-o><C-r>', opts)

          -- Ctrl+Y: Delete current line (mcedit)
          -- With the completion menu open it keeps vim's meaning there:
          -- accept the highlighted entry.
          vim.keymap.set('n', '<C-y>', '<Cmd>normal! dd<CR>', opts)
          vim.keymap.set('i', '<C-y>', function()
            return vim.fn.pumvisible() == 1 and '<C-y>' or '<Cmd>normal! dd<CR>'
          end, { noremap = true, silent = true, expr = true })

          -- Ctrl+K: Cut to end of line (mcedit)
          vim.keymap.set('n', '<C-k>', 'D',      opts)
          vim.keymap.set('i', '<C-k>', '<C-o>D', opts)

          -- Ctrl+A / Ctrl+E: Line start / end
          vim.keymap.set('i', '<C-a>', '<Home>', opts)
          vim.keymap.set('i', '<C-e>', '<End>',  opts)

          -- Ctrl+Backspace / Ctrl+Delete: delete a word, as at the zsh prompt.
          -- Terminals send Ctrl+Backspace either as Ctrl+H or as itself.
          vim.keymap.set('i', '<C-h>',   '<C-w>',    opts)
          vim.keymap.set('i', '<C-BS>',  '<C-w>',    opts)
          vim.keymap.set('i', '<C-Del>', '<C-o>dw',  opts)
        '';
      };
    });
  };
}
