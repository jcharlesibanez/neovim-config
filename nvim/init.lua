vim.g.mapleader = " "
vim.g.maplocalleader = " "

require("rose.startup").setup()

-- A comfortable, mouse-friendly editing baseline.
vim.opt.termguicolors = true
vim.opt.mouse = "a"
vim.opt.mousemoveevent = true
vim.opt.number = true
vim.opt.relativenumber = true
vim.opt.signcolumn = "yes"
vim.opt.cursorline = true
vim.opt.cursorlineopt = "number,screenline"
vim.opt.scrolloff = 8
vim.opt.sidescrolloff = 8
vim.opt.splitright = true
vim.opt.splitbelow = true
vim.opt.equalalways = false
vim.opt.shortmess:append("I")
vim.opt.cmdheight = 1
vim.opt.showtabline = 0
vim.opt.ruler = false
vim.opt.showcmd = false
vim.opt.pumheight = 12
vim.opt.pumblend = 0
vim.opt.winblend = 0
vim.opt.completeopt = { "menu", "menuone", "noselect" }
vim.opt.updatetime = 250
vim.opt.sessionoptions = { "buffers", "curdir", "tabpages", "winsize", "folds" }
vim.opt.undofile = true -- undo still works after closing and reopening a file
vim.opt.timeoutlen = 400
vim.opt.clipboard = "unnamedplus"
vim.opt.fillchars = { eob = " ", stl = " ", stlnc = " ", vert = "│", horiz = "─", fold = "·", foldopen = "", foldclose = "" }
vim.opt.guicursor = "n-v-c:block-Cursor/lCursor,i-ci-ve:ver25-CursorInsert,r-cr:hor20,o:hor50"

-- Leftover swap files: skip the "E325: ATTENTION" screen when the swap file holds nothing
-- worth recovering. They're left behind whenever Neovim is killed instead of quit (closing
-- the terminal window, a crash). Neovim already handles a file open in another running Neovim.
--   * swap has no unsaved changes          → delete it quietly
--   * the file was saved after the swap    → its changes are older than the file: delete it,
--                                            keeping a copy in ~/.local/state/nvim/swap-old
--   * the swap is newer than the file      → real unsaved work from a crash: still ask
local function newer(a, b) -- was file a modified strictly after file b?
  local sa, sb = vim.uv.fs_stat(a), vim.uv.fs_stat(b)
  if not (sa and sb) then return false end
  local ta, tb = sa.mtime, sb.mtime
  return ta.sec > tb.sec or (ta.sec == tb.sec and ta.nsec > tb.nsec)
end
vim.api.nvim_create_autocmd("SwapExists", {
  group = vim.api.nvim_create_augroup("dream_swap", { clear = true }),
  callback = function(ev)
    if vim.v.swapchoice ~= "" then return end -- already decided (open in another Neovim)
    local swap = vim.v.swapname
    local info = vim.fn.swapinfo(swap)
    if info.error then return end
    local pid = tonumber(info.pid) or 0
    if pid > 0 and vim.uv.kill(pid, 0) == 0 then return end -- its Neovim is still running: ask
    local name = vim.fn.fnamemodify(ev.file, ":t")
    local note
    if info.dirty == 0 then
      vim.v.swapchoice = "d"
    elseif newer(ev.file, swap) then
      local keep = vim.fn.stdpath("state") .. "/swap-old"
      vim.fn.mkdir(keep, "p")
      local copy = keep .. "/" .. vim.fn.fnamemodify(swap, ":t")
      if not vim.uv.fs_copyfile(swap, copy) then return end -- couldn't keep a copy: ask
      vim.v.swapchoice = "d"
      note = ("Old unsaved changes to %s were older than the file; copy kept in swap-old"):format(name)
    else
      return
    end
    if note then
      vim.schedule(function()
        require("rose.toast").show(note, { id = "swap", color = "#8b949e", timeout = 5000 })
      end)
    end
  end,
})

local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
  vim.fn.system({
    "git", "clone", "--filter=blob:none", "https://github.com/folke/lazy.nvim.git", "--branch=stable", lazypath,
  })
end
vim.opt.rtp:prepend(lazypath)

require("lazy").setup({
  spec = {
	{ import = "plugins" },
    -- Treesitter syntax highlighting.
    {
      "nvim-treesitter/nvim-treesitter",
      branch = "master", -- Neovim 0.11-compatible API; main currently requires 0.12.
      build = ":TSUpdate",
      config = function()
        -- The master branch reads ensure_installed from configs.setup, not the top-level setup.
        -- Neovim 0.12+ hands query predicates a list of nodes per capture; this branch expects one
        -- node, and crashed on Markdown code blocks. Re-register its predicates with the last node.
        if vim.fn.has("nvim-0.12") == 1 then
          local query = vim.treesitter.query
          local add_predicate, add_directive = query.add_predicate, query.add_directive
          local function single(add)
            return function(name, handler, opts)
              add(name, function(match, ...)
                local nodes = {}
                for id, list in pairs(match) do nodes[id] = list[#list] end
                return handler(nodes, ...)
              end, opts)
            end
          end
          query.add_predicate, query.add_directive = single(add_predicate), single(add_directive)
          package.loaded["nvim-treesitter.query_predicates"] = nil
          require("nvim-treesitter.query_predicates")
          query.add_predicate, query.add_directive = add_predicate, add_directive
        end
        require("nvim-treesitter.configs").setup({
          ensure_installed = {
            "lua", "vim", "vimdoc", "python", "c", "cpp", "cmake", "markdown", "markdown_inline",
            "javascript", "typescript", "tsx", "html", "css", "json", "jsonc",
          },
          highlight = { enable = true },
        })
      end,
    },

    -- 3. Harpoon
    {
      "ThePrimeagen/harpoon",
      branch = "harpoon2",
      dependencies = { "nvim-lua/plenary.nvim" },
      config = function()
        local harpoon = require("harpoon")
        harpoon:setup()

        vim.keymap.set("n", "<C-p>", function() harpoon:list():add(); vim.cmd.redrawstatus() end, { desc = "Harpoon Add File" })
        vim.keymap.set("n", "<leader>h", function() harpoon.ui:toggle_quick_menu(harpoon:list()) end, { desc = "Harpoon Menu" })
        
        -- Ctrl+1..4 need a terminal that can tell them apart from plain digits (kitty, Ghostty).
        for i = 1, 4 do
          vim.keymap.set("n", "<C-" .. i .. ">", function() harpoon:list():select(i) end, { desc = "Harpoon File " .. i })
        end
      end,
    },

    -- Keymap discovery.
    {
      "folke/which-key.nvim",
      event = "VeryLazy",
      opts = {
        win = { border = "single" },
        spec = {
          { "<leader>c", group = "Code" }, { "<leader>d", group = "Debug" }, { "<leader>f", group = "Find" },
          { "<leader>g", group = "Git" }, { "<leader>q", group = "Quit / session" }, { "<leader>s", group = "Site" },
          { "<leader>u", group = "Toggle" },
        },
      },
    },
  },
  ui = { border = "single" },
  rocks = { enabled = false },
})

vim.o.background = "dark"

vim.keymap.set('n', '<leader><space>', function() Snacks.picker.smart() end, { desc = "Find" })
vim.keymap.set('n', '<leader>ff', function() Snacks.picker.files() end, { desc = "Find Files" })
vim.keymap.set('n', '<leader>fg', function() Snacks.picker.grep() end, { desc = "Search Text" })
vim.keymap.set('n', '<leader>fb', function() Snacks.picker.buffers() end, { desc = "Open Buffers" })
vim.keymap.set('n', '<leader>fr', function() Snacks.picker.recent() end, { desc = "Recent Files" })
vim.keymap.set('n', '<leader>fh', function() Snacks.picker.command_history() end, { desc = "Command History" })
vim.keymap.set('n', '<leader>fp', function() Snacks.picker.projects() end, { desc = "Projects" })
vim.keymap.set('n', '<leader>w', '<cmd>w<CR>', { desc = "Save File" })
vim.keymap.set('n', '<leader>o', function() require('rose.explorer').open() end, { desc = "Reveal Current File"})
vim.keymap.set('n', '<leader>qq', '<cmd>qa<CR>', { desc = "Quit all (stops if anything is unsaved)" })
vim.keymap.set("n", "<leader>qb", function() Snacks.bufdelete() end, { desc = "Close Buffer" })
vim.keymap.set("n", "<leader>un", function() Snacks.notifier.show_history() end, { desc = "Notification History" })
vim.keymap.set("n", "<leader>uh", "<cmd>tab checkhealth rose<CR>", { desc = "Config health check" })
vim.keymap.set("n", "<leader>ub", "<cmd>Gitsigns toggle_current_line_blame<CR>", { desc = "Git blame on line" })
vim.keymap.set("n", "<leader>um", "<cmd>RenderMarkdown toggle<CR>", { desc = "Rendered Markdown" })
vim.keymap.set("n", "<leader>ui", function() Snacks.indent[Snacks.indent.enabled and "disable" or "enable"]() end,
  { desc = "Indent guides" })
vim.keymap.set("n", "<leader>uw", "<cmd>set wrap!<CR>", { desc = "Line wrap" })
vim.keymap.set("n", "<leader>us", "<cmd>SmoothScroll<CR>", { desc = "Smooth scrolling" })
-- <leader>t always toggles your shell (terminal 1). A plain :ToggleTerm toggles whichever terminal
-- you're in. Space shortcuts are normal-mode only: while you type in a terminal (Claude Code,
-- the shell) a space is just a space. Leave with Ctrl+\ Ctrl+N, then use the shortcut.
vim.keymap.set('n', '<leader>t', '<cmd>1ToggleTerm<CR>', { desc = 'Toggle terminal' })

-- :TermRestart (or :termrestart) — end the <leader>t shell and open a fresh one, for when it
-- gets stuck. (If you just can't type into it, it's in normal mode: press i.)
vim.api.nvim_create_user_command('TermRestart', function()
  local term = require('toggleterm.terminal').get(1)
  if term then term:shutdown() end
  vim.cmd('1ToggleTerm')
  -- Ready to type, once toggleterm has finished opening it.
  vim.defer_fn(function()
    if vim.bo.buftype == 'terminal' then vim.cmd.startinsert() end
  end, 50)
end, { desc = 'Restart the <leader>t terminal' })
vim.cmd([[cnoreabbrev <expr> termrestart getcmdtype() == ':' && getcmdline() ==# 'termrestart' ? 'TermRestart' : 'termrestart']])

-- :Quran — reader with Saheeh International + Arabic, recitation on <CR>. See rose/quran.lua.
require('rose.quran').setup()

-- <leader>= : resize mode for the window you're in. Keep tapping, no leader needed:
--   h / ←  narrower    l / →  wider    k / ↑  taller    j / ↓  shorter    =  make all even
-- Any other key (Esc, Enter, …) finishes. The explorer's edge can also be dragged with the mouse.
vim.keymap.set('n', '<leader>=', function()
  local toast = require('rose.toast')
  toast.show('Resize: h/l narrower/wider, j/k shorter/taller, = even, Esc done',
    { id = 'resize', color = '#ffffff', timeout = false, order = 100 })
  local left, right, up, down = vim.keycode('<Left>'), vim.keycode('<Right>'), vim.keycode('<Up>'), vim.keycode('<Down>')
  while true do
    vim.cmd.redraw()
    local ok, k = pcall(vim.fn.getcharstr)
    if not ok then break end
    if k == 'h' or k == left then vim.cmd('vertical resize -3')
    elseif k == 'l' or k == right then vim.cmd('vertical resize +3')
    elseif k == 'k' or k == up then vim.cmd('resize +1')
    elseif k == 'j' or k == down then vim.cmd('resize -1')
    elseif k == '=' then vim.cmd('wincmd =')
    else
      if k ~= vim.keycode('<Esc>') and k ~= '\r' then vim.api.nvim_feedkeys(k, 'm', false) end
      break
    end
  end
  toast.hide('resize')
end, { desc = 'Resize windows (h/l/j/k, = even, Esc done)' })

vim.keymap.set('n', '<Esc>', '<cmd>nohlsearch<CR>', { desc = "Clear Search" })
vim.opt.shiftwidth = 4   -- Number of spaces for each step of (auto)indent
vim.opt.tabstop = 4      -- Number of spaces that a <Tab> in the file counts for
vim.opt.softtabstop = 4  -- Number of spaces that a <Tab> counts for while editing
vim.opt.expandtab = true -- Convert tabs to spaces

-- Better diagnostics without visual noise.
vim.diagnostic.config({
  virtual_text = { spacing = 2, prefix = "●" },
  signs = true,
  underline = true,
  update_in_insert = false,
  severity_sort = true,
  float = { border = "single", source = "if_many" },
})

vim.api.nvim_create_autocmd("InsertLeave", {
  nested = true, -- let the save fire BufWritePost (e.g. the LaTeX live-preview compile)
  callback = function(args)
    local bo = vim.bo[args.buf]
    if bo.buftype == "" and bo.modifiable and not bo.readonly and bo.modified
      and vim.api.nvim_buf_get_name(args.buf) ~= "" then
      vim.cmd("silent! update")
    end
  end,
})

-- Pasting with Cmd-V in normal mode never enters insert mode, so the InsertLeave autosave
-- above never fired and pasted text stayed unsaved. Save after pastes as well.
do
  local paste = vim.paste
  vim.paste = function(lines, phase)
    local ok = paste(lines, phase)
    if phase == -1 or phase == 3 then -- paste finished (single chunk, or last chunk)
      vim.schedule(function()
        local bo = vim.bo
        if vim.fn.mode() ~= "i" and bo.buftype == "" and bo.modifiable and not bo.readonly
          and vim.api.nvim_buf_get_name(0) ~= "" then
          vim.cmd("silent! update")
        end
      end)
    end
    return ok
  end
end

vim.api.nvim_create_autocmd("TextYankPost", {
  callback = function() vim.hl.on_yank({ higroup = "IncSearch", timeout = 180 }) end,
})

require("rose.webdev").setup()
require("rose.workbench").setup()
require("rose.toast").setup()
require("rose.guide").setup() -- Ctrl+/: every key, in a popup
require("rose.statusline").setup() -- mode, branch, file, diagnostics, position
require("rose.arche").setup() -- .arc files: filetype, `arche check` errors inline (:diag draws their reasoning)
require("rose.studymode").setup()
require("rose.focus").setup() -- :focus: just the code, a 🌹 Pomodoro timer
require("rose.commands").setup() -- :commands lists everything this config adds
require("rose.refresh").setup() -- :refresh restarts in place with the latest config; auto-update
require("rose.cppsemi").setup() -- class/struct/union/enum bodies close with `};` by themselves
require("rose.deletepreview").setup()
require("rose.asmr").setup()
require("rose.music").setup()
require("rose.notes").setup() -- :note pins a Markdown note to any file or folder
