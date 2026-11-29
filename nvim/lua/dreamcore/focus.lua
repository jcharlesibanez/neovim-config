-- :focus — ambient focus mode. Just your code (and the memory diagram, if it's on) in a tab of
-- its own, everything else out of sight: no statusline, tabline, ruler or mode text, no
-- tutor, no splits. A faint λ breathes in the bottom-right corner as a Pomodoro timer:
-- 25 minutes of focus, then a 5-minute break (15 after every fourth), announced with a note.
-- During a break the λ breathes red.
--
--   :focus          start (or stop, if it's running)
--   :focus 50       focus blocks of 50 minutes instead of 25
--   :focus off      stop: your tabs, splits and settings come back as they were
--
-- Optional, in init.lua:
--   vim.g.focus_music = 'spotify:playlist:…'  start this in Spotify when focus starts (macOS)
--   vim.g.focus_asmr  = 3                      keyboard sounds (1-5) while focusing
local M = {}
local api = vim.api

local BREAK, LONG_BREAK, EVERY = 5, 15, 4
local S = nil -- the running session

local function toast(msg, color, timeout)
  require('dreamcore.toast').show(msg, { id = 'focus', color = color or '#ffffff', timeout = timeout or 6000, order = 95 })
end

local function mix(a, b, t)
  local function ch(x, s) return tonumber(x:sub(s, s + 1), 16) end
  local out = '#'
  for _, s in ipairs({ 2, 4, 6 }) do out = out .. ('%02x'):format(math.floor(ch(a, s) + (ch(b, s) - ch(a, s)) * t + 0.5)) end
  return out
end

-- ------------------------------------------------------------------------- the λ timer
local function draw()
  if not S then return end
  local now = vim.uv.now() / 1000
  local left = math.max(0, S.ends - now)
  local brk = S.phase == 'break'
  -- a slow breath: about 5.5 seconds in and out
  local breath = 0.5 - 0.5 * math.cos(2 * math.pi * now / 5.5)
  local lam = brk and mix('#3a0a12', '#ff1a3a', 0.35 + 0.65 * breath) or mix('#2c3038', '#f2f2f2', 0.25 + 0.75 * breath)
  api.nvim_set_hl(0, 'FocusLambda', { fg = lam, bold = true })
  api.nvim_set_hl(0, 'FocusTime', { fg = brk and '#8a2a3a' or '#4a505a' })
  api.nvim_set_hl(0, 'FocusBarOn', { fg = brk and mix('#5a1420', '#ff1a3a', 0.3 * breath) or mix('#3a3f48', '#8b949e', 0.4 * breath) })
  api.nvim_set_hl(0, 'FocusBarOff', { fg = '#22262c' })
  local sec = math.floor(left)
  local label = ('%s%d:%02d'):format(brk and 'break ' or '', math.floor(sec / 60), sec % 60)
  if label == S.label and S.win and api.nvim_win_is_valid(S.win) then return end -- only the colours changed
  S.label = label
  local w = math.max(10, vim.fn.strdisplaywidth(label) + 4)
  local done = 1 - left / S.length
  local filled = math.floor(done * w + 0.5)
  local lines = { ' λ  ' .. label, ' ' .. string.rep('━', filled) .. string.rep('─', w - filled) }
  if not (S.buf and api.nvim_buf_is_valid(S.buf)) then
    S.buf = api.nvim_create_buf(false, true)
    vim.bo[S.buf].bufhidden = 'wipe'
  end
  api.nvim_buf_set_lines(S.buf, 0, -1, false, lines)
  local ns = api.nvim_create_namespace('focus')
  api.nvim_buf_clear_namespace(S.buf, ns, 0, -1)
  api.nvim_buf_set_extmark(S.buf, ns, 0, 1, { end_col = 1 + #'λ', hl_group = 'FocusLambda' })
  api.nvim_buf_set_extmark(S.buf, ns, 0, 1 + #'λ', { end_col = #lines[1], hl_group = 'FocusTime' })
  api.nvim_buf_set_extmark(S.buf, ns, 1, 1, { end_col = 1 + filled * #'━', hl_group = 'FocusBarOn' })
  api.nvim_buf_set_extmark(S.buf, ns, 1, 1 + filled * #'━', { end_col = #lines[2], hl_group = 'FocusBarOff' })
  local cfg = { relative = 'editor', anchor = 'SE', row = vim.o.lines - vim.o.cmdheight, col = vim.o.columns - 1,
                width = w + 2, height = 2, style = 'minimal', focusable = false, zindex = 45, border = 'none' }
  if S.win and api.nvim_win_is_valid(S.win) then api.nvim_win_set_config(S.win, cfg)
  else
    cfg.noautocmd = true
    S.win = api.nvim_open_win(S.buf, false, cfg)
    vim.wo[S.win].winhighlight = 'Normal:FocusTime,NormalFloat:FocusTime'
    vim.wo[S.win].winblend = 0 -- FocusTime has no background: no box, just the λ, the time and the line
  end
end

local function start_phase(phase)
  S.phase = phase
  local minutes
  if phase == 'focus' then
    minutes = S.minutes
  else
    S.done = S.done + 1
    minutes = (S.done % EVERY == 0) and LONG_BREAK or BREAK
  end
  S.length = minutes * 60
  S.ends = vim.uv.now() / 1000 + S.length
  S.label = nil
  if phase == 'break' then
    toast(('☕ break · %d min · stand up, look away from the screen'):format(minutes), '#ff7a8c', 10000)
  elseif S.done > 0 then
    toast(('λ back to it · %d min'):format(minutes), '#ffffff', 6000)
  end
  draw()
end

local function tick()
  if not S then return end
  if vim.uv.now() / 1000 >= S.ends then start_phase(S.phase == 'focus' and 'break' or 'focus') end
  draw()
end

-- ------------------------------------------------------------------------- on / off
local OPTS = { 'laststatus', 'showtabline', 'ruler', 'showmode', 'showcmd' }

function M.start(minutes)
  if S then return end
  local memdiag, tutor = require('dreamcore.memdiag'), require('dreamcore.tutor')
  S = {
    minutes = minutes or 25, done = 0, started = vim.uv.now() / 1000,
    opts = {}, home_tab = api.nvim_get_current_tabpage(),
    diagram = memdiag.state().win ~= nil, tutor = tutor.is_open(),
  }
  for _, o in ipairs(OPTS) do S.opts[o] = vim.o[o] end
  -- a tab of its own with just this file; your layout waits in the other tab
  if S.diagram then memdiag.close_panel() end
  tutor.hide()
  local buf = api.nvim_get_current_buf()
  vim.cmd('tabnew')
  local scratch = api.nvim_get_current_buf()
  api.nvim_win_set_buf(0, buf)
  if scratch ~= buf and api.nvim_buf_is_valid(scratch) and api.nvim_buf_get_name(scratch) == '' then
    pcall(api.nvim_buf_delete, scratch, { force = true })
  end
  S.tab = api.nvim_get_current_tabpage()
  if S.diagram then memdiag.toggle_panel() end
  vim.o.laststatus, vim.o.showtabline, vim.o.ruler, vim.o.showmode, vim.o.showcmd = 0, 0, false, false, false
  -- music and keyboard sounds, if you've set them up
  if vim.g.focus_music and vim.fn.has('mac') == 1 then
    local music = require('dreamcore.music')
    if not music.active() then S.started_music = true; music.command(vim.g.focus_music) end
  end
  if vim.g.focus_asmr then
    local asmr = require('dreamcore.asmr')
    if not asmr.profile() then S.started_asmr = true; asmr.set(tostring(vim.g.focus_asmr)) end
  end
  S.timer = vim.uv.new_timer()
  S.timer:start(0, 90, vim.schedule_wrap(tick))
  start_phase('focus')
  toast(('λ focus · %d min · :focus again to stop'):format(S.minutes), '#ffffff', 5000)
  -- leaving the focus tab (gt, :tabclose) ends it, so nothing stays hidden by surprise
  S.au = api.nvim_create_autocmd({ 'TabEnter', 'TabClosed' }, { callback = function()
    vim.schedule(function()
      if S and not (api.nvim_tabpage_is_valid(S.tab) and api.nvim_get_current_tabpage() == S.tab) then M.stop() end
    end)
  end })
end

function M.stop()
  if not S then return end
  local s = S
  S = nil
  pcall(api.nvim_del_autocmd, s.au)
  if s.timer then s.timer:stop(); s.timer:close() end
  if s.win and api.nvim_win_is_valid(s.win) then api.nvim_win_close(s.win, true) end
  for o, v in pairs(s.opts) do vim.o[o] = v end
  local memdiag, tutor = require('dreamcore.memdiag'), require('dreamcore.tutor')
  if s.diagram then memdiag.close_panel() end
  if api.nvim_tabpage_is_valid(s.tab) and #api.nvim_list_tabpages() > 1 then
    local cur = api.nvim_get_current_tabpage()
    api.nvim_set_current_tabpage(s.tab)
    vim.cmd('tabclose')
    if cur ~= s.tab and api.nvim_tabpage_is_valid(cur) then api.nvim_set_current_tabpage(cur) end
  end
  if api.nvim_tabpage_is_valid(s.home_tab) then api.nvim_set_current_tabpage(s.home_tab) end
  if s.diagram then memdiag.toggle_panel() end
  if s.tutor then tutor.open(false) end
  if s.started_music then require('dreamcore.music').command('off') end
  if s.started_asmr then require('dreamcore.asmr').set('off') end
  local mins = math.floor((vim.uv.now() / 1000 - s.started) / 60 + 0.5)
  toast(('λ focused %d min · %d session%s'):format(mins, s.done, s.done == 1 and '' or 's'), '#ffffff', 5000)
end

function M.running() return S ~= nil end
function M._state() return S end -- for tests

function M.setup()
  api.nvim_create_user_command('Focus', function(o)
    local a = vim.trim(o.args)
    if a == 'off' or (a == '' and S) then return M.stop() end
    if S then return toast('focus is already on · :focus off to stop') end
    local n = tonumber(a)
    if a ~= '' and not (n and n >= 1 and n <= 240) then
      return vim.notify('Usage: :focus [minutes|off]', vim.log.levels.WARN)
    end
    M.start(n and math.floor(n) or nil)
  end, { nargs = '?', desc = 'Focus mode: just the code, a breathing λ Pomodoro timer',
    complete = function() return { 'off', '25', '50' } end })
  vim.cmd([[cnoreabbrev <expr> focus getcmdtype() == ':' && getcmdline() ==# 'focus' ? 'Focus' : 'focus']])
  api.nvim_create_autocmd('VimResized', { callback = function() if S then S.label = nil; draw() end end })
end

return M
