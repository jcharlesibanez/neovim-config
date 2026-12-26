return {
  -- Command line, search and messages in popups. Notifications stay with snacks.
  {
    "folke/noice.nvim",
    dependencies = { "MunifTanjim/nui.nvim" },
    event = "VeryLazy",
    opts = {
      notify = { enabled = false },
      lsp = {
        override = {
          ["vim.lsp.util.convert_input_to_markdown_lines"] = true,
          ["vim.lsp.util.stylize_markdown"] = true,
          ["cmp.entry.get_documentation"] = true,
        },
      },
      presets = { long_message_to_split = true, lsp_doc_border = true },
      views = {
        cmdline_popup = { position = { row = "35%", col = "50%" }, size = { width = 64, height = "auto" }, border = { style = "single" } },
        popupmenu = { border = { style = "single" } },
        confirm = { border = { style = "single" } },
        hover = { border = { style = "single" } },
      },
    },
  },
  -- Sessions: the open files and layout are saved per folder on quit.
  -- Restore from the home screen (s) or with <leader>qs.
  {
    "folke/persistence.nvim",
    lazy = false,
    opts = {},
    keys = {
      { "<leader>qs", function() require("persistence").load() end, desc = "Restore this folder's session" },
      { "<leader>ql", function() require("persistence").load({ last = true }) end, desc = "Restore last session" },
    },
  },
}
