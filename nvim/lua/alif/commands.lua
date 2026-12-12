-- :commands — every command this config adds to Neovim, on a translucent black layer over
-- the screen, in yellow. Any key closes it. (The tutor's own /tutor commands are listed by
-- /tutor help inside the tutor.) Add new commands to LIST below.
local M = {}
local api = vim.api

local LIST = {
  { 'Study', {
    { ':studymode', 'study mode: errors, diagram and tutor all on, or all off' },
    { ':diagram  :diag', 'the diagram, on or off: C++ memory, or Arche reasoning in .arc files' },
    { ':diag given|forget|why ATOM', 'Arche: add or drop a given, or explain any fact' },
    { ':timeline', 'replay the program step by step in the diagram' },
    { ':diag export [gif]', 'save the diagram as a PNG, or the replay as a GIF' },
    { ':errs', 'show or hide inline errors' },
    { ':focus [min|off]', 'just the code, with a breathing ا Pomodoro timer' },
    { ':tutor', 'the local Qwen tutor (/tutor help inside it lists its commands)' },
  } },
  { 'Code', {
    { ':run', 'run the current file (CMake projects build and run)' },
    { ':build', 'build the CMake project, errors in the quickfix list' },
    { ':start  :stop  :web', 'website: start or restart it, stop it, open it' },
    { ':lazygit', 'open lazygit' },
    { ':AITrace  :AIHistory', 'Enter traces a line, or Space gh for the current line' },
    { ':AISession [topic]', 'browse records or start one · :AITurn adds a turn' },
    { ':AILink [turn]', 'copy Git trailers to register a' },
    { ':termrestart', 'restart the <leader>t terminal' },
  } },
  { 'Quran', {
    { ':quran', 'open the Quran home screen' },
    { ':quran 2:255', 'jump to a verse by surah and verse number' },
    { ':quran juz 30', 'jump to a juz' },
    { ':quran page 604', 'jump to a page in the verse reader' },
    { ':mushaf [page]', 'open the printed mushaf, optionally at a page' },
    { ':home', 'return to Quran home from the reader or mushaf' },
  } },
  { 'Config', {
    { ':update  :upgrade', 'pull the latest config from GitHub' },
    { ':refresh', 'restart Neovim with the latest config, keeping your layout' },
    { ':versions', 'switch to an earlier release of the config, or back (latest)' },
    { ':SmoothScroll', 'smooth scrolling on or off' },
    { ':commands', 'this list' },
  } },
  { 'Fun', {
    { ':music [pause|next|prev|off]', 'Spotify, with a now-playing badge (macOS)' },
    { ':Pause  :Unpause  :Prev', 'Spotify shortcuts' },
    { ':asmr [1-5|off]', 'mechanical keyboard sounds' },
    { ':rain  :life', 'make the code rain, or play the game of life' },
  } },
}

local function set_hl()
  local hl = function(n, spec) api.nvim_set_hl(0, n, spec) end
  hl('CmdsBg', { bg = '#000000', fg = '#fff1a8' })
  hl('CmdsTitle', { fg = '#ffd93d', bold = true, bg = '#000000' })
  hl('CmdsGroup', { fg = '#b89a2a', bold = true, bg = '#000000' })
  hl('CmdsName', { fg = '#ffd93d', bold = true, bg = '#000000' })
  hl('CmdsDesc', { fg = '#fff1a8', bg = '#000000' })
  hl('CmdsHint', { fg = '#8a7a3a', italic = true, bg = '#000000' })
end

function M.show()
  set_hl()
  local W, H = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local namew = 0
  for _, g in ipairs(LIST) do
    for _, c in ipairs(g[2]) do namew = math.max(namew, vim.fn.strdisplaywidth(c[1])) end
  end
  local descw = 0
  for _, g in ipairs(LIST) do
    for _, c in ipairs(g[2]) do descw = math.max(descw, vim.fn.strdisplaywidth(c[2])) end
  end
  local blockw = math.min(W - 4, namew + 3 + descw)

  -- the text, centered
  local rows = { { { 'Alif commands', 'CmdsTitle' } }, {} }
  for gi, g in ipairs(LIST) do
    rows[#rows + 1] = { { g[1]:upper(), 'CmdsGroup' } }
    for _, c in ipairs(g[2]) do
      local pad = string.rep(' ', namew - vim.fn.strdisplaywidth(c[1]) + 3)
      local desc = c[2]
      local room = blockw - namew - 3
      if vim.fn.strdisplaywidth(desc) > room then desc = vim.fn.strcharpart(desc, 0, room - 1) .. '…' end
      rows[#rows + 1] = { { c[1], 'CmdsName' }, { pad }, { desc, 'CmdsDesc' } }
    end
    if gi < #LIST then rows[#rows + 1] = {} end
  end
  rows[#rows + 1] = {}
  rows[#rows + 1] = { { 'any key closes this', 'CmdsHint' } }

  -- In a see-through window, blank cells show the text underneath. The block the list sits in
  -- uses no-break spaces instead, so it's solid there and see-through everywhere else.
  local NB = '\194\160'
  local function solid(str) return (str:gsub(' ', NB)) end
  local top = math.max(0, math.floor((H - #rows) / 2) - 1)
  local left = math.max(0, math.floor((W - blockw) / 2) - 2)
  local lines, marks = {}, {}
  for _ = 1, H do lines[#lines + 1] = '' end
  for i = 0, #rows + 1 do -- one solid row of margin above and below
    local row, r = top + i, rows[i] or {}
    if row < H then
      local text, col, w = string.rep(' ', left) .. NB .. NB, left + 2 * #NB, 0
      for _, piece in ipairs(r) do
        local t = solid(piece[1])
        if piece[2] then marks[#marks + 1] = { row, col, col + #t, piece[2] } end
        text = text .. t
        col = col + #t
        w = w + vim.fn.strdisplaywidth(piece[1])
      end
      lines[row + 1] = text .. string.rep(NB, math.max(0, blockw - w + 2))
    end
  end

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ns = api.nvim_create_namespace('dream_commands')
  for _, m in ipairs(marks) do api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] }) end
  vim.bo[buf].modifiable = false
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor', row = 0, col = 0, width = W, height = H,
    style = 'minimal', border = 'none', zindex = 250, focusable = true,
  })
  vim.wo[win].winhighlight = 'Normal:CmdsBg,NormalFloat:CmdsBg,EndOfBuffer:CmdsBg'
  vim.wo[win].winblend = 30 -- the screen shows through, darkened
  vim.wo[win].cursorline = false
  -- hide the cursor while it's up
  local gc = vim.o.guicursor
  api.nvim_set_hl(0, 'CmdsHiddenCursor', { blend = 100, nocombine = true })
  vim.o.guicursor = 'a:CmdsHiddenCursor'
  vim.cmd.redraw()
  pcall(vim.fn.getcharstr)
  vim.o.guicursor = gc
  if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
end

function M.setup()
  api.nvim_create_user_command('Commands', M.show, { desc = 'Every command this config adds' })
  vim.cmd([[cnoreabbrev <expr> commands getcmdtype() == ':' && getcmdline() ==# 'commands' ? 'Commands' : 'commands']])
end

return M
