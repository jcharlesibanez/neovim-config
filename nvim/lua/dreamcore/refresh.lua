-- :refresh — restart Neovim in place with the latest config, and come back exactly where
-- you were: same tabs, splits, files, cursor positions and working directory, study mode,
-- the memory diagram and the tutor's conversation. No intro on the way back.
--   :refresh!  don't ask, even if terminals (shells, agent panels) are still running.
--
-- Neovim 0.11 can't restart itself, so a small wrapper does it: scripts/refresh/nvim, linked
-- as ~/.local/bin/nvim. :refresh writes a session file and quits with code 75; the wrapper
-- starts nvim again on that session.
--
-- Auto-update: shortly after startup (and every hour) the config checks GitHub. If it's
-- behind and it's safe (no edits to tracked files, and a plain fast-forward), it pulls
-- and says so; :refresh applies it. It never stashes, resets or overwrites anything; for
-- that there's :update. :refresh also pulls first, the same safe way.
-- vim.g.auto_update = false turns the background check off.
--
-- :versions — switch Neovim to an earlier release of this config (any vX.Y.Z tag), and back.
--   :versions            pick from the list (newest first, ● = the one running)
--   :versions v2.7.4     switch straight to that one
--   :versions latest     back to your own copy of the config (the newest, with your edits)
--   :versions clean      delete the old versions' copies and the plugins they downloaded
-- Your copy is never touched: each old version is a git worktree in ~/.local/share/nvim/versions
-- and runs under its own NVIM_APPNAME (lambda-v2.7.4), with its own plugins and data. The first
-- switch to a version downloads its plugins. Versions before v3 have no :versions, so in those
-- just quit: the next `nvim` is your own config again.
local M = {}
local api = vim.api

-- Fixed paths (not stdpath()), so they're the same in every version the wrapper starts.
local STATE_HOME = (vim.env.XDG_STATE_HOME or (vim.env.HOME .. '/.local/state')) .. '/nvim'
local DATA_HOME = vim.env.XDG_DATA_HOME or (vim.env.HOME .. '/.local/share')
local CONFIG_HOME = vim.env.XDG_CONFIG_HOME or (vim.env.HOME .. '/.config')
local CACHE_HOME = vim.env.XDG_CACHE_HOME or (vim.env.HOME .. '/.cache')
local DIR = STATE_HOME .. '/refresh'
local VERSION_FILE = DIR .. '/version' -- tells the wrapper which version to start next
local VERSIONS = DATA_HOME .. '/nvim/versions'
local APP_PREFIX = 'lambda-'
local SESSION = DIR .. '/session.vim'
local EXTRA = DIR .. '/extra.json'
local EXIT_RESTART = 75 -- the wrapper's "start me again"

local function toast(msg, timeout)
  require('dreamcore.toast').show(msg, { id = 'refresh', color = '#ffffff', timeout = timeout or 4000, order = 100 })
end

-- ------------------------------------------------------------------------- update
local function git(args, cb)
  local cmd = vim.list_extend({ 'git', '-C', vim.fn.stdpath('config') }, args)
  if not cb then
    local r = vim.system(cmd, { text = true, timeout = 15000 }):wait()
    return r.code == 0, vim.trim(r.stdout or '')
  end
  vim.system(cmd, { text = true, timeout = 30000 }, vim.schedule_wrap(function(r)
    cb(r.code == 0, vim.trim(r.stdout or ''))
  end))
end

-- Fast-forward to the GitHub version if that can't lose anything. sync = wait for it.
-- cb(before, after) when it updated; nothing otherwise.
function M.update(sync, cb)
  local steps = {
    { 'rev-parse', '--abbrev-ref', '@{u}' },       -- the branch is on GitHub
    { 'status', '--porcelain', '--untracked-files=no' }, -- and nothing tracked is edited
    { 'fetch', '--quiet', '--tags' },
    { 'rev-list', '--count', 'HEAD..@{u}' },        -- behind?
    { 'merge-base', '--is-ancestor', 'HEAD', '@{u}' }, -- only behind, not split off
    { 'merge', '--ff-only', '--quiet', '@{u}' },
  }
  local before
  local function step(i)
    if i == 1 then before = require('dreamcore.workbench').version() end
    if i > #steps then
      local after = require('dreamcore.workbench').version()
      if cb then cb(before, after) end
      return
    end
    local function check(ok, out)
      if not ok then return end
      if i == 2 and out ~= '' then return end
      if i == 4 and tonumber(out) == 0 then return end
      step(i + 1)
    end
    if sync then check(git(steps[i])) else git(steps[i], check) end
  end
  step(1)
end

local function auto_update()
  if vim.g.auto_update == false then return end
  M.update(false, function(before, after)
    toast(('Config updated %s → %s · :refresh to apply'):format(before, after), 8000)
  end)
end

-- ------------------------------------------------------------------------- refresh
local function running_terminals()
  local n = 0
  for _, b in ipairs(api.nvim_list_bufs()) do
    if vim.bo[b].buftype == 'terminal' then
      local job = vim.b[b].terminal_job_id
      if job and vim.fn.jobwait({ job }, 0)[1] == -1 then n = n + 1 end
    end
  end
  return n
end

-- Panels (diagram, tutor, explorer, terminals, floats) come back from their own state,
-- not from the session file, so they're closed before it's written.
local function close_panels()
  for _, w in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(w) and api.nvim_win_get_config(w).relative ~= '' then pcall(api.nvim_win_close, w, true) end
  end
  for _, tab in ipairs(api.nvim_list_tabpages()) do
    for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
      local b = api.nvim_win_get_buf(w)
      local bt = vim.bo[b].buftype
      if bt ~= '' and bt ~= 'help' then
        if #api.nvim_tabpage_list_wins(tab) > 1 then pcall(api.nvim_win_close, w, true)
        else api.nvim_win_call(w, function() vim.cmd('enew') end) end
      end
    end
  end
end

-- Everything that has to be true before quitting to restart. what: 'refresh' / 'switch'.
local function ready(what, bang)
  if vim.env.NVIM_REFRESH_WRAPPER ~= '1' then
    vim.notify(what .. ': this nvim wasn\'t started through ~/.local/bin/nvim, so it can\'t restart itself. Quit and run nvim from a terminal (scripts/setup.sh sets that up).', vim.log.levels.ERROR)
    return false
  end
  vim.cmd('silent! wall')
  local unsaved = {}
  for _, b in ipairs(api.nvim_list_bufs()) do
    if vim.bo[b].buflisted and vim.bo[b].buftype == '' and vim.bo[b].modified then
      unsaved[#unsaved + 1] = api.nvim_buf_get_name(b) ~= '' and vim.fn.fnamemodify(api.nvim_buf_get_name(b), ':t') or '[No Name]'
    end
  end
  if #unsaved > 0 then
    vim.notify(what .. ': unsaved changes in ' .. table.concat(unsaved, ', ') .. '. Save or discard them first.', vim.log.levels.ERROR)
    return false
  end
  local terms = running_terminals()
  if terms > 0 and not bang then
    local ok = vim.fn.confirm(('%d terminal%s (shells, agent panels) will close. %s anyway?'):format(terms, terms == 1 and '' or 's',
      what == 'refresh' and 'Refresh' or 'Switch'), '&Yes\n&No', 2)
    if ok ~= 1 then return false end
  end
  return true
end

function M.refresh(opts)
  if not ready('refresh', opts.bang) then return end

  toast('Refreshing…', false)
  vim.cmd.redraw()
  M.update(true) -- pull the latest config first, if that's safe

  local extra = {
    studymode = vim.g.studymode or false,
    errors_hidden = not vim.diagnostic.is_enabled(),
    diagram = require('dreamcore.memdiag').state().enabled or false,
    tutor = (function() local t = require('dreamcore.tutor'); t.autosave(); return t.snapshot() end)(),
  }
  require('dreamcore.studymode').set(false, true) -- everything off before saving (puts diagnostics back)
  close_panels()
  vim.fn.mkdir(DIR, 'p')
  vim.fn.writefile({ vim.json.encode(extra) }, EXTRA)
  local so = vim.o.sessionoptions
  vim.o.sessionoptions = 'buffers,curdir,folds,help,tabpages,winsize'
  vim.cmd('mksession! ' .. vim.fn.fnameescape(SESSION))
  vim.o.sessionoptions = so
  vim.cmd('cquit ' .. EXIT_RESTART)
end

-- ------------------------------------------------------------------------- versions
local function vgit(args)
  local cmd = vim.list_extend({ 'git', '-C', vim.fn.resolve(vim.fn.stdpath('config')) }, args)
  local r = vim.system(cmd, { text = true, timeout = 60000 }):wait()
  return r.code == 0, vim.trim(r.stdout or ''), vim.trim(r.stderr or '')
end

local function tags()
  local ok, out = vgit({ 'tag', '--list', 'v*', '--sort=-v:refname' })
  return ok and vim.split(out, '\n', { trimempty = true }) or {}
end

-- The version running now: a tag, or 'latest' (your own copy).
local function running()
  local app = vim.env.NVIM_APPNAME or ''
  return app:sub(1, #APP_PREFIX) == APP_PREFIX and app:sub(#APP_PREFIX + 1) or 'latest'
end

local function label(tag)
  local names = require('dreamcore.workbench').codenames
  local name = names[tonumber(tag:match('^v(%d+)%.'))]
  return tag .. (name and (' ' .. name) or '')
end

-- A version's own copy (git worktree) and the config dir NVIM_APPNAME points at.
local function prepare(tag)
  local wt = VERSIONS .. '/' .. tag
  if vim.fn.isdirectory(wt) == 0 then
    vim.fn.mkdir(VERSIONS, 'p')
    local ok, _, err = vgit({ 'worktree', 'add', '--detach', '--force', wt, tag })
    if not ok then return nil, err ~= '' and err or 'git worktree add failed' end
  end
  local link = CONFIG_HOME .. '/' .. APP_PREFIX .. tag
  if vim.fn.isdirectory(link) == 0 then
    vim.fn.delete(link) -- a dangling link left behind
    local ok, err = vim.uv.fs_symlink(wt .. '/nvim', link)
    if not ok then return nil, err end
  end
  return APP_PREFIX .. tag
end

function M.switch(target, bang)
  target = target == 'latest' and target or (target:match('^v') and target or 'v' .. target)
  if target == running() then return vim.notify('versions: already on ' .. (target == 'latest' and 'your own copy' or label(target))) end
  if target ~= 'latest' and not vim.tbl_contains(tags(), target) then
    return vim.notify('versions: no version ' .. target .. ' (:versions lists them)', vim.log.levels.ERROR)
  end
  if not ready('switch', bang) then return end
  local app = 'latest'
  if target ~= 'latest' then
    toast('Getting ' .. label(target) .. ' ready…', false)
    vim.cmd.redraw()
    local err
    app, err = prepare(target)
    if not app then
      toast('versions: ' .. tostring(err):match('[^\n]*'), 6000)
      return
    end
  end
  pcall(function() require('dreamcore.tutor').autosave() end)
  -- the wrapper reads: which NVIM_APPNAME to start (or latest), then the file to open
  -- the file you're on: this window's, or else any window showing a file
  local file = ''
  local wins = api.nvim_tabpage_list_wins(0)
  table.insert(wins, 1, api.nvim_get_current_win())
  for _, w in ipairs(wins) do
    local b = api.nvim_win_get_buf(w)
    local name = api.nvim_buf_get_name(b)
    if vim.bo[b].buftype == '' and name ~= '' and vim.fn.filereadable(name) == 1 then file = name break end
  end
  vim.fn.mkdir(DIR, 'p')
  vim.fn.delete(DIR .. '/session.vim')
  vim.fn.writefile({ app, file }, VERSION_FILE)
  vim.cmd('cquit ' .. EXIT_RESTART)
end

function M.versions_menu()
  local now = running()
  local items = { 'latest' }
  vim.list_extend(items, tags())
  vim.ui.select(items, {
    prompt = 'Switch Neovim to',
    format_item = function(t)
      local mark = t == now and '● ' or '  '
      if t == 'latest' then return mark .. 'latest · your own copy (' .. require('dreamcore.workbench').version() .. ')' end
      return mark .. label(t)
    end,
  }, function(choice)
    if choice then vim.schedule(function() M.switch(choice) end) end -- after the picker has closed
  end)
end

-- Delete every old version's copy and what it downloaded (plugins, data, cache).
function M.clean_versions()
  local found = {}
  if vim.fn.isdirectory(VERSIONS) == 1 then
    for name in vim.fs.dir(VERSIONS) do
      if name ~= running() then found[#found + 1] = name end
    end
  end
  if #found == 0 then return vim.notify('versions: nothing to clean') end
  local ok = vim.fn.confirm(('Delete %d old version%s (%s) and the plugins they downloaded? Your own config isn\'t touched.')
    :format(#found, #found == 1 and '' or 's', table.concat(found, ', ')), '&Delete\n&Cancel', 2)
  if ok ~= 1 then return end
  for _, tag in ipairs(found) do
    vgit({ 'worktree', 'remove', '--force', VERSIONS .. '/' .. tag })
    vim.fn.delete(VERSIONS .. '/' .. tag, 'rf')
    local app = APP_PREFIX .. tag
    vim.fn.delete(CONFIG_HOME .. '/' .. app) -- the link only
    for _, base in ipairs({ DATA_HOME, STATE_HOME:gsub('/nvim$', ''), CACHE_HOME }) do
      if vim.fn.isdirectory(base .. '/' .. app) == 1 then vim.fn.delete(base .. '/' .. app, 'rf') end
    end
  end
  vgit({ 'worktree', 'prune' })
  vim.notify(('versions: deleted %d old version%s'):format(#found, #found == 1 and '' or 's'))
end

-- After the wrapper restarted us: put study mode, the diagram and the tutor back.
local function restore()
  vim.env.NVIM_REFRESHED = nil -- shells you open from here on are ordinary
  local ok, extra = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(EXTRA), '\n')) end)
  vim.fn.delete(SESSION)
  vim.fn.delete(EXTRA)
  if not ok or type(extra) ~= 'table' then return end
  vim.schedule(function()
    local tutor = require('dreamcore.tutor')
    if extra.tutor and (#(extra.tutor.messages or {}) > 0 or #(extra.tutor.files or {}) > 0) then tutor.restore(extra.tutor) end
    -- each part comes back as it was, including a partial study mode (e.g. :errs shown)
    if extra.studymode then require('dreamcore.studymode').set(true) end
    vim.diagnostic.enable(not extra.errors_hidden)
    local memdiag = require('dreamcore.memdiag')
    if extra.diagram and not memdiag.state().enabled then memdiag.enable()
    elseif not extra.diagram and memdiag.state().enabled then memdiag.disable() end
    if extra.tutor and extra.tutor.open and not tutor.is_open() then tutor.open(false) end
    if not extra.studymode then toast('Refreshed · ' .. require('dreamcore.workbench').version(), 2500) end
  end)
end

function M.setup()
  api.nvim_create_user_command('Refresh', M.refresh, { bang = true, desc = 'Restart Neovim with the latest config, keeping your layout' })
  vim.cmd([[cnoreabbrev <expr> refresh getcmdtype() == ':' && getcmdline() ==# 'refresh' ? 'Refresh' : 'refresh']])
  api.nvim_create_user_command('Versions', function(o)
    local a = vim.trim(o.args)
    if a == '' then return M.versions_menu() end
    if a == 'clean' then return M.clean_versions() end
    M.switch(a, o.bang)
  end, { nargs = '?', bang = true, desc = 'Switch to an earlier version of this config, or back (latest)',
    complete = function(arg)
      local out = { 'latest', 'clean' }
      vim.list_extend(out, tags())
      return vim.tbl_filter(function(t) return t:find(arg, 1, true) == 1 end, out)
    end })
  vim.cmd([[cnoreabbrev <expr> versions getcmdtype() == ':' && getcmdline() ==# 'versions' ? 'Versions' : 'versions']])
  if running() ~= 'latest' then
    vim.defer_fn(function() toast('Running ' .. label(running()) .. ' · :versions latest to go back', 6000) end, 1500)
  end
  if vim.env.NVIM_REFRESHED == '1' then
    if vim.v.vim_did_enter == 1 then restore()
    else api.nvim_create_autocmd('VimEnter', { once = true, callback = restore }) end
  end
  vim.defer_fn(auto_update, 5000)
  local t = vim.uv.new_timer()
  t:start(3600000, 3600000, vim.schedule_wrap(auto_update))
end

return M
