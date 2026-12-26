-- Debugger. <leader>db sets a breakpoint, <leader>dc starts or continues. C and C++ use gdb's
-- built-in adapter (gdb 14+); Python uses debugpy, installed with :MasonInstall debugpy.
return {
  {
    "mfussenegger/nvim-dap",
    dependencies = { "rcarriga/nvim-dap-ui", "nvim-neotest/nvim-nio" },
    keys = {
      { "<leader>db", function() require("dap").toggle_breakpoint() end, desc = "Toggle breakpoint" },
      { "<leader>dB", function() require("dap").set_breakpoint(vim.fn.input("Break when: ")) end, desc = "Conditional breakpoint" },
      { "<leader>dc", function() require("dap").continue() end, desc = "Start / continue debugging" },
      { "<leader>do", function() require("dap").step_over() end, desc = "Step over" },
      { "<leader>di", function() require("dap").step_into() end, desc = "Step into" },
      { "<leader>dO", function() require("dap").step_out() end, desc = "Step out" },
      { "<leader>dt", function() require("dap").terminate() end, desc = "Stop debugging" },
      { "<leader>du", function() require("dapui").toggle() end, desc = "Toggle debugger panels" },
      { "<leader>de", mode = { "n", "x" }, function() require("dapui").eval() end, desc = "Inspect value" },
    },
    config = function()
      local dap, ui = require("dap"), require("dapui")
      ui.setup({ floating = { border = "single" } })
      dap.listeners.before.attach.rose = ui.open
      dap.listeners.before.launch.rose = ui.open
      dap.listeners.before.event_terminated.rose = ui.close
      dap.listeners.before.event_exited.rose = ui.close
      vim.fn.sign_define("DapBreakpoint", { text = "●", texthl = "DiagnosticError" })
      vim.fn.sign_define("DapStopped", { text = "▶", texthl = "DiagnosticWarn", linehl = "Visual" })

      dap.adapters.gdb = { type = "executable", command = "gdb", args = { "--interpreter=dap", "--quiet" } }

      -- A CMake project: ask which program. A lone file: compile it with debug symbols first.
      local function program()
        local file = vim.api.nvim_buf_get_name(0)
        if vim.fs.root(file, "CMakeLists.txt") then
          local path = vim.fn.input("Program to debug: ", vim.fn.getcwd() .. "/", "file")
          return path ~= "" and path or dap.ABORT
        end
        vim.cmd("silent! update")
        local dir = vim.fn.stdpath("cache") .. "/debug"
        vim.fn.mkdir(dir, "p")
        local out = dir .. "/" .. vim.fn.fnamemodify(file, ":t:r")
        local compiler = vim.bo.filetype == "c" and "gcc" or "g++"
        local args = { compiler, "-g", "-O0", file, "-o", out }
        if compiler == "g++" then table.insert(args, 2, "-std=c++20") end
        local result = vim.system(args, { text = true }):wait()
        if result.code ~= 0 then
          vim.notify(result.stderr, vim.log.levels.ERROR)
          return dap.ABORT
        end
        return out
      end
      local native = { { name = "Debug program", type = "gdb", request = "launch", program = program, cwd = "${workspaceFolder}" } }
      dap.configurations.c, dap.configurations.cpp = native, native

      dap.adapters.python = {
        type = "executable",
        command = vim.fn.stdpath("data") .. "/mason/packages/debugpy/venv/bin/python",
        args = { "-m", "debugpy.adapter" },
      }
      dap.configurations.python = { {
        name = "Debug this file", type = "python", request = "launch", program = "${file}", console = "integratedTerminal",
        pythonPath = function() return require("rose.workbench").python(vim.fn.getcwd()) end,
      } }
    end,
  },
}
