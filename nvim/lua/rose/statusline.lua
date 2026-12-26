-- One status line across the bottom: mode, git branch and changes, file, the Harpoon pins in
-- the middle, then diagnostics, language server, filetype and position.
local M = {}
local api = vim.api

local MODES = {
  n = { 'NORMAL', '#ff1a3a' }, i = { 'INSERT', '#9ccc7a' }, v = { 'VISUAL', '#b5e3ff' },
  V = { 'V-LINE', '#b5e3ff' }, ['\22'] = { 'V-BLOCK', '#b5e3ff' }, s = { 'SELECT', '#b5e3ff' },
  R = { 'REPLACE', '#ff4f8b' }, c = { 'COMMAND', '#5fd4c4' }, t = { 'TERMINAL', '#d0b8b8' },
}
local BG = '#160e14'

-- Nerd Font icons, written as escapes so editors and tools can't silently drop them.
local MODE_ICONS = {
  NORMAL = '\u{e7c5}', INSERT = '\u{f040}', VISUAL = '\u{f06e}', ['V-LINE'] = '\u{f06e}', ['V-BLOCK'] = '\u{f06e}',
  SELECT = '\u{f245}', REPLACE = '\u{f044}', COMMAND = '\u{f120}', TERMINAL = '\u{f489}',
}
local FILE_ICONS = {
  lua = '\u{e620}', python = '\u{e73c}', c = '\u{e61e}', cpp = '\u{e61d}', javascript = '\u{e74e}',
  typescript = '\u{e628}', typescriptreact = '\u{e7ba}', javascriptreact = '\u{e7ba}', html = '\u{e736}',
  css = '\u{e749}', json = '\u{e60b}', markdown = '\u{e73e}', vim = '\u{e62b}', sh = '\u{f489}', bash = '\u{f489}',
  tex = '\u{e69b}', rust = '\u{e7a8}', help = '\u{f059}',
}

local function highlights()
  local function hl(name, spec) api.nvim_set_hl(0, name, spec) end
  hl('StatusLine', { fg = '#9a6065', bg = 'NONE' })
  hl('StatusLineNC', { fg = '#623540', bg = 'NONE' })
  for _, mode in pairs(MODES) do
    local key = mode[1]:gsub('%W', '')
    hl('RoseSl' .. key, { fg = '#080608', bg = mode[2], bold = true })
    hl('RoseSlCap' .. key, { fg = mode[2], bg = 'NONE' })
  end
  hl('RoseSlBlock', { fg = '#ead8dc', bg = BG })
  hl('RoseSlCap', { fg = BG, bg = 'NONE' })
  hl('RoseSlFile', { fg = '#ffd8dc', bg = 'NONE', bold = true })
  hl('RoseSlDim', { fg = '#8b949e', bg = 'NONE' })
  hl('RoseSlPinOn', { fg = '#080608', bg = '#ff1a3a', bold = true })
  hl('RoseSlPinCap', { fg = '#ff1a3a', bg = 'NONE' })
  hl('RoseSlPinNum', { fg = '#ff7a8c', bg = BG, bold = true })
  hl('RoseSlPinHook', { fg = '#ff1a3a', bg = 'NONE' })
  hl('RoseSlError', { fg = '#ff3d5c', bg = 'NONE' })
  hl('RoseSlWarn', { fg = '#ffc2cb', bg = 'NONE' })
  hl('RoseSlAdd', { fg = '#9ccc7a', bg = 'NONE' })
end

local function escape(s) return (s:gsub('%%', '%%%%')) end

-- A rounded "pill" holding text.
local function pill(text, group, cap)
  return ('%%#%s#\u{e0b6}%%#%s#%s%%#%s#\u{e0b4}%%*'):format(cap, group, text, cap)
end

-- The language icon for a file name, falling back to the filetype's.
local function file_icon(name, filetype)
  local ok, devicons = pcall(require, 'nvim-web-devicons')
  local icon = ok and devicons.get_icon(vim.fn.fnamemodify(name, ':t'))
  return icon or FILE_ICONS[filetype] or '\u{f15b}'
end

-- The first four Harpoon pins (the ones with keys) as numbered pills behind a hook; the file
-- you're in is filled red. Hidden until something is pinned, and in narrow windows.
local function pins(current)
  if not package.loaded.harpoon or vim.o.columns < 100 then return '' end
  local list = require('harpoon'):list()
  local out = {}
  for i = 1, math.min(4, list:length()) do
    local item = list.items[i]
    if item then
      local path = vim.fn.fnamemodify(item.value, ':p')
      local name = vim.fn.fnamemodify(path, ':t')
      local icon = file_icon(name, vim.filetype.match({ filename = path }))
      local on = path == current
      local group = on and 'RoseSlPinOn' or 'RoseSlBlock'
      local number = on and tostring(i) or ('%#RoseSlPinNum#' .. i .. '%#RoseSlBlock#')
      out[#out + 1] = pill(number .. ' ' .. icon .. ' ' .. escape(name), group, on and 'RoseSlPinCap' or 'RoseSlCap')
    end
  end
  if #out == 0 then return '' end
  return '%#RoseSlPinHook#\u{f06e2}%* ' .. table.concat(out, ' ')
end

function M.render()
  local win = vim.g.statusline_winid or api.nvim_get_current_win()
  local buf = api.nvim_win_get_buf(win)
  local bo = vim.bo[buf]
  local m = api.nvim_get_mode().mode:sub(1, 1)
  local mode = MODES[m] or MODES[m:lower()] or MODES.n
  local key = mode[1]:gsub('%W', '')
  local left = { ' 🌹 ' .. pill(MODE_ICONS[mode[1]] .. ' ' .. mode[1], 'RoseSl' .. key, 'RoseSlCap' .. key) }

  local git = vim.b[buf].gitsigns_status_dict
  if git and git.head and git.head ~= '' then
    left[#left + 1] = pill('\u{e0a0} ' .. escape(git.head), 'RoseSlBlock', 'RoseSlCap')
    for _, c in ipairs({ { 'added', '\u{f457}', 'Add' }, { 'changed', '\u{f459}', 'Warn' }, { 'removed', '\u{f458}', 'Error' } }) do
      if (git[c[1]] or 0) > 0 then left[#left + 1] = ('%%#RoseSl%s#%s %d%%*'):format(c[3], c[2], git[c[1]]) end
    end
  end

  local name = api.nvim_buf_get_name(buf)
  if bo.buftype == 'terminal' then name = 'terminal'
  elseif bo.buftype ~= '' then name = bo.filetype
  elseif name ~= '' then name = vim.fn.fnamemodify(name, ':~:.') end
  if name ~= '' then
    left[#left + 1] = '%<%#RoseSlFile#' .. (bo.buftype == 'terminal' and '\u{f489}' or file_icon(name, bo.filetype)) .. ' '
      .. escape(name) .. (bo.modified and ' \u{f111}' or '') .. (bo.readonly and ' \u{f023}' or '') .. '%*'
  end

  local right = {}
  local recording = vim.fn.reg_recording()
  if recording ~= '' then right[#right + 1] = '%#RoseSlError#\u{f111} recording @' .. recording .. '%*' end
  local count = vim.diagnostic.count(buf)
  local sev = vim.diagnostic.severity
  if count[sev.ERROR] then right[#right + 1] = '%#RoseSlError#\u{f057} ' .. count[sev.ERROR] .. '%*' end
  if count[sev.WARN] then right[#right + 1] = '%#RoseSlWarn#\u{f071} ' .. count[sev.WARN] .. '%*' end
  if bo.buftype == '' then
    local servers = {}
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do servers[#servers + 1] = client.name end
    if #servers > 0 then right[#right + 1] = '%#RoseSlDim#\u{f085} ' .. escape(table.concat(servers, ', ')) .. '%*' end
    if bo.filetype ~= '' then right[#right + 1] = pill(file_icon(api.nvim_buf_get_name(buf), bo.filetype) .. ' ' .. bo.filetype, 'RoseSlBlock', 'RoseSlCap') end
  end
  right[#right + 1] = pill('\u{e0a1} %l:%c  %P', 'RoseSl' .. key, 'RoseSlCap' .. key)

  local middle = pins(api.nvim_buf_get_name(buf))
  if middle ~= '' then middle = middle .. '%=' end
  return table.concat(left, '  ') .. '%=' .. middle .. table.concat(right, '  ') .. ' '
end

function M.setup()
  highlights()
  local group = api.nvim_create_augroup('rose.statusline', { clear = true })
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = vim.schedule_wrap(highlights) })
  api.nvim_create_autocmd({ 'ModeChanged', 'DiagnosticChanged', 'LspAttach', 'LspDetach', 'RecordingEnter', 'RecordingLeave' },
    { group = group, callback = vim.schedule_wrap(function() vim.cmd.redrawstatus() end) })
  api.nvim_create_autocmd('User', { group = group, pattern = 'GitSignsUpdate', command = 'redrawstatus' })
  vim.o.laststatus = 3
  vim.o.showmode = false
  vim.o.statusline = "%!v:lua.require'rose.statusline'.render()"
end

return M
