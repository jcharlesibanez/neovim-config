-- A solid window for the Quran on Hyprland. kitty paints the pixels left over around the text
-- grid (top and bottom), and every cell without its own colour, translucent. Neovim can't reach
-- the former, so while a Quran page is on screen we have Hyprland ignore this window's alpha.
local M = {}

local solid -- address of our window while it's forced solid

local function hyprctl(...)
  local cmd = { "hyprctl", ... }
  local ok, r = pcall(function() return vim.system(cmd, { text = true }):wait(1000) end)
  if ok and r.code == 0 then return vim.trim(r.stdout or "") end
end

-- The terminal window this Neovim runs in: the one owned by our nearest ancestor process. One
-- kitty process can own several windows; then it's the most recently focused. nil in tmux.
local function find_window()
  local ok, clients = pcall(vim.json.decode, hyprctl("clients", "-j") or "")
  if not ok then return end
  local pid = vim.fn.getpid()
  while pid and pid > 1 do
    local best
    for _, c in ipairs(clients) do
      if c.pid == pid and (not best or c.focusHistoryID < best.focusHistoryID) then best = c end
    end
    if best then return best.address end
    local f = io.open("/proc/" .. pid .. "/stat")
    if not f then return end
    local stat = f:read("*a")
    f:close()
    pid = tonumber(stat:match("^.*%) %S+ (%d+)"))
  end
end

local function set_prop(address, value)
  local lua = ("hl.dsp.window.set_prop({ window = 'address:%s', prop = 'force_rgbx', value = '%s' })")
    :format(address, value)
  -- the second form is for a Hyprland still on the old (non-Lua) config
  return hyprctl("dispatch", lua) == "ok"
    or hyprctl("dispatch", "setprop", "address:" .. address, "force_rgbx", value) == "ok"
end

local function off()
  if solid then set_prop(solid, "unset") end
  solid = nil
end

local function showing()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "quran" then return true end
  end
  return false
end

local function update()
  if not showing() then return off() end
  if solid then return end
  local address = find_window()
  if address and set_prop(address, "1") then solid = address end
end

function M.setup()
  if not vim.env.HYPRLAND_INSTANCE_SIGNATURE then return end
  local group = vim.api.nvim_create_augroup("quran_solid", { clear = true })
  -- scheduled: the filetype is set, and closed windows are gone, by the time it looks
  local later = vim.schedule_wrap(update)
  vim.api.nvim_create_autocmd({ "FileType", "BufWinEnter", "WinEnter", "WinClosed", "BufWipeout", "TabEnter",
    "VimResume", "UIEnter" }, { group = group, callback = function() later() end })
  vim.api.nvim_create_autocmd({ "VimLeavePre", "VimSuspend" }, { group = group, callback = off })
end

return M
