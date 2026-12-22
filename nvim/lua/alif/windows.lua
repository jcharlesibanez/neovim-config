-- Jump between windows by number, counted left to right (top to bottom within a column).
-- Ctrl+1 … Ctrl+9 jump straight to one, including while typing an Ex command;
-- Ctrl+L moves to the next one, wrapping around.
--
-- Ctrl+number needs a terminal that can send it (Ghostty and kitty can; plain Terminal.app can't).
local M = {}
local shell = require('alif.shell')

-- Set by init.lua: the open Claude Code panel (a floating window, so it needs counting
-- explicitly) and a hook that runs before each jump.
M.agent_win = function() return nil end
M.on_jump = function(from, to) end

local function filetype(win) return vim.bo[vim.api.nvim_win_get_buf(win)].filetype end

-- The windows you can jump to, including shell panels over the tiled workspace.
function M.list()
  local agent = M.agent_win()
  local found = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if shell.owner(win) == win then
      local cfg, ft = vim.api.nvim_win_get_config(win), filetype(win)
      -- The explorer's list floats inside its sidebar, so it's counted by type, not by layout.
      local explorer_list = ft == 'snacks_picker_list'
      local explorer_part = ft:match('^snacks_') and not explorer_list
      local terminal = vim.bo[vim.api.nvim_win_get_buf(win)].buftype == 'terminal' and cfg.focusable
      if not explorer_part and (cfg.relative == '' or win == agent or explorer_list or terminal) then
        local pos = vim.api.nvim_win_get_position(win)
        table.insert(found, { win = shell.visible(win) or win, row = pos[1], col = pos[2] })
      end
    end
  end
  table.sort(found, function(a, b)
    if a.col ~= b.col then return a.col < b.col end
    if a.row ~= b.row then return a.row < b.row end
    return a.win < b.win
  end)
  return vim.tbl_map(function(x) return x.win end, found)
end

local labels = { memdiag = 'Diagram', tutor = 'Tutor', tutorcomposer = 'Tutor input' }
local label_bar = '%<%{v:lua.require\'alif.windows\'.label()}'

-- A winbar's expression runs in the window it is drawn for.
function M.label(number_only)
  local win = vim.api.nvim_get_current_win()
  local index = vim.fn.index(M.list(), win) + 1
  if index == 0 then return '' end
  local prefix = (' [%d] '):format(index)
  if number_only then return prefix end
  local buf = vim.api.nvim_win_get_buf(win)
  local name = vim.b[buf].alif_window_label or labels[vim.bo[buf].filetype]
  if not name then
    if vim.bo[buf].buftype == 'terminal' then
      local title = vim.b[buf].term_title
      name = title and title ~= '' and ('Terminal · ' .. title) or 'Terminal'
    elseif vim.bo[buf].buftype == 'quickfix' then
      name = 'Quickfix'
    else
      local path = vim.api.nvim_buf_get_name(buf)
      name = path ~= '' and vim.fn.fnamemodify(path, ':t')
        or (require('alif.ascii').is_empty(buf) and 'Empty' or 'Untitled')
    end
  end
  return prefix .. name
end

local function refresh_labels()
  local wins = M.list()
  for _, win in ipairs(wins) do
    local wo = vim.wo[win]
    if wo.winbar == '' or wo.winbar == label_bar then
      local buf = vim.api.nvim_win_get_buf(win)
      local lone_empty = #wins == 1 and require('alif.ascii').is_empty(buf)
      -- The Quran reader and mushaf go without the label.
      local bare = lone_empty or vim.bo[buf].filetype == 'quran'
      local bar = bare and '' or label_bar
      if wo.winbar ~= bar then wo.winbar = bar end
    end
  end
end

function M.go(win)
  local from = vim.api.nvim_get_current_win()
  if not win or win == from then return end
  M.on_jump(from, win)
  if vim.api.nvim_get_mode().mode:sub(1, 1) == 'i' then vim.cmd.stopinsert() end
  vim.api.nvim_set_current_win(win)
  -- Terminals (Claude Code, :ToggleTerm) start ready to type.
  if vim.fn.getcmdtype() == '' and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == 'terminal' then
    vim.cmd.startinsert()
  end
end

function M.jump(n) M.go(M.list()[n]) end

function M.next()
  local wins, cur = M.list(), vim.api.nvim_get_current_win()
  if #wins == 0 then return end
  for i, win in ipairs(wins) do
    if win == cur then return M.go(wins[i % #wins + 1]) end
  end
  M.go(wins[1]) -- somewhere not in the list (e.g. the explorer's search box): start at 1
end

function M.split_direction(win)
  win = win or vim.api.nvim_get_current_win()
  -- Terminal cells are taller than they are wide; compensate before comparing shapes.
  return vim.api.nvim_win_get_width(win) >= vim.api.nvim_win_get_height(win) * 2.4 and 'right' or 'below'
end

function M.open_buffer(buf, enter, win)
  win = shell.owner(win or vim.api.nvim_get_current_win())
  return vim.api.nvim_open_win(buf, enter, { split = M.split_direction(win), win = win })
end

function M.new()
  local win = vim.api.nvim_get_current_win()
  if shell.owner(win) ~= win then vim.api.nvim_set_current_win(shell.owner(win)) end
  vim.cmd(M.split_direction() == 'right' and 'vnew' or 'new')
  require('alif.startup').show(vim.api.nvim_get_current_win())
end

function M.close()
  local buf = vim.api.nvim_get_current_buf()
  local last = #vim.api.nvim_tabpage_list_wins(0) == 1
  if vim.bo[buf].buftype == 'terminal' and vim.bo[buf].channel > 0
      and vim.fn.jobwait({ vim.bo[buf].channel }, 0)[1] == -1 then
    if vim.fn.confirm('This terminal is still running. Close its window?', '&Close\n&Cancel', 2) ~= 1 then return end
  end
  if vim.bo[buf].modified and vim.bo[buf].buftype ~= 'terminal' then
    local choice = vim.fn.confirm('Save changes before closing?', '&Save\n&Discard\n&Cancel', 3)
    if choice == 1 then
      local ok = pcall(vim.cmd.write)
      if not ok or vim.bo[buf].modified then return end
    elseif choice == 2 then
      vim.bo[buf].modified = false
    else return end
  end
  -- :confirm quit also checks other unsaved buffers when closing the last window.
  if last then vim.cmd('confirm quit') else vim.cmd.close() end
end

function M.setup()
  shell.setup()
  if vim.fn.has('linux') == 0 then
    local group = vim.api.nvim_create_augroup('alif.window_labels', { clear = true })
    vim.api.nvim_create_autocmd({ 'VimEnter', 'WinNew', 'WinClosed', 'TabEnter', 'BufWinEnter', 'TermOpen',
      'InsertEnter', 'TextChanged' }, {
      group = group, callback = function() vim.schedule(refresh_labels) end,
    })
  end
  for n = 1, 9 do
    vim.keymap.set({ 'i', 't', 'x' }, ('<C-%d>'):format(n), function() M.jump(n) end,
      { desc = ('Go to window %d (left to right)'):format(n) })
    vim.keymap.set('c', ('<C-%d>'):format(n), function()
      if vim.fn.getcmdtype() == ':' then M.jump(n) end
    end, { desc = ('Target window %d for this command'):format(n) })
  end
  vim.keymap.set('c', '<C-l>', function()
    if vim.fn.getcmdtype() ~= ':' then return '<C-l>' end
    return "<Cmd>lua require('alif.windows').next()<CR>"
  end, { expr = true, desc = 'Target the next window for this command' })
  for _, mode in ipairs({ 'i', 'x', 't' }) do
    vim.keymap.set(mode, '<C-q>', M.new, { desc = 'New window' })
    vim.keymap.set(mode, '<C-c>', M.close, { desc = 'Close window' })
    vim.keymap.set(mode, '<C-l>', M.next, { desc = 'Next window' })
  end
  -- Normal-mode Tab prefixes window actions; Insert-mode Tab keeps indentation and completion.
  vim.keymap.set('n', '<Tab>q', M.new, { desc = 'New window' })
  vim.keymap.set('n', '<Tab>c', M.close, { desc = 'Close window' })
  vim.keymap.set('n', '<Tab>l', M.next, { desc = 'Next window' })
  for n = 1, 9 do
    vim.keymap.set('n', ('<Tab>%d'):format(n), function() M.jump(n) end,
      { desc = ('Go to window %d (left to right)'):format(n) })
  end
end

return M
