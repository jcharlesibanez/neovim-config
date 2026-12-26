-- The guide: every key worth knowing, in a popup in the middle of the screen.
-- Open or close it with Ctrl+/ (or <leader>?). j/k move, J/K jump between sections, q closes.
-- When you add or change a key, update SECTIONS.
local M = {}
local api = vim.api
local ns = api.nvim_create_namespace('rose.guide')

local SECTIONS = {
  { 'Moving around', {
    { 's', 'jump: type 1-2 letters, then the label' }, { 'S', 'select a whole code block' },
    { '5j  5k', 'move by the relative line number' }, { 'Ctrl+d  Ctrl+u', 'half a page down / up' },
    { 'gg  G', 'top / bottom of the file' }, { ']t  [t', 'next / previous TODO' },
    { 'Esc', 'clear search highlight' }, { 'Ctrl+/  Space ?', 'open or close this guide' },
  } },
  { 'Find  (Space f)', {
    { 'Space Space', 'smart find' }, { 'Space ff', 'files' }, { 'Space fg', 'search text' },
    { 'Space fb', 'open buffers' }, { 'Space fr', 'recent files' }, { 'Space fp', 'projects' },
    { 'Space ft', 'TODOs' }, { 'Space fh', 'command history' },
  } },
  { 'Code', {
    { 'gd  gD', 'definition / declaration' }, { 'gr  gI  gy', 'references / implementation / type' },
    { 'K', 'documentation' }, { 'Space ca', 'code action' }, { 'Space cr', 'rename' },
    { 'Space cf', 'format' }, { 'Space fs', 'symbols in file' }, { 'Space fd', 'errors and warnings' },
    { ']d  [d', 'next / previous error' }, { 'gcc  gc', 'comment a line / selection' },
    { 'Tab  Enter', 'pick and accept a completion' },
  } },
  { 'Run and build', {
    { 'Space r  F5', 'run this file' }, { 'Space b', 'build' }, { 'Space x', 'build error list' },
    { 'Space ss  sr', 'start / restart website' }, { 'Space sx  so', 'stop / open website' },
  } },
  { 'Debug  (Space d)', {
    { 'Space db  dB', 'breakpoint / with a condition' }, { 'Space dc', 'start or continue' },
    { 'Space do  di  dO', 'step over / into / out' }, { 'Space de', 'inspect a value' },
    { 'Space du', 'show or hide panels' }, { 'Space dt', 'stop' },
  } },
  { 'Files', {
    { 'Space e  F2', 'explorer' }, { 'Space o', 'show this file in the explorer' },
    { 'h j k l', 'in explorer: up a folder, move, open' }, { 'a  r  d', 'in explorer: new, rename, trash' },
    { 'Space w  Ctrl+s', 'save' }, { 'Space qb', 'close this file' },
    { 'Ctrl+p', 'pin file (Harpoon)' }, { 'Space h', 'pinned files menu' },
    { 'Ctrl+1 2 3 4', 'pinned file 1 to 4' },
  } },
  { 'Notes', {
    { ':note', 'write a note for this file (or :note path)' }, { 'Space n', 'expand or minimize the note' },
  } },
  { 'Git', {
    { 'Space gg', 'lazygit' }, { 'Space gh', 'history of this line' }, { 'Space ub', 'blame on the line' },
    { 'Space gd', 'diff of uncommitted changes' }, { 'Space gf  gl', 'history: this file / all commits' },
    { 'Tab  Shift+Tab', 'in diff: next / previous file' }, { '-  q', 'in diff: stage file / close' },
  } },
  { 'Terminal and windows', {
    { 'Space t', 'terminal' }, { 'Ctrl+\\ Ctrl+n', 'leave terminal typing' }, { ':termrestart', 'restart the terminal' },
    { 'Ctrl+w', "Neovim's window commands" }, { 'Space =', 'resize mode' },
  } },
  { 'Sessions and quitting', {
    { 'Space qs', "restore this folder's session" }, { 'Space ql', 'restore the last session' },
    { 'Space qq', 'quit' },
  } },
  { 'Toggles  (Space u)', {
    { 'Space um', 'rendered Markdown' }, { 'Space ui', 'indent guides' }, { 'Space uw', 'line wrap' },
    { 'Space us', 'smooth scrolling' }, { 'Space un', 'past notifications' }, { 'Space uh', 'health check' },
    { 'Space ur', 'make the code rain' },
  } },
  { 'Commands', {
    { ':commands', "every command this config adds" }, { ':focus', 'just the code, with a timer' },
    { ':update', 'pull the latest config' }, { ':versions', 'switch to another release' },
  } },
}

local win

local function close()
  if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  win = nil
end

function M.toggle()
  if win and api.nvim_win_is_valid(win) then return close() end
  if vim.fn.mode() == 'i' then vim.cmd.stopinsert() end
  api.nvim_set_hl(0, 'RoseGuideHead', { fg = '#ff1a3a', bold = true })
  api.nvim_set_hl(0, 'RoseGuideKey', { fg = '#ffd3d7', bold = true })
  api.nvim_set_hl(0, 'RoseGuideLine', { bg = '#2a1a22' })

  local lines, marks, heads = {}, {}, {}
  for _, section in ipairs(SECTIONS) do
    if #lines > 0 then lines[#lines + 1] = '' end
    lines[#lines + 1] = '  ' .. section[1]
    heads[#heads + 1] = #lines
    marks[#marks + 1] = { #lines - 1, 0, #lines[#lines], 'RoseGuideHead' }
    for _, item in ipairs(section[2]) do
      lines[#lines + 1] = ('    %-20s%s'):format(item[1], item[2])
      marks[#marks + 1] = { #lines - 1, 4, 4 + #item[1], 'RoseGuideKey' }
    end
  end

  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, m in ipairs(marks) do api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] }) end
  vim.bo[buf].modifiable, vim.bo[buf].bufhidden, vim.bo[buf].filetype = false, 'wipe', 'roseguide'

  local width = math.max(20, math.min(68, vim.o.columns - 4))
  local height = math.max(5, math.min(#lines, vim.o.lines - 6))
  win = api.nvim_open_win(buf, true, {
    relative = 'editor', width = width, height = height, style = 'minimal', border = 'single', zindex = 60,
    row = math.floor((vim.o.lines - height - 2) / 2), col = math.floor((vim.o.columns - width - 2) / 2),
    title = ' Guide ', title_pos = 'center', footer = ' j/k move · J/K section · q close ', footer_pos = 'center',
  })
  local wo = vim.wo[win][0]
  wo.cursorline, wo.cursorlineopt, wo.wrap, wo.scrolloff = true, 'both', false, 3
  wo.winhighlight = 'CursorLine:RoseGuideLine,NormalFloat:Normal'

  local function map(key, fn) vim.keymap.set('n', key, fn, { buffer = buf, nowait = true }) end
  map('q', close)
  map('<Esc>', close)
  local function section(direction)
    local row, target = api.nvim_win_get_cursor(0)[1], nil
    for _, head in ipairs(heads) do
      if direction > 0 and head > row then target = head break end
      if direction < 0 and head < row then target = head end
    end
    if target then api.nvim_win_set_cursor(0, { target, 0 }) end
  end
  map('J', function() section(1) end)
  map('K', function() section(-1) end)
  api.nvim_create_autocmd('WinLeave', { buffer = buf, once = true, callback = function() vim.schedule(close) end })
end

function M.setup()
  -- Terminals send Ctrl+/ as either of these.
  for _, key in ipairs({ '<C-/>', '<C-_>' }) do vim.keymap.set({ 'n', 'i' }, key, M.toggle, { desc = 'Guide' }) end
  vim.keymap.set('n', '<leader>?', M.toggle, { desc = 'Guide' })
end

return M
