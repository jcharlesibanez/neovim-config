local M = {}
local api = vim.api
local shells = {}

function M.owner(win)
  return vim.w[win].alif_shell_owner or win
end

function M.visible(owner)
  local shell = shells[owner]
  if shell and shell.win and api.nvim_win_is_valid(shell.win) then return shell.win end
end

local function dimensions(owner)
  return api.nvim_win_get_width(owner), api.nvim_win_get_height(owner)
end

local function running(buf)
  local job = vim.bo[buf].channel
  return job > 0 and vim.fn.jobwait({ job }, 0)[1] == -1
end

function M.toggle()
  local win = api.nvim_get_current_win()
  local owner = M.owner(win)
  local visible = M.visible(owner)
  if visible then
    vim.cmd.stopinsert()
    api.nvim_win_close(visible, false)
    api.nvim_set_current_win(owner)
    return
  end
  if api.nvim_win_get_config(owner).relative ~= '' then return end

  local shell = shells[owner] or {}
  shells[owner] = shell
  if shell.buf and api.nvim_buf_is_valid(shell.buf) and not running(shell.buf) then
    api.nvim_buf_delete(shell.buf, { force = true })
    shell.buf = nil
  end
  local needs_job = not (shell.buf and api.nvim_buf_is_valid(shell.buf))
  if needs_job then
    shell.buf = api.nvim_create_buf(true, true)
    vim.bo[shell.buf].bufhidden = 'hide'
  end

  local width, height = dimensions(owner)
  shell.win = api.nvim_open_win(shell.buf, false, {
    relative = 'win', win = owner, row = 0, col = 0,
    width = width, height = height, style = 'minimal', zindex = 45,
  })
  vim.w[shell.win].alif_shell_owner = owner
  -- style = 'minimal' hides the number column; put the hybrid numbers back.
  vim.wo[shell.win].number, vim.wo[shell.win].relativenumber = true, true
  api.nvim_set_current_win(shell.win)
  if needs_job then
    local ok, job = pcall(vim.fn.jobstart, { vim.o.shell }, { term = true })
    if not ok or job <= 0 then
      api.nvim_win_close(shell.win, true)
      api.nvim_buf_delete(shell.buf, { force = true })
      shells[owner] = nil
      api.nvim_set_current_win(owner)
      vim.notify('Could not start the shell: ' .. tostring(job), vim.log.levels.ERROR)
      return
    end
  end
  vim.cmd.startinsert()
end

function M.setup()
  local group = api.nvim_create_augroup('alif.tile_shell', { clear = true })
  api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, {
    group = group, callback = function()
      for owner in pairs(shells) do
        local win = M.visible(owner)
        if win and api.nvim_win_is_valid(owner) then
          local width, height = dimensions(owner)
          if width ~= api.nvim_win_get_width(win) or height ~= api.nvim_win_get_height(win) then
            api.nvim_win_set_config(win, { width = width, height = height })
          end
        end
      end
    end,
  })
  api.nvim_create_autocmd('WinClosed', {
    group = group, callback = function(ev)
      local owner = tonumber(ev.match)
      local shell = shells[owner]
      if not shell then return end
      local win = M.visible(owner)
      shells[owner] = nil
      -- Keep the shell buffer available via :buffer if its tile is closed.
      if win then vim.schedule(function()
        if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
      end) end
    end,
  })
  for _, key in ipairs({ '<C-Space>', '<C-@>' }) do
    vim.keymap.set({ 'n', 't' }, key, M.toggle, { desc = 'Toggle shell in this tile' })
  end
  vim.keymap.set({ 'n', 'i', 't' }, '<F4>', M.toggle, { desc = 'Toggle shell in this tile' })
end

return M
