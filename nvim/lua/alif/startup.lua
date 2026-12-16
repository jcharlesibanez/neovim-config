local M = {}
local api = vim.api
local ascii = require('alif.ascii')

local function cd(path)
  vim.cmd.cd(vim.fn.fnameescape(path))
end

local function set_highlights()
  local palette = {
    AlifLojiShadow = '#a24c60',
    AlifLojiMid = '#ed5d79',
    AlifLojiLight = '#ff9da9',
    AlifLojiBright = '#ffd3d7',
  }
  for name, fg in pairs(palette) do api.nvim_set_hl(0, name, { fg = fg }) end
  api.nvim_set_hl(0, 'AlifHomeSelection', { fg = '#ffd3d7', bg = '#28151d', bold = true })
end

local function show_art(win)
  ascii.show(win, require('alif.loji'), {
    AlifLojiShadow = '.,:;_-',
    AlifLojiMid = '=+*~^/\\|',
    AlifLojiLight = 'oxO#LJI',
    AlifLojiBright = '@%&',
  })
end

local function open_directory(win, path, back)
  local opts = {
    cwd = path,
    on_show = function(picker)
      require('alif.clearpicker').apply(picker)
      show_art(win)
    end,
  }
  if back then
    opts.win = { list = { keys = { h = { 'startup_back', desc = 'Collapse folder / return home at root' } } } }
    opts.actions = {
      startup_back = function(picker, item)
        if item and item.file == path and api.nvim_win_is_valid(win)
            and ascii.is_empty(api.nvim_win_get_buf(win)) then
          picker:close()
          back(win)
        else
          picker:action('explorer_close')
        end
      end,
    }
  end
  Snacks.explorer(opts)
end

local function open_home(win, home, selected, hidden)
  local editor = api.nvim_win_get_buf(win)
  require('alif.home').open(win, home, {
    selected = selected,
    hidden = hidden,
    confirm = function(target_win, name, show_hidden)
      local previous_dir = vim.fn.getcwd()
      local ok, err = pcall(cd, vim.fs.joinpath(home, name))
      if not ok then
        vim.notify(tostring(err), vim.log.levels.WARN, { title = 'Open folder' })
        return false
      end
      if not api.nvim_buf_is_valid(editor) or not ascii.is_empty(editor) then
        editor = api.nvim_create_buf(true, false)
      end
      api.nvim_win_set_buf(target_win, editor)
      open_directory(target_win, vim.fn.getcwd(), function(main)
        pcall(cd, previous_dir)
        open_home(main, home, name, show_hidden)
      end)
      return true
    end,
  })
end

function M.setup()
  if vim.v.vim_did_enter == 1 or vim.env.NVIM_REFRESHED == '1' then return end
  local argc, directory = vim.fn.argc(), false
  if argc == 1 and vim.fn.isdirectory(vim.fn.argv(0)) == 1 then
    -- Consume the directory arg before netrw or Snacks tries to load it as a buffer.
    cd(vim.fn.fnamemodify(vim.fn.argv(0), ':p'))
    vim.cmd('argdelete *')
    for _, buf in ipairs(api.nvim_list_bufs()) do
      local name = api.nvim_buf_get_name(buf)
      if name ~= '' and vim.fn.isdirectory(name) == 1 and not vim.bo[buf].modified then
        api.nvim_buf_delete(buf, { force = false })
      end
    end
    directory = true
  elseif argc ~= 0 then
    return
  end

  local group = api.nvim_create_augroup('alif.startup', { clear = true })
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = set_highlights })
  set_highlights()
  local stdin = false
  api.nvim_create_autocmd('StdinReadPre', {
    group = group, once = true, callback = function() stdin = true end,
  })
  api.nvim_create_autocmd('VimEnter', {
    group = group, once = true, callback = function()
      vim.schedule(function()
        local win = api.nvim_get_current_win()
        if stdin or #api.nvim_tabpage_list_wins(0) ~= 1 or not ascii.is_empty(api.nvim_win_get_buf(win)) then return end
        if directory then
          -- The explorer stays closed until F2 / <leader>e: .ai-sessions/2026-12-15-explorer-closed-at-startup.md, section 1.
          show_art(win)
        elseif #api.nvim_list_uis() > 0 then
          open_home(win, vim.uv.os_homedir())
        end
      end)
    end,
  })
end

return M
