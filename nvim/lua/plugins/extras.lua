return {
  -- TODO / FIXME / HACK / NOTE highlighting. <leader>ft searches them; ]t and [t jump between them.
  {
    "folke/todo-comments.nvim",
    dependencies = { "nvim-lua/plenary.nvim" },
    event = { "BufReadPost", "BufNewFile" },
    opts = {},
    keys = {
      { "<leader>ft", function() Snacks.picker.todo_comments() end, desc = "Find TODOs" },
      { "]t", function() require("todo-comments").jump_next() end, desc = "Next TODO" },
      { "[t", function() require("todo-comments").jump_prev() end, desc = "Previous TODO" },
    },
  },
  -- Jump motion: s, type a couple of characters, then the label shown at the target.
  {
    "folke/flash.nvim",
    event = "VeryLazy",
    opts = {},
    keys = {
      { "s", mode = { "n", "x", "o" }, function() require("flash").jump() end, desc = "Jump" },
      { "S", mode = { "n", "x", "o" }, function() require("flash").treesitter() end, desc = "Select code block" },
    },
  },
  -- Markdown drawn formatted while you edit. :RenderMarkdown toggle shows the raw text.
  {
    "MeanderingProgrammer/render-markdown.nvim",
    dependencies = { "nvim-treesitter/nvim-treesitter" },
    ft = "markdown",
    opts = {},
  },
  -- Color codes such as #ff1a3a are shown in their own color.
  {
    "brenoprata10/nvim-highlight-colors",
    event = { "BufReadPost", "BufNewFile" },
    opts = {},
  },
  -- Language icons for file names (status bar, pickers, diff viewer).
  { "nvim-tree/nvim-web-devicons", lazy = true },
  -- Diff viewer: <leader>gd shows every uncommitted change side by side; q closes it.
  {
    "sindrets/diffview.nvim",
    cmd = { "DiffviewOpen", "DiffviewFileHistory", "DiffviewClose" },
    keys = {
      { "<leader>gd", "<cmd>DiffviewOpen<cr>", desc = "Diff: uncommitted changes" },
      { "<leader>gf", "<cmd>DiffviewFileHistory %<cr>", desc = "Diff: history of this file" },
      { "<leader>gl", "<cmd>DiffviewFileHistory<cr>", desc = "Diff: commit history" },
    },
    opts = function()
      local close = { "n", "q", "<cmd>DiffviewClose<cr>", { desc = "Close the diff viewer" } }
      return {
        enhanced_diff_hl = true,
        keymaps = { view = { close }, file_panel = { close }, file_history_panel = { close } },
      }
    end,
  },
  -- Sticky context: the enclosing function / class line stays at the top while you scroll.
  {
    "nvim-treesitter/nvim-treesitter-context",
    event = { "BufReadPost", "BufNewFile" },
    opts = { max_lines = 3 },
  },
}
