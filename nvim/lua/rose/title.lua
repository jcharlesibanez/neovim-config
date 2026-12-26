-- Calligraphic "NEOVIM" for the startup screen, drawn in braille dots (each character is 2x4 dots).
-- The strokes were traced with a simulated broad-nib pen. See rose/life.lua for where it's placed.
local M = {}

local BIG = {
  '⠀⠀⠀⢀⣤⣶⣶⡄⠀⠀⠀⠀⠀⠀⣠⠶⢿⣿⡆⠀⠀⠀⠀⠀⣠⡤⠶⣶⣶⣶⣄⠀⠀⠀⠀⠀⠀⠀⢀⣠⣤⣶⣶⣶⣦⣄⠀⠀⠀⠀⢀⣤⣴⣤⠀⠀⠀⠀⠀⠀⠀⣠⣶⣶⠆⠀⠀⣀⣤⣶⣶⣶⣶⡆⠀⠀⠀⠀⠀⠀⢀⣤⠀⠀⠀⠀⠀⠀⠀⣠⡄',
  '⠀⠀⠰⠏⠀⣾⣿⣿⡄⠀⠀⠀⠀⣼⡏⠀⠈⠉⠀⠀⠀⠀⢀⣾⠁⠀⠀⠀⠈⠻⠏⠀⠀⠀⠀⠀⣠⠞⢋⣿⡇⠀⠀⠈⠻⣿⣧⠀⠀⣰⠏⠀⢹⣿⠀⠀⠀⠀⠀⠀⣰⡟⠀⠁⠀⠀⠞⠁⠀⣼⡟⠀⠀⠀⠀⠀⠀⠀⠀⢀⣿⣿⠀⠀⠀⠀⠀⠀⣼⣿',
  '⠀⠀⠀⠀⢠⣿⡏⢿⣿⡄⠀⠀⢰⣿⠁⠀⠀⠀⠀⠀⠀⠀⢸⣿⡄⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣴⠃⠀⠘⢿⣿⡶⠆⠀⠀⢹⣿⠀⠀⠉⠀⠀⢸⣿⠀⠀⠀⠀⠀⢠⡿⠀⠀⠀⠀⠀⠀⠀⢀⣿⠇⠀⠀⠀⠀⠀⠀⠀⠀⣸⣿⣿⡇⠀⠀⠀⠀⣼⢿⣿',
  '⠀⠀⠀⠀⢸⣿⠀⠘⣿⣷⡀⠀⣸⣿⠀⠀⠀⠀⠀⠀⠀⠀⠘⣿⣿⣶⣤⣤⠀⠀⠀⠀⠀⠀⣼⡏⠀⠀⠀⠀⠀⠀⠀⠀⠀⢸⣿⠀⠀⠀⠀⠀⢸⣿⡇⠀⠀⠀⢠⡿⠁⠀⠀⠀⠀⠀⠀⠀⢸⣿⠀⠀⠀⠀⠀⠀⠀⠀⢠⣿⠁⣿⣷⠀⠀⠀⣼⠃⣿⡇',
  '⠀⠀⠀⠀⣸⣿⠀⠀⠘⣿⣧⠀⣿⡏⠀⠀⠀⠀⠀⠀⢀⡴⠋⠉⠉⠉⠁⠀⠀⠀⠀⠀⠀⢠⣿⡇⠀⠀⠀⠀⠀⠀⠀⠀⠀⣾⠇⠀⠀⠀⠀⠀⢸⣿⡇⠀⠀⢠⡾⠁⠀⠀⠀⠀⠀⠀⠀⠀⣿⡇⠀⠀⠀⠀⠀⠀⠀⠀⣾⠇⠀⢹⣿⡇⢀⡾⠁⠀⣿⡇',
  '⠀⠀⠀⠀⣿⡏⠀⠀⠀⢹⣿⣧⣿⡇⠀⠀⠀⠀⠀⢠⣿⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢸⣿⡇⠀⠀⠀⠀⠀⠀⠀⠀⣸⠏⠀⠀⠀⠀⠀⠀⠘⣿⡇⠀⢠⡟⠀⠀⠀⠀⠀⠀⠀⠀⠀⢠⣿⠃⠀⠀⠀⠀⠀⠀⠀⣸⡟⠀⠀⠀⢿⣿⡾⠁⠀⢸⣿⡇',
  '⢠⣤⠀⢀⣿⠃⠀⠀⠀⠀⢻⣿⣿⡇⠀⠀⠀⠀⠀⢸⣿⣄⠀⠀⠀⠀⠀⠀⢀⡼⠃⠀⠀⠀⣿⣿⡄⠀⠀⠀⠀⠀⢀⡴⠋⠀⠀⠀⠀⠀⠀⠀⠀⣿⣷⣰⠏⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣸⡿⠀⠀⠀⠀⠀⠀⠀⢠⠟⠀⠀⠀⠀⠘⠋⠀⠀⠀⢸⣿⡇⠀⠀⢀⡀',
  '⢻⣿⣦⡼⠃⠀⠀⠀⠀⠀⠈⢿⡿⠁⠀⠀⠀⠀⠀⠈⠻⣿⣷⣦⣤⣤⠴⠞⠉⠀⠀⠀⠀⠀⠈⠿⣿⣶⣤⣤⣤⠶⠋⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢻⡿⠃⠀⠀⠀⠀⠀⠀⠀⠀⣴⣿⣤⡿⠁⠀⠀⠀⠀⢠⡶⠶⠋⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠘⣿⣷⣤⡴⠋',
  '⠀⠈⠀⠀⠀⠀⠀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣈⣉⣁⡀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠉⠉⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⣀⣈⣉⣁⣀⣠⣤⣤⣤⣤⣤⠤⠤⠤⠤⠤⠤⠤⠤⢤⣤⣤⣤⣤⣤⣀⣉⣀⣀',
  '⠀⠒⠒⠛⠋⠉⠉⠉⠉⠉⠁⠀⠀⠀⠀⠀⠀⠀⠀⠈⠉⠉⠉⠉⠉⠉⠉⠙⠛⠛⠛⠛⠒⠒⠶⠶⠶⠶⠶⠦⠤⠤⠤⣤⣤⣤⣤⣤⣤⠤⠤⠤⠤⠴⠶⠶⠒⠒⠛⠛⠉⠉⠉⠉⠉⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠉⠉⠉⠛⠻⢶⡤',
}
local SMALL = {
  '⠀⠀⡴⣶⣦⠀⠀⠀⣠⠾⣿⠆⠀⠀⣠⠶⠾⣷⣦⠀⠀⠀⢀⣤⡶⠶⣶⣦⡀⠀⣠⣶⣦⠀⠀⠀⢀⡴⡶⠀⣠⠶⣶⠶⠆⠀⠀⠀⢠⡄⠀⠀⠀⢠⡄',
  '⠀⠘⠁⣿⣿⣇⠀⢠⣿⠀⠀⠀⠀⢰⣿⠀⠀⠈⠁⠀⠀⣠⠏⢼⣷⡤⠈⢿⡇⠰⠃⢸⣿⠀⠀⠀⣾⠁⠀⠀⠁⢸⡏⠀⠀⠀⠀⠀⣿⣿⠀⠀⢠⣿⡇',
  '⠀⠀⢰⣿⠘⣿⡆⢸⡇⠀⠀⠀⠀⢘⣿⣷⡦⠀⠀⠀⢰⡏⠀⠀⠁⠀⠀⢸⡇⠀⠀⢸⣿⠀⠀⣸⠃⠀⠀⠀⠀⣼⡇⠀⠀⠀⠀⣸⠟⣿⡄⢀⡟⣿⠃',
  '⠀⠀⢸⡟⠀⢹⣿⣼⡇⠀⠀⠀⣼⠉⠀⠀⠀⠀⠀⠀⣼⡇⠀⠀⠀⠀⢀⡿⠀⠀⠀⢸⣿⠀⣰⠃⠀⠀⠀⠀⠀⣿⠀⠀⠀⠀⢀⡿⠀⢿⣧⡞⠀⣿',
  '⣠⡄⣸⠇⠀⠀⢿⣿⡇⠀⠀⢸⣿⡀⠀⠀⠀⣠⠆⠀⢸⣿⡀⠀⠀⢀⡼⠁⠀⠀⠀⠀⣿⣴⠃⠀⠀⠀⠀⠀⢸⡟⠀⠀⠀⠀⡼⠁⠀⠘⠛⠀⢸⣿⠀⢀⡀',
  '⠻⠿⠋⠀⠀⠀⠘⠟⠀⠀⠀⠀⠛⠿⠷⠖⠋⠁⠀⠀⠀⠛⠿⠷⠖⠋⠀⠀⠀⠀⠀⠀⠿⠃⠀⠀⠀⠀⠰⠿⠞⠁⠀⠀⠘⣛⣁⣀⣀⣀⡀⠀⠀⠿⠷⠋',
  '⠠⠴⠒⠒⠚⠛⠛⠛⠛⠛⠛⠛⠛⠛⠛⠒⠒⠲⠶⠶⠶⠤⠤⢤⣤⣤⣤⣤⣤⣤⣤⡤⠤⠤⠴⠖⠒⠒⠛⠛⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠛⠛⠒⠶⣤',
}

local COLORS = { '#ffe4e8', '#ffd3d7', '#ffbcc4', '#ff9da9', '#ff7a8c', '#ff5878', '#ed3d5c', '#ff1a3a', '#c8102e', '#a24c60' }

function M.highlights()
  for i, fg in ipairs(COLORS) do vim.api.nvim_set_hl(0, 'RoseTitle' .. i, { fg = fg, bold = true }) end
  vim.api.nvim_set_hl(0, 'RoseBloom', { fg = '#ff1a3a', bold = true })
  vim.api.nvim_set_hl(0, 'RoseStem', { fg = '#6fae5c' })
  vim.api.nvim_set_hl(0, 'RoseOk', { fg = '#9ccc7a' })
end

local ROSE = {
  '⠀⠀⠀⠀⣀⡴⢶⡶⠶⣶⠶⢤⡀⠀⠀⠀',
  '⠀⠀⠀⣰⢏⣤⠶⢀⣀⡀⠀⠀⣷⠀⠀⠀',
  '⠀⢠⡞⠛⣾⠀⣾⠉⣩⠙⣦⠀⠿⢳⡄⠀',
  '⠀⣾⣤⡀⠘⠶⣬⣭⣭⡴⠋⠀⠀⣠⣷⠀',
  '⠀⢹⡌⠙⠶⣤⣄⣀⣀⣀⣠⡴⠞⢩⡏⠀',
  '⠀⠀⠙⢦⣀⠀⠀⠉⠉⠁⠀⣀⡴⠋⠀⠀',
  '⠀⠀⠀⠀⠈⠙⠛⢻⡟⠛⠋⠁⠀⠀⠀⠀',
  '⣤⠶⠛⠛⠓⠶⣤⣸⡇⠀⠀⣀⣀⣀⣀⠀',
  '⠈⠳⢤⣀⣀⣀⣠⣽⣧⠶⠋⠉⠁⠀⣩⠟',
  '⠀⠀⠀⠈⠉⠉⠁⠘⣿⢦⣤⣤⠴⠞⠁⠀',
  '⠀⠀⠀⠀⠀⠀⠀⢰⡏⠀⠀⠀⠀⠀⠀⠀',
}

-- The home screen's menu; rose/startup.lua gives these keys their actions.
M.MENU = {
  { 'f', 'Find file' }, { 'r', 'Recent files' }, { 'g', 'Search text' }, { 'p', 'Projects' },
  { 's', 'Restore session' }, { 'n', 'New file' }, { 'c', 'Config' }, { 'h', 'Health check' }, { '?', 'Guide' }, { 'q', 'Quit' },
}

local len = vim.fn.strdisplaywidth

-- Lay items (each a list of { text, group } pieces) side by side, wrapping so no row is wider
-- than `width`, and center every row.
local function flow(items, width, gap)
  local rows, row, used = {}, {}, 0
  local function push()
    if #row > 0 then
      table.insert(row, 1, { string.rep(' ', math.floor((width - used) / 2)) })
      rows[#rows + 1] = row
    end
    row, used = {}, 0
  end
  for _, item in ipairs(items) do
    local size = 0
    for _, piece in ipairs(item) do size = size + len(piece[1]) end
    if used > 0 and used + gap + size > width then push() end
    if used > 0 then row[#row + 1] = { string.rep(' ', gap) }; used = used + gap end
    vim.list_extend(row, item)
    used = used + size
  end
  push()
  return rows
end

-- The latest version tag and the day it was made, or nil outside a tagged checkout.
local release
local function version()
  if release == nil then
    local dir = vim.fn.stdpath('config')
    local function git(...)
      local ok, job = pcall(vim.system, { 'git', '-C', dir, ... }, { text = true })
      return ok and vim.trim(job:wait().stdout or '') or ''
    end
    local tag = git('describe', '--tags', '--abbrev=0')
    release = tag ~= '' and git('for-each-ref', '--format=%(refname:short) · %(creatordate:format:%b %d, %Y)', 'refs/tags/' .. tag)
  end
  return release or nil
end

-- The health check in brief: all good, or which programs are missing.
local function health(width)
  local s = require('rose.health').summary()
  if #s.missing == 0 then
    return flow({ { { '✓ Health: all ' .. s.total .. ' tools found', 'RoseOk' } } }, width, 1)
  end
  local items = { { { ('⚠ Health: %d of %d missing:'):format(#s.missing, s.total), 'RoseTitle5' } } }
  for _, name in ipairs(s.missing) do items[#items + 1] = { { name, 'RoseTitle2' } } end
  return flow(items, width, 2)
end

-- The largest block (title, plus the health line and menu if wanted) that fits a window of this size, or nil.
-- Each line is a list of { text, highlight group } pieces.
function M.fit(width, height, menu)
  -- Try the fullest layout first: the rose goes first when space is short, then the menu.
  local layouts = menu and { { true, true }, { true, false }, { false, false } } or { { false, true }, { false, false } }
  for _, layout in ipairs(layouts) do
    local with_menu, with_rose = layout[1], layout[2]
    for _, art in ipairs({ BIG, SMALL }) do
      local w = 0
      for _, line in ipairs(art) do w = math.max(w, len(line)) end
      local lines = {}
      if with_rose then
        local pad = string.rep(' ', math.floor((w - len(ROSE[1])) / 2))
        for i, line in ipairs(ROSE) do
          -- red bloom, green stem and leaves
          lines[i] = { { pad }, { line, i <= #ROSE - 5 and 'RoseBloom' or 'RoseStem' } }
        end
        lines[#lines + 1] = {}
      end
      for i, line in ipairs(art) do
        lines[#lines + 1] = { { line, 'RoseTitle' .. (1 + math.floor((i - 1) * (#COLORS - 1) / (#art - 1) + 0.5)) } }
      end
      if with_menu then
        lines[#lines + 1] = {}
        local v = version()
        if v then vim.list_extend(lines, flow({ { { v, 'RoseTitle4' } } }, w, 1)) end
        vim.list_extend(lines, health(w))
        lines[#lines + 1] = {}
        local items = {}
        for _, item in ipairs(M.MENU) do
          items[#items + 1] = { { item[1], 'RoseTitle8' }, { ' ' .. item[2], 'RoseTitle2' } }
        end
        vim.list_extend(lines, flow(items, w, 4))
      end
      if width >= w + 4 and height >= #lines + 4 then
        return { lines = lines, width = w, left = math.floor((width - w) / 2), top = math.floor((height - #lines) / 2) - 1 }
      end
    end
  end
end

return M
