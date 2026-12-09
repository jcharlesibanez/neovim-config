local M = {}
local api = vim.api
local ns = api.nvim_create_namespace('dreamcore.ascii')

function M.is_empty(buf)
  return vim.bo[buf].buftype == '' and not vim.bo[buf].modified
    and api.nvim_buf_get_name(buf) == '' and api.nvim_buf_line_count(buf) == 1
    and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ''
end

-- An artwork has any number of plain ASCII variants, ordered from largest to smallest.
-- Each optional highlight maps a string of printable characters to a highlight group.
function M.show(win, artwork, palette)
  local buf = api.nvim_win_get_buf(win)
  if not M.is_empty(buf) then return end

  local shades, variants = {}, {}
  for group, chars in pairs(palette or {}) do
    for char in chars:gmatch('.') do shades[char] = group end
  end
  for _, art in ipairs(artwork) do
    local lines = vim.split(art, '\n', { plain = true, trimempty = true })
    local width, rows = 0, {}
    for _, line in ipairs(lines) do
      width = math.max(width, #line)
      local chunks = {}
      for char in line:gmatch('.') do
        local shade = shades[char] or 'Normal'
        local last = chunks[#chunks]
        if last and last[2] == shade then last[1] = last[1] .. char
        else chunks[#chunks + 1] = { char, shade } end
      end
      rows[#rows + 1] = chunks
    end
    variants[#variants + 1] = { width = width, rows = rows }
  end

  local group = api.nvim_create_augroup('dreamcore.ascii.' .. buf, { clear = true })
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local mark, previous_width, previous_height
  local active = true

  local function stop()
    active = false
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_clear_namespace(buf, ns, 0, -1) end
    api.nvim_del_augroup_by_id(group)
  end

  local function draw()
    if not active then return end
    if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then return stop() end
    if #vim.fn.win_findbuf(buf) > 1 then return stop() end
    local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
    if width == previous_width and height == previous_height then return end
    previous_width, previous_height = width, height

    for _, art in ipairs(variants) do
      if art.width <= width - 2 and #art.rows <= height - 2 then
        local left = math.floor((width - art.width) / 2)
        local top = math.max(0, math.floor((height - #art.rows) / 2) - 1)
        local lines = {}
        for _ = 1, top do lines[#lines + 1] = {} end
        for _, row in ipairs(art.rows) do
          lines[#lines + 1] = vim.list_extend({ { string.rep(' ', left) } }, row)
        end
        mark = api.nvim_buf_set_extmark(buf, ns, 0, 0, {
          id = mark,
          virt_lines = lines,
          virt_lines_leftcol = true,
        })
        return
      end
    end
    if mark then api.nvim_buf_del_extmark(buf, ns, mark) end
    mark = nil
  end

  api.nvim_create_autocmd({ 'BufWinLeave', 'BufWipeout', 'InsertEnter', 'TextChanged', 'TextChangedI' }, {
    group = group, buffer = buf, callback = stop,
  })
  api.nvim_create_autocmd('WinResized', { group = group, callback = draw })
  draw()
end

return M
