local M = {}
local api = vim.api
local helper = vim.fn.stdpath("config") .. "/scripts/ai_sessions.py"

local function warn(message)
  vim.notify(message, vim.log.levels.WARN, { title = "AI sessions" })
end

local function project()
  local root = vim.b.ai_root or vim.fs.root(0, ".git")
  if not root then warn("Open a file inside a Git project.") end
  return root
end

local function request(root, data, callback)
  data.literals = vim.g.ai_session_redact or {}
  local opts = { cwd = root, stdin = vim.json.encode(data), text = true }
  local function result(res)
    local ok, value = pcall(vim.json.decode, res.stdout or "")
    if not ok then return warn("Session helper failed. Check Python 3 and Git.") end
    if type(value) == "table" and value.error then return warn(value.error) end
    return value
  end
  local cmd = { "python3", "-I", helper }
  if callback then
    vim.system(cmd, opts, vim.schedule_wrap(function(res)
      local value = result(res)
      callback(value)
    end))
  else
    return result(vim.system(cmd, opts):wait())
  end
end

local function lines(text)
  return vim.split(text:gsub("\n$", ""), "\n", { plain = true })
end

local function panel(root, title, content, editable)
  local buf = api.nvim_create_buf(false, true)
  vim.b[buf].ai_root = root
  local bo = vim.bo[buf]
  bo.bufhidden = "wipe"
  bo.swapfile, bo.undofile, bo.modeline = false, false, false
  bo.undolevels = -1
  if editable then bo.buftype = "acwrite" end
  api.nvim_buf_set_name(buf, "ai-session://" .. buf .. "/" .. title)
  api.nvim_buf_set_lines(buf, 0, -1, false, content)
  bo.modified, bo.modifiable = false, editable or false
  vim.cmd("botright vsplit")
  api.nvim_win_set_buf(0, buf)
  vim.wo.wrap, vim.wo.linebreak, vim.wo.cursorline = true, true, true
  vim.wo.number, vim.wo.relativenumber, vim.wo.signcolumn = false, false, "no"
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, desc = "Close session panel" })
  return buf
end

local function details(root, version)
  local out = { "# " .. version.subject, version.date .. "  ·  " .. version.sha:sub(1, 12), "", "## Line changes" }
  vim.list_extend(out, version.patch)
  if #version.records == 0 then
    table.insert(out, "No AI-Session trailer in this commit.")
  end
  for _, path in ipairs(version.records) do
    local text = request(root, { action = "read", path = path, sha = version.sha })
    table.insert(out, "")
    table.insert(out, "## " .. path)
    if text then
      local turns, selected = lines(text), {}
      local include = false
      for _, line in ipairs(turns) do
        local num = line:match("^### (%d+)%.")
        if num then include = vim.tbl_contains(version.turns, num) end
        if include then table.insert(selected, line) end
      end
      if #selected == 0 then table.insert(out, "Commit record · specific turn unknown") end
      vim.list_extend(out, #selected > 0 and selected or turns)
    else
      table.insert(out, "Record unavailable at this commit.")
    end
  end
  local buf = panel(root, "interaction", out)
  vim.bo[buf].filetype = "markdown"
  vim.wo.conceallevel = 0
end

function M.history()
  local root = project()
  if not root then return end
  local path = vim.fs.relpath(root, api.nvim_buf_get_name(0))
  if not path or vim.bo.buftype ~= "" then return warn("Choose a tracked source file.") end
  local source = api.nvim_buf_get_lines(0, 0, -1, false)
  local row = api.nvim_win_get_cursor(0)[1]
  local data = table.concat(source, vim.bo.fileformat == "dos" and "\r\n" or "\n")
  if vim.bo.endofline then data = data .. (vim.bo.fileformat == "dos" and "\r\n" or "\n") end
  local buf = panel(root, "history", { "Reading Git history…" })
  request(root, { action = "history", source = data, line = row, path = path }, function(versions)
    if not api.nvim_buf_is_valid(buf) then return end
    if not versions then
      api.nvim_buf_delete(buf, { force = true })
      return
    end
    local out = { "# " .. path .. " · " .. row, "Enter  interaction    q  close", "" }
    local rows = {}
    for i, v in ipairs(versions) do
      local label = #v.records > 0 and "● " or "○ "
      table.insert(out, label .. v.date .. "  " .. v.sha:sub(1, 8) .. "  " .. v.subject)
      rows[i] = #out
      for _, line in ipairs(v.patch) do
        if line:match("^[+-]") then table.insert(out, line) end
      end
      table.insert(out, "")
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, out)
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = "diff"
    local win = vim.fn.bufwinid(buf)
    if win ~= -1 then api.nvim_win_set_cursor(win, { rows[1], 0 }) end
    vim.keymap.set("n", "<CR>", function()
      local pos = api.nvim_win_get_cursor(0)[1]
      for i = #rows, 1, -1 do
        if pos >= rows[i] then return details(root, versions[i]) end
      end
    end, { buffer = buf, desc = "Show commit interaction" })
  end)
end

local function turn(number, path)
  return { "", "### " .. number .. ". <title>", "", "**Asked:**", "> <reviewed prompt>", "",
    "**Did:** <changes and tests>", "", "**Why:** <reason and alternatives>", "",
    "**Code:** `" .. (path or "file") .. "`, `function`" }
end

local function edit(root, path, source)
  local record = request(root, { action = "open", path = path })
  if not record then return end
  local content = lines(record.text)
  if record.revision == "" then
    content = { "# " .. path:match("^.ai%-sessions/%d+%-%d+%-%d+%-(.*)%.md$"):gsub("-", " "), "",
      "Date: " .. os.date("%Y-%m-%d") .. " · Agent: <harness and model>", "",
      "## Summary", "<request, work and remaining tasks>", "", "## Conversation" }
    vim.list_extend(content, turn(1, source))
  end
  local buf = panel(root, path, content, true)
  vim.bo[buf].filetype = "markdown"
  api.nvim_buf_create_user_command(buf, "AITurn", function()
    local n = 0
    for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
      n = math.max(n, tonumber(line:match("^### (%d+)%.")) or 0)
    end
    api.nvim_buf_set_lines(buf, -1, -1, false, turn(n + 1, source))
    vim.cmd("normal! G")
  end, {})
  api.nvim_create_autocmd("BufWriteCmd", { buffer = buf, callback = function()
    local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
    local saved = request(root, { action = "save", path = path, text = text, revision = record.revision })
    if not saved then return end
    if saved.review then
      api.nvim_buf_set_lines(buf, 0, -1, false, lines(saved.review))
      return warn("Redacted possible private data. Review and :write again. Nothing saved.")
    end
    record.revision = saved.revision
    vim.bo[buf].modified = false
    vim.notify("Saved " .. path)
  end })
  vim.notify("Review private details before :write · :AITurn adds an exchange · undo disabled")
end

local function choose(root, callback)
  local files = request(root, { action = "list" })
  if not files then return end
  if #files == 0 then return warn("Use :AISession short-topic to start a record.") end
  vim.ui.select(files, { prompt = "Project sessions" }, function(path)
    if path then callback(path) end
  end)
end

function M.setup()
  api.nvim_create_user_command("AISession", function(opts)
    local root = project()
    if not root then return end
    local source = vim.fs.relpath(root, api.nvim_buf_get_name(0))
    if opts.args == "" then return choose(root, function(path) edit(root, path, source) end) end
    if not opts.args:match("^[%w_-]+$") then return warn("Use a public topic such as fix-search.") end
    edit(root, ".ai-sessions/" .. os.date("%Y-%m-%d-") .. opts.args .. ".md", source)
  end, { nargs = "?" })
  api.nvim_create_user_command("AILink", function(opts)
    local root = project()
    if not root then return end
    if opts.args ~= "" and not opts.args:match("^%d+$") then return warn("Expected a turn number.") end
    choose(root, function(path)
      if not request(root, { action = "link", path = path, turn = opts.args }) then return end
      local trailer = "AI-Session: " .. path
      if opts.args ~= "" then trailer = "AI-Turn: " .. opts.args .. "\n" .. trailer end
      vim.fn.setreg("a", trailer, "l")
      vim.notify('Trailers in register a · paste with "ap at the end of the commit message')
    end)
  end, { nargs = "?" })
  api.nvim_create_user_command("AIHistory", M.history, {})
  vim.keymap.set("n", "<leader>gh", M.history, { desc = "Git line history and prompts" })
  api.nvim_create_user_command("AITrace", function()
    if vim.bo.buftype ~= "" or not project() then return end
    local row = api.nvim_win_get_cursor(0)
    local ft = vim.bo.filetype
    local origin = api.nvim_get_current_win()
    local buf = api.nvim_create_buf(false, true)
    local source = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(buf, 0, -1, false, api.nvim_buf_get_lines(source, 0, -1, false))
    local tick = api.nvim_buf_get_changedtick(source)
    vim.cmd("tab split")
    api.nvim_win_set_buf(0, buf)
    vim.bo[buf].bufhidden, vim.bo[buf].modifiable = "wipe", false
    vim.bo[buf].filetype = ft
    api.nvim_win_set_cursor(0, row)
    vim.keymap.set("n", "q", "<cmd>tabclose<cr>", { buffer = buf })
    vim.keymap.set("n", "<CR>", function()
      local pos = api.nvim_win_get_cursor(0)
      vim.cmd("tabclose")
      if not api.nvim_win_is_valid(origin) or api.nvim_win_get_buf(origin) ~= source
        or api.nvim_buf_get_changedtick(source) ~= tick then return warn("Source changed. Reopen :AITrace.") end
      api.nvim_set_current_win(origin)
      api.nvim_win_set_cursor(0, pos)
      M.history()
    end, { buffer = buf })
    vim.notify("Enter traces this line · q closes")
  end, {})
end

return M
