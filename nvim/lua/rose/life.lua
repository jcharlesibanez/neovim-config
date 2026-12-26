-- Conway's Game of Life in empty windows. Each generation, a live cell with 2 or 3 live neighbors
-- survives, a dead cell with exactly 3 comes alive, and every other cell dies. The grid wraps
-- around at the edges. New cells are bright and darken as they age (shades of red), and dead cells leave a short
-- dim trail. Moving the mouse over the window sprinkles new life, and a click drops a glider. When
-- the board dies out or only repeats itself, fresh random cells are seeded in. The cells are drawn
-- as virtual lines, so the buffer stays empty and typing works as usual.
local M = {}
local api, uv = vim.api, vim.uv
local floor, random = math.floor, math.random

local title = require('rose.title')
local ns = api.nvim_create_namespace('rose.life')
local GENERATIONS_PER_SECOND = 10
local DENSITY = 0.28 -- share of cells alive in a fresh random board

-- { character, color } by age for live cells, then the fading trail of dead ones (all reds).
local LIVE = {
  { '@', '#ff9a8f' }, -- just born
  { '#', '#ff5c5c' },
  { 'o', '#e03a3a' },
  { '+', '#a82828' }, -- settled into a still life or oscillator
}
local TRAIL = { { '.', '#6b2020' }, { '.', '#3d1414' } }

-- Hyprland tracks workspaces per terminal window, while Neovim only reports focus.
local function terminal_pids()
  local pids, pid = {}, vim.fn.getpid()
  while pid and pid > 1 do
    pids[pid] = true
    local file = io.open('/proc/' .. pid .. '/stat')
    if not file then break end
    local stat = file:read('*a')
    file:close()
    pid = tonumber(stat:match('^%d+ %b() %S+ (%d+)'))
  end
  return pids
end

local function hyprland_visible(callback)
  vim.system({ 'hyprctl', 'clients', '-j' }, { text = true }, function(clients_result)
    vim.system({ 'hyprctl', 'activeworkspace', '-j' }, { text = true }, function(active_result)
      vim.schedule(function()
        if clients_result.code ~= 0 or active_result.code ~= 0 then return callback(nil) end
        local ok_clients, clients = pcall(vim.json.decode, clients_result.stdout)
        local ok_active, active = pcall(vim.json.decode, active_result.stdout)
        if not ok_clients or not ok_active then return callback(nil) end
        local pids = terminal_pids()
        for _, client in ipairs(clients) do
          if pids[client.pid] then return callback(client.workspace.id == active.id) end
        end
        callback(nil)
      end)
    end)
  end)
end

local games = {} -- win -> state, so mouse events can find their window
M._games = games -- for tests

local function define_highlights()
  title.highlights()
  for i, v in ipairs(LIVE) do api.nvim_set_hl(0, 'RoseLife' .. i, { fg = v[2] }) end
  for i, v in ipairs(TRAIL) do api.nvim_set_hl(0, 'RoseLifeTrail' .. i, { fg = v[2] }) end
end

local function live_style(age)
  if age == 1 then return 1 elseif age <= 3 then return 2 elseif age <= 10 then return 3 end
  return 4
end

-- Each cell is two columns wide ("@ "), so cells look square in a terminal. Row 0 is the buffer's
-- one real (empty) line; the board lives in the virtual lines below it.
local function resize(g)
  local C, R = floor(api.nvim_win_get_width(g.win) / 2), api.nvim_win_get_height(g.win) - 1
  if C == g.C and R == g.R then return end
  local age, trail = {}, {}
  for r = 0, R - 1 do
    for c = 0, C - 1 do
      local old = g.C and r < g.R and c < g.C and r * g.C + c
      age[r * C + c] = old and g.age[old] or 0
      trail[r * C + c] = 0
    end
  end
  g.C, g.R, g.age, g.trail = C, R, age, trail
end

local function seed(g, c0, r0, w, h, density)
  for r = r0, r0 + h - 1 do
    for c = c0, c0 + w - 1 do
      local i = (r % g.R) * g.C + (c % g.C)
      if random() < density then g.age[i] = 1 end
    end
  end
end

local GLIDERS = { -- a glider heading each diagonal way
  { { 1, 0 }, { 2, 1 }, { 0, 2 }, { 1, 2 }, { 2, 2 } },
  { { 1, 0 }, { 0, 1 }, { 0, 2 }, { 1, 2 }, { 2, 2 } },
  { { 0, 0 }, { 1, 0 }, { 2, 0 }, { 2, 1 }, { 1, 2 } },
  { { 0, 0 }, { 1, 0 }, { 2, 0 }, { 0, 1 }, { 1, 2 } },
}
local function glider(g, c0, r0)
  for _, cell in ipairs(GLIDERS[random(#GLIDERS)]) do
    g.age[((r0 + cell[2]) % g.R) * g.C + (c0 + cell[1]) % g.C] = 1
  end
end

local function step(g)
  local C, R, age, trail = g.C, g.R, g.age, g.trail
  local next_age, alive, hash = {}, 0, 0
  for r = 0, R - 1 do
    local up, down = ((r - 1) % R) * C, ((r + 1) % R) * C
    local row = r * C
    for c = 0, C - 1 do
      local left, right = (c - 1) % C, (c + 1) % C
      local n = 0
      if age[up + left] > 0 then n = n + 1 end
      if age[up + c] > 0 then n = n + 1 end
      if age[up + right] > 0 then n = n + 1 end
      if age[row + left] > 0 then n = n + 1 end
      if age[row + right] > 0 then n = n + 1 end
      if age[down + left] > 0 then n = n + 1 end
      if age[down + c] > 0 then n = n + 1 end
      if age[down + right] > 0 then n = n + 1 end
      local i, a = row + c, age[row + c]
      if (a > 0 and (n == 2 or n == 3)) or (a == 0 and n == 3) then
        next_age[i] = a + 1
        trail[i] = 0
        alive = alive + 1
        hash = (hash * 31 + i) % 2147483647
      else
        next_age[i] = 0
        if a > 0 then trail[i] = 1 elseif trail[i] > 0 then trail[i] = (trail[i] + 1) % (#TRAIL + 1) end
      end
    end
  end
  g.age = next_age

  -- Dead or stuck in a loop (the same board seen in the last 12 generations) for 3 seconds:
  -- drop in a patch of random cells, or a whole new board if nothing is left.
  if alive == 0 then return seed(g, 0, 0, C, R, DENSITY) end
  g.seen = g.seen or {}
  local repeating = false
  for _, h in ipairs(g.seen) do if h == hash then repeating = true break end end
  table.insert(g.seen, hash)
  if #g.seen > 12 then table.remove(g.seen, 1) end
  g.stuck = repeating and (g.stuck or 0) + 1 or 0
  if g.stuck > 3 * GENERATIONS_PER_SECOND then
    g.stuck = 0
    local w, h = math.min(16, C), math.min(10, R)
    seed(g, random(0, C - 1), random(0, R - 1), w, h, 0.45)
  end
end

local function draw(g)
  local C, R, age, trail = g.C, g.R, g.age, g.trail
  local art = title.fit(api.nvim_win_get_width(g.win), R, vim.b[g.buf].rose_empty)
  local lines = {}
  for r = 0, R - 1 do
    local chunks, col = {}, 0 -- col: screen columns written so far
    local function cells(from, to)
      for c = from, to do
        local i = r * C + c
        local style, group
        if age[i] > 0 then
          local s = live_style(age[i]); style, group = LIVE[s], 'RoseLife' .. s
        elseif trail[i] > 0 then
          style, group = TRAIL[trail[i]], 'RoseLifeTrail' .. trail[i]
        end
        if style then
          if c * 2 > col then chunks[#chunks + 1] = { string.rep(' ', c * 2 - col) } end
          chunks[#chunks + 1] = { style[1], group }
          col = c * 2 + 1
        end
      end
    end
    -- The title sits on top of the board, with a clear margin around it.
    local n = art and r - art.top + 1
    if art and n >= 0 and n <= #art.lines + 1 then
      cells(0, floor((art.left - 2) / 2) - 1)
      local line = art.lines[n]
      if line and #line > 0 then
        chunks[#chunks + 1] = { string.rep(' ', art.left - col) }
        col = art.left
        for _, piece in ipairs(line) do
          chunks[#chunks + 1] = { piece[1], piece[2] }
          col = col + vim.fn.strdisplaywidth(piece[1])
        end
      end
      cells(math.ceil((art.left + art.width + 2) / 2), C - 1)
    else
      cells(0, C - 1)
    end
    lines[r + 1] = chunks
  end
  g.mark = api.nvim_buf_set_extmark(g.buf, ns, 0, 0, { id = g.mark, virt_lines = lines, virt_lines_leftcol = true })
end

-- Mouse events: watched with vim.on_key so nothing is remapped and clicks still work as usual.
local MOUSE_MOVE, LEFT_MOUSE = vim.keycode('<MouseMove>'), vim.keycode('<LeftMouse>')
local function watch_mouse()
  vim.on_key(function(key)
    if key ~= MOUSE_MOVE and key ~= LEFT_MOUSE then return end
    local pos = vim.fn.getmousepos()
    local g = games[pos.winid]
    if not g or pos.winrow < 2 then return end
    local c, r = floor((pos.wincol - 1) / 2), pos.winrow - 2
    if key == LEFT_MOUSE then glider(g, c - 1, r - 1) else seed(g, c - 1, r - 1, 3, 3, 0.5) end
  end, ns)
end

function M.show(win)
  if games[win] then return end
  define_highlights()
  local buf = api.nvim_win_get_buf(win)
  local g = { win = win, buf = buf }
  resize(g)
  seed(g, 0, 0, g.C, g.R, DENSITY)
  games[win] = g
  if vim.tbl_count(games) == 1 then watch_mouse() end

  local group = api.nvim_create_augroup('rose.life.' .. win, { clear = true })
  local interval = floor(1000 / GENERATIONS_PER_SECOND)
  local function stop()
    if games[win] ~= g then return end
    games[win] = nil
    if next(games) == nil then vim.on_key(nil, ns) end
    g.timer:stop(); g.timer:close()
    if g.workspace_timer then g.workspace_timer:stop(); g.workspace_timer:close() end
    pcall(api.nvim_del_augroup_by_id, group)
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_clear_namespace(buf, ns, 0, -1) end
  end

  api.nvim_create_autocmd({ 'BufWinLeave', 'BufWipeout', 'InsertEnter', 'TextChanged', 'TextChangedI' }, {
    group = group, buffer = buf, callback = stop,
  })
  api.nvim_create_autocmd('WinClosed', { group = group, pattern = tostring(win), callback = stop })
  api.nvim_create_autocmd('WinResized', { group = group, callback = function()
    if api.nvim_win_is_valid(win) then resize(g) end
  end })
  if vim.fn.has('linux') == 1 and vim.env.HYPRLAND_INSTANCE_SIGNATURE then
    local checking, visible = false, true
    g.workspace_timer = uv.new_timer()
    g.workspace_timer:start(0, 1000, vim.schedule_wrap(function()
      if checking or games[win] ~= g then return end
      checking = true
      hyprland_visible(function(current)
        checking = false
        if games[win] ~= g or current == nil or current == visible then return end
        visible = current
        if visible then g.timer:again() else g.timer:stop() end
      end)
    end))
  else
    api.nvim_create_autocmd('FocusLost', { group = group, callback = function() g.timer:stop() end })
    api.nvim_create_autocmd('FocusGained', { group = group, callback = function() g.timer:again() end })
  end
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = define_highlights })

  g.timer = uv.new_timer()
  g.timer:start(0, interval, vim.schedule_wrap(function()
    if games[win] ~= g then return end
    if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf or #vim.fn.win_findbuf(buf) > 1 then
      return stop()
    end
    step(g)
    draw(g)
  end))
end

return M
