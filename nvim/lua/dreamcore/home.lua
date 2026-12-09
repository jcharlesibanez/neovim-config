local M = {}
local api = vim.api
local ns = api.nvim_create_namespace('dreamcore.home')
local columns, rows = 3, 2
local page_size = columns * rows
local folder_icon = { '╭────╮', '│    ╰──────╮', '│           │', '╰───────────╯' }
local compact_icon = { '╭─╮', '│ ╰─╮', '╰───╯' }
local display_width = vim.fn.strdisplaywidth

local function list_folders(directory, hidden)
  local folders = {}
  for name, kind in vim.fs.dir(directory) do
    if (hidden or name:sub(1, 1) ~= '.') and (kind == 'directory'
        or ((kind == 'link' or kind == nil) and vim.fn.isdirectory(vim.fs.joinpath(directory, name)) == 1)) then
      folders[#folders + 1] = name
    end
  end
  table.sort(folders, function(a, b)
    local aa, bb = a:lower(), b:lower()
    if aa == bb then return a < b end
    return aa < bb
  end)
  return folders
end

local function fit(text, width)
  local size = display_width(text)
  if size <= width then return text, size end
  local ellipsis = width >= display_width('…') and '…' or '.'
  for count = width - display_width(ellipsis), 0, -1 do
    local clipped = vim.fn.strcharpart(text, 0, count, true) .. ellipsis
    size = display_width(clipped)
    if size <= width then return clipped, size end
  end
end

local function render(win, buf, folders, selected, hidden)
  local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
  local gap = width >= 60 and 4 or 1
  local tile_width = math.max(1, math.min(34, math.floor((width - gap * (columns - 1)) / columns)))
  local grid_width = tile_width * columns + gap * (columns - 1)
  local grid_left = math.max(0, math.floor((width - grid_width) / 2))
  local icon = { '📁' }
  if tile_width >= display_width(folder_icon[#folder_icon]) and height >= 16 then
    icon = folder_icon
  elseif tile_width >= display_width(compact_icon[#compact_icon]) and height >= 14 then
    icon = compact_icon
  end
  local icon_width = display_width(icon[#icon])
  local first = selected - (selected - 1) % page_size
  local lines, marks, cursor = {}, {}, { 1, 0 }

  local function highlight(col, length, group)
    marks[#marks + 1] = { #lines, col, col + length, group }
  end

  local function center(text, group)
    local label, size = fit(text, width)
    local pad = math.floor((width - size) / 2)
    highlight(pad, #label, group)
    lines[#lines + 1] = string.rep(' ', pad) .. label
  end

  center('Home folders', 'DreamcoreLojiLight')
  lines[#lines + 1] = ''
  if #folders == 0 then
    center('No folders found', 'Comment')
    cursor = { #lines, 0 }
  else
    for row = 0, rows - 1 do
      if row > 0 then lines[#lines + 1] = '' end
      for line = 1, #icon + 1 do
        local is_label = line > #icon
        local text = string.rep(' ', grid_left)
        for col = 0, columns - 1 do
          local index = first + row * columns + col
          local name = folders[index]
          local label, size = '', 0
          if name then
            label, size = fit(is_label and vim.fn.strtrans(name) or icon[line], tile_width)
          end
          local block_width = is_label and size or math.min(icon_width, tile_width)
          local pad = math.floor((tile_width - block_width) / 2)
          local start = #text + pad
          if name and is_label and index == selected then
            highlight(start, #label, 'DreamcoreHomeSelection')
            cursor = { #lines + 1, math.max(0, start - 1) }
          elseif name and not is_label then
            highlight(start, #label, index == selected and 'DreamcoreLojiBright' or 'DreamcoreLojiMid')
          end
          text = text .. string.rep(' ', pad) .. label .. string.rep(' ', tile_width - pad - size + gap)
        end
        lines[#lines + 1] = text:gsub(' +$', '')
      end
    end
  end
  lines[#lines + 1] = ''
  local page, pages = math.ceil(first / page_size), math.max(1, math.ceil(#folders / page_size))
  if pages > 1 then
    center(('Ctrl+h   %d / %d   Ctrl+l'):format(page, pages), 'DreamcoreLojiLight')
  end
  center(hidden and 'hjkl Move   Enter Open   H Hide dot folders' or 'hjkl Move   Enter Open   H Show dot folders', 'Comment')

  local top = math.max(0, math.floor((height - #lines) / 2))
  local padded = {}
  for _ = 1, top do padded[#padded + 1] = '' end
  vim.list_extend(padded, lines)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, padded)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, top + mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  api.nvim_win_set_cursor(win, { top + cursor[1], cursor[2] })
end

function M.open(win, directory, opts)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.b[buf].snacks_main = true
  api.nvim_win_set_buf(win, buf)
  local wo = vim.wo[win][0]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, 'no', '0'
  wo.wrap, wo.cursorline, wo.scrolloff, wo.sidescrolloff = false, false, 0, 0

  local hidden = opts.hidden
  local folders, selected
  local function draw() render(win, buf, folders, selected, hidden) end
  local function refresh(name)
    folders = list_folders(directory, hidden)
    selected = math.max(1, vim.fn.index(folders, name or '') + 1)
    draw()
  end

  local function select(target)
    if folders[target] and target ~= selected then
      selected = target
      draw()
    end
  end

  local function move_horizontal(direction)
    local first = selected - (selected - 1) % page_size
    local last = math.min(first + page_size - 1, #folders)
    local bottom = first + columns
    local order = {}
    -- Cross the top row left to right, then follow the bottom row back.
    for index = first, math.min(bottom - 1, last) do order[#order + 1] = index end
    for index = last, bottom, -1 do order[#order + 1] = index end
    local position = vim.fn.index(order, selected)
    if position >= 0 then
      select(order[(position + direction * vim.v.count1) % #order + 1])
    end
  end

  local function move_vertical(direction)
    local row = math.floor((selected - 1) % page_size / columns)
    local target_row = math.min(rows - 1, math.max(0, row + direction * vim.v.count1))
    select(selected + (target_row - row) * columns)
  end

  local function turn_page(direction)
    local pages = math.ceil(#folders / page_size)
    if pages < 2 then return end
    local page = math.floor((selected - 1) / page_size)
    local slot = (selected - 1) % page_size
    local next_page = (page + direction * vim.v.count1) % pages
    selected = math.min(#folders, next_page * page_size + slot + 1)
    draw()
  end

  local function map(key, fn, desc)
    vim.keymap.set('n', key, function()
      win = api.nvim_get_current_win()
      fn()
    end, { buffer = buf, nowait = true, desc = desc })
  end
  map('h', function() move_horizontal(-1) end, 'Select previous folder')
  map('j', function() move_vertical(1) end, 'Select folder below')
  map('k', function() move_vertical(-1) end, 'Select folder above')
  map('l', function() move_horizontal(1) end, 'Select next folder')
  map('<C-h>', function() turn_page(-1) end, 'Previous six folders')
  map('<C-l>', function() turn_page(1) end, 'Next six folders')
  map('<CR>', function()
    local name = folders[selected]
    if name and not opts.confirm(win, name, hidden) then refresh(name) end
  end, 'Open selected folder')
  map('H', function()
    local name = folders[selected]
    hidden = not hidden
    refresh(name)
  end, 'Toggle hidden folders')

  local group = api.nvim_create_augroup('dreamcore.home.' .. buf, { clear = true })
  api.nvim_create_autocmd('WinResized', { group = group, callback = function()
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then draw() end
  end })
  api.nvim_create_autocmd('BufWipeout', { group = group, buffer = buf, once = true, callback = function()
    api.nvim_del_augroup_by_id(group)
  end })
  refresh(opts.selected)
end

return M
