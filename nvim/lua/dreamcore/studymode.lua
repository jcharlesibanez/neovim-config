-- Study mode: coding like on paper. It's made of a few parts:
--   errors      inline errors (diagnostics) hidden          :errs toggles just this
--   diagram     the diagram on the right (C++ memory, Arche  :diagram / :diag toggles just this
--               reasoning)
--   completion  no completion popup
-- plus the tutor (dreamcore/tutor.lua), which opens with it in the bottom right.
--
-- :studymode turns them all on or all off together: if any part is off, everything goes on;
-- if everything is already on, everything goes off. While completion is off (that's what
-- vim.g.studymode means), a red italic note sits in the bottom right.
local M = {}
local RED = '#ff1a3a'

local function toast(on)
  require('dreamcore.toast').show(on and '✎ Study mode active' or '✎ Study mode off',
    { id = 'studymode', color = RED, order = 10, timeout = not on and 2500 or false })
end

local function errors_hidden() return not vim.diagnostic.is_enabled() end
local function diagram_on() return require('dreamcore.memdiag').state().enabled or false end

-- Everything on (true) or everything off (false). quiet: no toast (used by :refresh).
function M.set(on, quiet)
  vim.g.studymode = on
  vim.diagnostic.enable(not on)
  pcall(vim.lsp.inlay_hint.enable, false)
  local ok, cmp = pcall(require, 'cmp')
  if ok and on then cmp.close() end
  local memdiag, tutor = require('dreamcore.memdiag'), require('dreamcore.tutor')
  -- off only hides the tutor (the conversation stays until /tutor new or /tutor kill); it goes
  -- first so closing the diagram doesn't move it into a floating window on its way out
  if not on then tutor.hide() end
  if on and not diagram_on() then memdiag.enable() elseif not on and diagram_on() then memdiag.disable() end
  if on then tutor.open(false) end
  if not quiet then toast(on) end
end

function M.all_on() return vim.g.studymode and errors_hidden() and diagram_on() end

function M.toggle() M.set(not M.all_on()) end

-- :errs — show or hide inline errors on their own, study mode or not.
function M.toggle_errors()
  local show = errors_hidden()
  vim.diagnostic.enable(show)
  require('dreamcore.toast').show(show and 'errors shown' or 'errors hidden',
    { id = 'errs', color = RED, order = 11, timeout = 2000 })
end

function M.setup()
  vim.g.studymode = false
  require('dreamcore.memdiag').setup()
  require('dreamcore.tutor').setup()
  vim.api.nvim_create_user_command('StudyMode', M.toggle, { desc = 'Study mode: all parts on, or (if all on) all off' })
  vim.cmd([[cnoreabbrev <expr> studymode getcmdtype() == ':' && getcmdline() ==# 'studymode' ? 'StudyMode' : 'studymode']])
  vim.api.nvim_create_user_command('Errs', M.toggle_errors, { desc = 'Show/hide inline errors' })
  vim.cmd([[cnoreabbrev <expr> errs getcmdtype() == ':' && getcmdline() ==# 'errs' ? 'Errs' : 'errs']])
end

return M
