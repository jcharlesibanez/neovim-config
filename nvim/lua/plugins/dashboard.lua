return {
  "folke/snacks.nvim",
  lazy = false,
  priority = 1000,
  opts = {
    bigfile = { enabled = true },
    quickfile = { enabled = true },
    input = { enabled = true },
    notifier = { enabled = true, timeout = 2600 },
    explorer = { enabled = true, replace_netrw = true, trash = true },
    -- LaTeX preview (dreamcore/latex.lua): draw the whole page. snacks' default trims the white
    -- margins off PDFs, which leaves a narrow strip with the text jammed into its corner.
    image = { convert = { magick = {
      pdf = { "-density", 192, "{src}[{page}]", "-background", "white", "-alpha", "remove" },
    } } },
    lazygit = { enabled = true }, -- <leader>gg / :lazygit — git in a floating window (q to close)
    picker = {
      enabled = true,
      ui_select = true,
      sources = {
        explorer = {
          auto_close = false,
          -- Pickers have a solid backdrop (plugins/ui.lua); the explorer sidebar stays see-through.
          on_show = function(picker)
            local wins = {}
            for _, w in pairs(picker.layout and picker.layout.wins or {}) do wins[#wins + 1] = w.win end
            for _, w in pairs(picker.layout and picker.layout.box_wins or {}) do wins[#wins + 1] = w.win end
            if picker.layout and picker.layout.root then wins[#wins + 1] = picker.layout.root.win end
            local map = { NormalFloat = 'PickerClear', FloatBorder = 'PickerClearBorder', FloatTitle = 'PickerClearTitle' }
            for _, win in ipairs(wins) do
              if win and vim.api.nvim_win_is_valid(win) then
                local wh = vim.wo[win].winhighlight
                for k, v in pairs(map) do
                  if wh:find('%f[%w]' .. k .. ':') then wh = wh:gsub('%f[%w]' .. k .. ':[^,]*', k .. ':' .. v)
                  else wh = (wh == '' and '' or wh .. ',') .. k .. ':' .. v end
                end
                vim.wo[win].winhighlight = wh
              end
            end
          end,
          -- Keep names in the explorer's red; the ?/✖ column still shows git status.
          -- (Otherwise untracked files take git's dim "NonText" color.)
          formatters = { file = { git_status_hl = false } },
          -- Open folders get their own highlight (bold neon red) so they stand out.
          format = function(item, picker)
            local ret = Snacks.picker.format.file(item, picker)
            if item.dir and item.open then
              for _, seg in ipairs(ret) do
                if seg[2] == 'SnacksPickerDirectory' then seg[2] = 'SnacksPickerDirectoryOpen' end
              end
            end
            return ret
          end,
          actions = {
            workspace_new = function(picker) require("dreamcore.files").prompt(picker) end,
            workspace_files = function() require('dreamcore.workbench').toggle_files() end,
          },
          win = {
            input = { keys = {
              ['<F2>'] = { 'workspace_files', mode = { 'n', 'i' } },
            } },
            list = { keys = {
              ['n'] = { 'workspace_new', desc = 'New folder / file' },
              ['<F2>'] = { 'workspace_files', mode = { 'n', 'i' } },
              ['<leader>e'] = 'workspace_files',
            } },
          },
          layout = { preset = "sidebar", preview = false },
        },
      },
    },
    scope = { enabled = true },
    -- Smooth scrolling for Ctrl-d/u, Ctrl-f/b, gg/G, search jumps, mouse wheel. :SmoothScroll toggles it.
    scroll = {
      enabled = true,
      animate = { duration = { step = 10, total = 180 }, easing = "outQuad" },
    },
    words = { enabled = true },
    dashboard = { enabled = false },
    styles = {
      notification = { border = "single", wo = { wrap = true, winblend = 0 } },
      input = { border = "single", relative = "cursor", row = -3, col = 0 },
    },
  },
  init = function()
    vim.api.nvim_create_user_command("SmoothScroll", function()
      vim.g.snacks_scroll = vim.g.snacks_scroll == false
      vim.notify("Smooth scroll " .. (vim.g.snacks_scroll and "on" or "off"))
    end, { desc = "Toggle smooth scrolling" })

    -- lazygit: stage, commit, push, browse history. Needs the lazygit program.
    local function lazygit()
      if vim.fn.executable("lazygit") == 0 then
        local how = vim.fn.has("mac") == 1 and "brew install lazygit"
          or "sudo apt install lazygit (Ubuntu 25.04+), or see github.com/jesseduffield/lazygit"
        vim.notify("lazygit isn't installed. Install it with: " .. how, vim.log.levels.WARN)
        return
      end
      Snacks.lazygit()
    end
    vim.keymap.set("n", "<leader>gg", lazygit, { desc = "Lazygit" })
    vim.api.nvim_create_user_command("Lazygit", lazygit, { desc = "Open lazygit" })
    vim.cmd([[cnoreabbrev <expr> lazygit getcmdtype() == ':' && getcmdline() ==# 'lazygit' ? 'Lazygit' : 'lazygit']])
  end,
}
