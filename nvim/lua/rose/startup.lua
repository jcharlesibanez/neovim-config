local M = {}
local api = vim.api
local ascii = require('rose.ascii')

local function set_highlights()
  for name, fg in pairs({
    RoseAccentShadow = '#a24c60', RoseAccentMid = '#ed5d79',
    RoseAccentLight = '#ff9da9', RoseAccentBright = '#ffd3d7',
    RoseHomeSelection = '#ffd3d7',
  }) do api.nvim_set_hl(0, name, { fg = fg }) end
  api.nvim_set_hl(0, 'RoseHiddenCursor', { blend = 100, nocombine = true }) -- blend 100 hides the cursor
end

-- No cursor on the home screen. Floats, the command line and insert mode still have one.
local saved_cursor
local function hide_cursor()
  if saved_cursor then return end
  saved_cursor = vim.o.guicursor
  vim.o.guicursor = 'n-v-o-sm:block-RoseHiddenCursor,i-ci-ve:ver25-CursorInsert,c:ver25,r-cr:hor20'
end
local function show_cursor()
  if not saved_cursor then return end
  vim.o.guicursor, saved_cursor = saved_cursor, nil
end

local ACTIONS = {
  f = function() Snacks.picker.files() end,
  r = function() Snacks.picker.recent() end,
  g = function() Snacks.picker.grep() end,
  p = function() Snacks.picker.projects() end,
  s = function() require('persistence').load() end,
  n = function() vim.cmd.startinsert() end,
  c = function() Snacks.picker.files({ cwd = vim.fn.stdpath('config') }) end,
  h = function() vim.cmd('tab checkhealth rose') end, -- its own tab: q returns here
  ['?'] = function() require('rose.guide').toggle() end,
  q = function() vim.cmd('confirm qa') end,
}

function M.show(win)
  local buf = api.nvim_win_get_buf(win)
  -- Showing twice would save the hidden settings as the ones to restore.
  if not ascii.is_empty(buf) or vim.b[buf].rose_empty then return end
  vim.b[buf].rose_empty = true
  local saved = {}
  for _, option in ipairs({ 'number', 'relativenumber', 'cursorline', 'signcolumn', 'foldcolumn' }) do
    saved[option] = vim.wo[win][0][option]
  end
  local wo = vim.wo[win][0] -- [0]: this buffer only, so files opened next keep their line numbers
  wo.number, wo.relativenumber, wo.cursorline = false, false, false
  wo.signcolumn, wo.foldcolumn = 'no', '0'
  local group = api.nvim_create_augroup('rose.empty.' .. buf, { clear = true })
  for key, action in pairs(ACTIONS) do
    vim.keymap.set('n', key, action, { buffer = buf, nowait = true, desc = 'Home screen' })
  end
  local function restore()
    show_cursor()
    for key in pairs(ACTIONS) do pcall(vim.keymap.del, 'n', key, { buffer = buf }) end
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      for option, value in pairs(saved) do vim.wo[win][0][option] = value end
    end
    if api.nvim_buf_is_valid(buf) then vim.b[buf].rose_empty = nil end
    pcall(api.nvim_del_augroup_by_id, group)
  end
  -- Not buffer-local autocmds: the first file you open reuses this empty buffer, and Neovim
  -- drops the buffer's own autocmds when it does.
  api.nvim_create_autocmd({ 'BufWinLeave', 'BufReadPre', 'BufNewFile', 'BufFilePost', 'InsertEnter', 'TextChanged', 'TextChangedI' }, {
    group = group, callback = function(ev) if ev.buf == buf then restore() end end,
  })
  api.nvim_create_autocmd({ 'BufEnter', 'WinEnter' }, {
    group = group, callback = function() if api.nvim_get_current_buf() == buf then hide_cursor() end end,
  })
  api.nvim_create_autocmd({ 'BufLeave', 'WinLeave', 'VimLeavePre' }, {
    group = group, callback = function() if api.nvim_get_current_buf() == buf then show_cursor() end end,
  })
  if api.nvim_get_current_buf() == buf then hide_cursor() end
  require('rose.life').show(win) -- Game of Life in empty windows; see rose/life.lua
end

function M.setup()
  local group = api.nvim_create_augroup('rose.startup', { clear = true })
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
