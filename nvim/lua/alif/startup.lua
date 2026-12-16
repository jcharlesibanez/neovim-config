local M = {}
local api = vim.api
local ascii = require('alif.ascii')

local function set_highlights()
  for name, fg in pairs({
    AlifLojiShadow = '#a24c60', AlifLojiMid = '#ed5d79',
    AlifLojiLight = '#ff9da9', AlifLojiBright = '#ffd3d7',
    AlifHomeSelection = '#ffd3d7',
  }) do api.nvim_set_hl(0, name, { fg = fg }) end
end

function M.show(win)
  local buf = api.nvim_win_get_buf(win)
  if not ascii.is_empty(buf) then return end
  local saved = {}
  for _, option in ipairs({ 'number', 'relativenumber', 'cursorline', 'signcolumn', 'foldcolumn' }) do
    saved[option] = vim.wo[win][option]
  end
  vim.wo[win].number, vim.wo[win].relativenumber, vim.wo[win].cursorline = false, false, false
  vim.wo[win].signcolumn, vim.wo[win].foldcolumn = 'no', '0'
  local group = api.nvim_create_augroup('alif.loji.' .. buf, { clear = true })
  api.nvim_create_autocmd({ 'BufWinLeave', 'InsertEnter', 'TextChanged', 'TextChangedI' }, {
    group = group, buffer = buf, once = true, callback = function()
      if api.nvim_win_is_valid(win) then
        for option, value in pairs(saved) do vim.wo[win][option] = value end
      end
      pcall(api.nvim_del_augroup_by_id, group)
    end,
  })
  ascii.show(win, require('alif.loji'), {
    AlifLojiShadow = '.,:;_-', AlifLojiMid = '=+*~^/\\|',
    AlifLojiLight = 'oxO#LJI', AlifLojiBright = '@%&',
  })
end

function M.setup()
  local group = api.nvim_create_augroup('alif.startup', { clear = true })
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = set_highlights })
  set_highlights()
  if vim.v.vim_did_enter == 1 or vim.env.NVIM_REFRESHED == '1' then return end
  if vim.fn.argc() == 1 and vim.fn.isdirectory(vim.fn.argv(0)) == 1 then
    vim.cmd.cd({ args = { vim.fn.fnamemodify(vim.fn.argv(0), ':p') }, mods = { silent = true } })
    vim.cmd('silent argdelete *')
    for _, buf in ipairs(api.nvim_list_bufs()) do
      local name = api.nvim_buf_get_name(buf)
      if name ~= '' and vim.fn.isdirectory(name) == 1 and not vim.bo[buf].modified then
        api.nvim_buf_delete(buf, { force = false })
      end
    end
  elseif vim.fn.argc() ~= 0 then return end
  local stdin = false
  api.nvim_create_autocmd('StdinReadPre', { group = group, once = true, callback = function() stdin = true end })
  api.nvim_create_autocmd('VimEnter', { group = group, once = true, callback = function()
    vim.schedule(function()
      if not stdin and #api.nvim_tabpage_list_wins(0) == 1 then M.show(api.nvim_get_current_win()) end
    end)
  end })
end

return M
