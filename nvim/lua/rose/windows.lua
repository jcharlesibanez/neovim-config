-- Where the config's own panels (tutor, diagram, Quran, :commands) open, and how they close.
-- There are no window shortcuts here; Neovim's built-in Ctrl+W commands still work.
local M = {}

function M.split_direction(win)
  win = win or vim.api.nvim_get_current_win()
  -- Terminal cells are taller than they are wide; compensate before comparing shapes.
  return vim.api.nvim_win_get_width(win) >= vim.api.nvim_win_get_height(win) * 2.4 and 'right' or 'below'
end

function M.open_buffer(buf, enter, win)
  win = win or vim.api.nvim_get_current_win()
  return vim.api.nvim_open_win(buf, enter, { split = M.split_direction(win), win = win })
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

return M
