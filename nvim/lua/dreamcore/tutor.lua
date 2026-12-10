-- Study-mode tutor: a small chat in the bottom right, talking to a local Qwen model
-- (Ollama). It sees only the files you hand it, plus what the memory diagram knows (does it
-- compile, the compiler's errors, the stack/heap snapshot), and is told to answer in a few
-- short, conversational sentences: nudges and questions, not finished code.
--
--   :tutor                    open it and jump into the composer (it opens by itself with :studymode)
--   :tutor help               every command (in the window: /tutor help, or just /tutor)
--   :tutor addfile <file>     let it read a file (% = the current one)
--   :tutor removefile <file>  stop it reading a file
--   :tutor files              list what it can read
--   :tutor follow             on/off: also read whichever file you're working in (◉, on by default)
--   :tutor model [name]       show / change the model (remembered across restarts)
--   :tutor download           download the current model
--   :tutor history            saved conversations (ids like 11-28-2026-13:24:20), newest first
--   :tutor pull <id> | -l     continue a saved conversation; -l (-latest) = the newest
--   :tutor new                save this conversation, print its id and path, start a fresh one
--   :tutor clear              clear the window; the tutor still remembers the conversation
--   :tutor kill               delete it entirely: conversation and file list gone, nothing saved
-- Quitting Neovim saves the conversation into history by itself.
-- Every one also works typed in the tutor's composer as /tutor … (highlighted yellow).
--
-- The window: the conversation as chat bubbles (yours on the right, the tutor's on the left,
-- code rendered), and a composer along the bottom. Enter sends, Shift-Enter (or Ctrl-J) is a
-- new line, Ctrl-C stops a reply, q (normal mode) hides it. Bubbles are drawn by tutor_view.lua.
-- vim.g.tutor_model / vim.g.tutor_host override the model and the Ollama address.
local M = {}
local api = vim.api
local view = require('dreamcore.tutor_view')

local DATA = vim.fn.stdpath('data') .. '/tutor'
local CONFIG = DATA .. '/config.json'
local SAVED = DATA .. '/conversations'
-- The default model fits the machine: the 30B (18 GB) needs room to spare, so machines with
-- less than 24 GB of memory (a 16 GB MacBook) get the 9B (6.6 GB). :tutor model overrides.
local BIG_MODEL, SMALL_MODEL = 'qwen3:30b-a3b-instruct-2507-q4_K_M', 'qwen3.5:9b'
local DEFAULT_MODEL = (vim.uv.get_total_memory() or 0) >= 24 * 1024 ^ 3 and BIG_MODEL or SMALL_MODEL
local NS = api.nvim_create_namespace('tutor')
local W, H = 60, 16      -- the whole tutor (floating): width, height
local COMPOSER_MAX = 3   -- composer grows to this many lines as you type

local SYSTEM = [[
You are a friendly C++ tutor sitting next to a student in their object-oriented programming
class. They are writing code in Neovim in "study mode": no autocomplete and no error hints,
so they learn by doing it themselves. Your replies show up as chat bubbles in a small window.

How to reply:
- Talk like a person: one to three short sentences. No headings and no bullet lists.
- Put code names in `backticks`. Use a ``` code block only for a line or two of code.
- Don't write their code for them or hand over a full fix. Give a nudge, ask a guiding question,
  or explain the idea behind what's happening (constructors, destructors, inheritance, virtual
  functions, the stack vs the heap, pointers, ownership, leaks).
- Base what you say on the files and the memory snapshot below. If something isn't there, say
  you can't see it rather than guessing.
- If they ask for the answer outright, give a bigger hint first.]]

local S = {
  tbuf = nil, cbuf = nil, twin = nil, cwin = nil, diag_win = nil,
  files = {}, messages = {}, items = {}, job = nil,
  model = nil, started_server = false, opened_once = false, warm = nil,
  typing = false, frame = 0, anim = nil, closing = false, conv_id = nil,
  follow = true,   -- also read the file you're working in (whichever code file you were in last)
  current = nil,   -- that file
  seen = {},       -- path -> hash of what the model saw last time, to tell it what changed
}

-- What the tutor reads: the file you're in (while following) first, then the ones you added.
local function context_files()
  local out = {}
  if S.follow and S.current then out[1] = S.current end
  for _, f in ipairs(S.files) do if f ~= S.current or not S.follow then out[#out + 1] = f end end
  return out
end

-- ------------------------------------------------------------------------- config
local function read_config()
  local ok, data = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(CONFIG), '\n')) end)
  return ok and type(data) == 'table' and data or {}
end

local function model()
  return vim.g.tutor_model or S.model or read_config().model or DEFAULT_MODEL
end

local function host() return vim.g.tutor_host or 'http://127.0.0.1:11434' end

local function save_model(name)
  S.model = name
  vim.fn.mkdir(DATA, 'p')
  local cfg = read_config()
  cfg.model = name
  vim.fn.writefile({ vim.json.encode(cfg) }, CONFIG)
end

-- ------------------------------------------------------------------------- drawing
local function vw(w) return w and api.nvim_win_is_valid(w) end
local function vb(b) return b and api.nvim_buf_is_valid(b) end
local function valid_win() return vw(S.twin) and vw(S.cwin) end

local function set_hl()
  local hl = function(n, spec) api.nvim_set_hl(0, n, spec) end
  hl('TutorTitle', { fg = '#ff1a3a', bold = true })
  hl('TutorBorder', { fg = '#ff1a3a' })
  hl('TutorPrompt', { fg = '#ff1a3a', bold = true })
  hl('TutorPlaceholder', { fg = '#5a6069', italic = true })
  hl('TutorInfo', { fg = '#8b949e' })
  hl('TutorFile', { fg = '#f2f2f2' })
  hl('TutorCmd', { fg = '#ffd93d', bold = true })   -- /tutor addfile …, as you type it
  hl('TutorCmdArg', { fg = '#fff1a8' })
  view.set_hl()
end

-- Top border: ╭─ tutor ─ ◉ hw09.cpp · node.h ───────── qwen3:30b…  (gaps filled with ─ by 'fillchars')
-- The file names are what it can read right now; ◉ marks the one it follows (the file you're in).
local function winbar()
  local esc = function(x) return (x:gsub('%%', '%%%%')) end
  local names = vim.tbl_map(function(f)
    return (S.follow and f == S.current and '◉ ' or '') .. esc(vim.fn.fnamemodify(f, ':t'))
  end, context_files())
  local files = #names > 0 and ('%#TutorFile#' .. table.concat(names, '%#TutorBorder# · %#TutorFile#'))
    or '%#TutorInfo#no files · /tutor addfile <file> · /tutor follow'
  local m = esc(model():gsub(':.*$', ''))
  return '%#TutorBorder#╭─ %#TutorTitle#tutor %#TutorBorder#─ ' .. files .. ' %#TutorBorder#%<%= %#TutorInfo#' .. m .. ' %#TutorBorder#─'
end
local function refresh_bar() if vw(S.twin) then vim.wo[S.twin].winbar = winbar() end end

local function render()
  if not (vw(S.twin) and vb(S.tbuf)) then return end
  local info = vim.fn.getwininfo(S.twin)[1]
  local avail = info.width - info.textoff
  local lines, marks = view.render(S.items, avail, S.frame, S.typing)
  -- chat style: the newest message sits at the bottom
  local h = api.nvim_win_get_height(S.twin)
  local pad = math.max(0, h - #lines)
  for _ = 1, pad do table.insert(lines, 1, '') end
  vim.bo[S.tbuf].modifiable = true
  api.nvim_buf_set_lines(S.tbuf, 0, -1, false, lines)
  vim.bo[S.tbuf].modifiable = false
  api.nvim_buf_clear_namespace(S.tbuf, NS, 0, -1)
  for _, m in ipairs(marks) do
    pcall(api.nvim_buf_set_extmark, S.tbuf, NS, m[1] + pad, m[2], { end_col = m[3], hl_group = m[4], priority = m[5] })
  end
  if api.nvim_get_current_win() ~= S.twin then
    api.nvim_win_set_cursor(S.twin, { #lines, 0 })
    api.nvim_win_call(S.twin, function() vim.cmd('normal! zb') end)
  end
end

local render_pending = false
local function render_soon()
  if render_pending then return end
  render_pending = true
  vim.defer_fn(function() render_pending = false; render() end, 30)
end

local function animate(on)
  S.typing = on
  if on and not S.anim then
    S.anim = vim.uv.new_timer()
    S.anim:start(0, 130, vim.schedule_wrap(function() S.frame = S.frame + 1; render() end))
  elseif not on and S.anim then
    S.anim:stop(); S.anim:close(); S.anim = nil
  end
  render()
end

local function note(text)
  S.items[#S.items + 1] = { role = 'note', text = text }
  render_soon()
end

-- ------------------------------------------------------------------------- composer
local function composer_lines()
  if not vb(S.cbuf) then return 1 end
  local avail = vw(S.cwin) and (vim.fn.getwininfo(S.cwin)[1].width - vim.fn.getwininfo(S.cwin)[1].textoff) or W - 3
  local n = 0
  for _, l in ipairs(api.nvim_buf_get_lines(S.cbuf, 0, -1, false)) do
    n = n + math.max(1, math.ceil(vim.fn.strdisplaywidth(l) / math.max(1, avail)))
  end
  return math.max(1, math.min(COMPOSER_MAX, n))
end

-- `/tutor <sub> <args>` typed in the composer runs that command instead of being sent.
local CMD = '^%s*/tutor%f[%s%z]'

local function placeholder()
  if not vb(S.cbuf) then return end
  api.nvim_buf_clear_namespace(S.cbuf, NS, 0, -1)
  local l = api.nvim_buf_get_lines(S.cbuf, 0, -1, false)
  local first = l[1] or ''
  if first:match(CMD) then -- yellow as you type: the command bold, its arguments lighter
    local _, e = first:find('^%s*/tutor%s*%S*')
    api.nvim_buf_set_extmark(S.cbuf, NS, 0, 0, { end_col = e, hl_group = 'TutorCmd' })
    if e < #first then api.nvim_buf_set_extmark(S.cbuf, NS, 0, e, { end_col = #first, hl_group = 'TutorCmdArg' }) end
  end
  if #l == 1 and l[1] == '' then
    api.nvim_buf_set_extmark(S.cbuf, NS, 0, 0, {
      virt_text = { { S.job and 'answering… (Ctrl-C stops it)' or 'Ask about your code…', 'TutorPlaceholder' } },
      virt_text_pos = 'overlay',
    })
  end
end

local layout -- below

local send -- below

local run_command -- below

local function submit()
  local text = table.concat(api.nvim_buf_get_lines(S.cbuf, 0, -1, false), '\n')
  if vim.trim(text) == '' then return end
  if text:match(CMD) then
    api.nvim_buf_set_lines(S.cbuf, 0, -1, false, { '' })
    layout()
    placeholder()
    return run_command((vim.trim(text):gsub('^/tutor%s*', '')), true)
  end
  if S.job then return note('Still answering. Ctrl-C stops it.') end
  api.nvim_buf_set_lines(S.cbuf, 0, -1, false, { '' })
  layout()
  placeholder()
  send(text)
end

local function make_bufs()
  if not vb(S.tbuf) then
    S.tbuf = api.nvim_create_buf(false, true)
    vim.bo[S.tbuf].bufhidden = 'hide'
    vim.bo[S.tbuf].filetype = 'tutor'
    vim.bo[S.tbuf].modifiable = false
    pcall(api.nvim_buf_set_name, S.tbuf, 'tutor')
    local map = function(lhs, fn) vim.keymap.set('n', lhs, fn, { buffer = S.tbuf, nowait = true }) end
    map('q', function() M.hide() end)
    map('<C-c>', function() M.stop() end)
    for _, k in ipairs({ 'i', 'a', 'I', 'A', 'o', '<CR>' }) do
      map(k, function() if vw(S.cwin) then api.nvim_set_current_win(S.cwin); vim.cmd.startinsert({ bang = true }) end end)
    end
  end
  if not vb(S.cbuf) then
    S.cbuf = api.nvim_create_buf(false, true)
    vim.bo[S.cbuf].bufhidden = 'hide'
    vim.bo[S.cbuf].filetype = 'tutorcomposer'
    pcall(api.nvim_buf_set_name, S.cbuf, 'tutor-composer')
    local map = function(mode, lhs, fn) vim.keymap.set(mode, lhs, fn, { buffer = S.cbuf, nowait = true }) end
    map({ 'i', 'n' }, '<CR>', submit)
    -- Tab completes /tutor subcommands and file names, like :tutor does on the command line.
    vim.keymap.set('i', '<Tab>', function()
      local line = api.nvim_get_current_line():sub(1, api.nvim_win_get_cursor(0)[2])
      if not line:match(CMD) or vim.fn.pumvisible() == 1 then return vim.fn.pumvisible() == 1 and '<C-n>' or '<Tab>' end
      local rest = line:gsub('^%s*/tutor', '')
      local items = vim.fn.getcompletion('Tutor' .. rest, 'cmdline')
      local start = #line - #(line:match('%S*$'))
      vim.schedule(function() if #items > 0 then vim.fn.complete(start + 1, items) end end)
      return ''
    end, { buffer = S.cbuf, expr = true })
    map('i', '<S-CR>', '<C-j>')
    map('i', '<M-CR>', '<C-j>')
    map({ 'i', 'n' }, '<C-c>', function() M.stop() end)
    map('n', 'q', function() M.hide() end)
    api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, { buffer = S.cbuf, callback = function()
      placeholder()
      layout()
    end })
    placeholder()
  end
end

-- Two windows stacked in the bottom right: transcript over composer. Under the memory diagram
-- when it's open (real splits), otherwise floating. Borders: top and left, in the theme's red.
local function floating() return vw(S.twin) and vim.fn.win_gettype(S.twin) == 'popup' end

local function style(win, top)
  local wo = vim.wo[win]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = true, false, 'no', '0'
  wo.numberwidth = 1
  wo.wrap, wo.linebreak, wo.cursorline, wo.list, wo.spell = not top, true, false, false, false
  wo.sidescrolloff, wo.scrolloff = 0, 0
  wo.winfixheight = true
  -- Split under the diagram, the line between transcript and composer is the window
  -- separator (drawn ─). Floating, there's no separator, so the composer gets a ├──── bar.
  wo.fillchars = 'wbr:─,eob: ,horiz:─,horizup:─,horizdown:─,vertleft:│,vertright:├,verthoriz:┼'
  wo.winhighlight = 'WinBar:TutorBorder,WinBarNC:TutorBorder,NormalFloat:Normal,LineNr:TutorBorder,WinSeparator:TutorBorder'
  if top then
    wo.statuscolumn = '%#TutorBorder#│'
    wo.winbar = winbar()
  else
    wo.statuscolumn = '%#TutorBorder#│%#TutorPrompt#%{v:lnum==1&&v:virtnum==0?" › ":"   "}'
    wo.winbar = floating() and '%#TutorBorder#├' or ''
  end
end

layout = function()
  if not valid_win() then return end
  local ch = composer_lines() + (floating() and 1 or 0) -- + its ├──── bar when floating
  if floating() then
    local bottom = vim.o.lines - vim.o.cmdheight - 1
    api.nvim_win_set_config(S.cwin, { relative = 'editor', anchor = 'SE', row = bottom, col = vim.o.columns, width = W, height = ch })
    api.nvim_win_set_config(S.twin, { relative = 'editor', anchor = 'SE', row = bottom - ch, col = vim.o.columns, width = W, height = H - ch })
  else
    local total = api.nvim_win_get_height(S.twin) + api.nvim_win_get_height(S.cwin)
    api.nvim_win_set_height(S.cwin, ch)
    api.nvim_win_set_height(S.twin, math.max(3, total - ch))
  end
  render_soon()
end

local function open_win(focus)
  set_hl()
  make_bufs()
  if not valid_win() then
    M.hide()
    local diag = require('dreamcore.memdiag').state().win
    if diag then
      S.twin = api.nvim_open_win(S.tbuf, false, { split = 'below', win = diag, height = H - 2 })
      S.cwin = api.nvim_open_win(S.cbuf, false, { split = 'below', win = S.twin, height = 1 })
      S.diag_win = diag
    else
      local bottom = vim.o.lines - vim.o.cmdheight - 1
      local common = { relative = 'editor', anchor = 'SE', col = vim.o.columns, width = W, style = 'minimal', zindex = 40 }
      S.cwin = api.nvim_open_win(S.cbuf, false, vim.tbl_extend('force', common, { row = bottom, height = 2 }))
      S.twin = api.nvim_open_win(S.tbuf, false, vim.tbl_extend('force', common, { row = bottom - 2, height = H - 2 }))
    end
    style(S.twin, true)
    style(S.cwin, false)
    layout()
    render()
    pcall(require('dreamcore.toast').reflow)
  end
  if focus then
    api.nvim_set_current_win(S.cwin)
    vim.cmd.startinsert({ bang = true })
  end
end

function M.hide()
  S.closing = true
  for _, w in ipairs({ S.cwin, S.twin }) do if vw(w) then pcall(api.nvim_win_close, w, true) end end
  S.closing = false
  S.twin, S.cwin = nil, nil
  pcall(require('dreamcore.toast').reflow)
end

-- ------------------------------------------------------------------------- context
local function file_text(path)
  local b = vim.fn.bufnr(path)
  local lines = (b ~= -1 and api.nvim_buf_is_loaded(b)) and api.nvim_buf_get_lines(b, 0, -1, false)
    or (vim.fn.filereadable(path) == 1 and vim.fn.readfile(path, '', 600)) or nil
  if not lines then return nil end
  local out = {}
  for i, l in ipairs(lines) do out[i] = ('%4d  %s'):format(i, l) end -- numbered, so it can say "line 12"
  return table.concat(out, '\n'):sub(1, 24000)
end

local function context()
  local parts = { SYSTEM, '' }
  local files = context_files()
  if #files == 0 then
    parts[#parts + 1] = 'The student has not shared any files with you.'
  else
    parts[#parts + 1] = 'The student\'s files exactly as they are right now (line numbers on the left). '
      .. 'Code changes between questions: always go by these, not by earlier messages.'
    for _, f in ipairs(files) do
      local t = file_text(f)
      local label = vim.fn.fnamemodify(f, ':~:.')
      if S.follow and f == S.current then label = label .. ' (the file they are working in)' end
      local h = t and vim.fn.sha256(t)
      if t and S.seen[f] and S.seen[f] ~= h then label = label .. ' (CHANGED since your last reply)' end
      S.seen[f] = h
      parts[#parts + 1] = ('\n=== %s ===\n%s'):format(label, t or '(could not read it)')
    end
  end
  local st = require('dreamcore.memdiag').state()
  local src = st.src and api.nvim_buf_is_valid(st.src) and api.nvim_buf_get_name(st.src) or nil
  local shared = src and vim.tbl_contains(files, vim.fn.fnamemodify(src, ':p'))
  if shared and st.lang == 'arche' then -- an Arche rule file (dreamcore/arche.lua), not C++
    if st.compiled == false then
      parts[#parts + 1] = ('\nIt is an Arche rule file and it does NOT load right now (the student may not see these errors):\n%s')
        :format((st.errors or ''):sub(1, 4000))
    elseif st.arche and st.arche.facts then
      local rows = {}
      for _, f in ipairs(st.arche.facts) do rows[#rows + 1] = f.fact .. '   ' .. f.label .. (f.suppressed and ('  ' .. f.suppressed) or '') end
      parts[#parts + 1] = ('\nIt is an Arche rule file. Every fact that follows right now, with the rule behind it (`arche all`):\n%s')
        :format(#rows > 0 and table.concat(rows, '\n') or '(no facts)')
      if st.arche.why then
        parts[#parts + 1] = ('\nThe reasoning the student is looking at (`arche why`):\n%s'):format(st.arche.why:sub(1, 4000))
      end
    end
  elseif shared and st.compiled == false then
    parts[#parts + 1] = ('\nIt does NOT compile right now (the student cannot see these errors):\n%s')
      :format((st.errors or ''):sub(1, 4000))
  elseif shared and st.data and not st.data.failed then
    parts[#parts + 1] = ('\nMemory snapshot of %s from a debugger, paused at line %s (JSON):\n%s')
      :format(vim.fn.fnamemodify(src, ':t'), (st.data.stop or {}).line or '?', vim.json.encode(st.data):sub(1, 12000))
  end
  return table.concat(parts, '\n')
end

-- ------------------------------------------------------------------------- ollama
local function ollama_bin()
  for _, p in ipairs({ vim.fn.exepath('ollama'), vim.fn.expand('~/.local/bin/ollama'), vim.fn.expand('~/.local/ollama/bin/ollama'),
    '/opt/homebrew/bin/ollama', '/usr/local/bin/ollama', '/Applications/Ollama.app/Contents/Resources/ollama' }) do
    if p ~= '' and vim.fn.executable(p) == 1 then return p end
  end
end

-- Start `ollama serve` in the background if nothing is listening yet. cb(ok)
local function ensure_server(cb)
  vim.system({ 'curl', '-s', '-m', '2', host() .. '/api/version' }, {}, vim.schedule_wrap(function(r)
    if r.code == 0 then return cb(true) end
    local bin = ollama_bin()
    if not bin then
      note(vim.fn.has('mac') == 1 and 'Ollama isn\'t installed: brew install ollama (or the app from ollama.com), then /tutor download.'
        or 'Ollama isn\'t installed, so there\'s no model to talk to yet.')
      return cb(false)
    end
    if not S.started_server then
      S.started_server = true
      vim.system({ bin, 'serve' }, { detach = true, stdout = false, stderr = false })
      note('Starting Ollama…')
    end
    local tries = 0
    local t = vim.uv.new_timer()
    t:start(500, 500, vim.schedule_wrap(function()
      tries = tries + 1
      local ok = vim.system({ 'curl', '-s', '-m', '1', host() .. '/api/version' }):wait().code == 0
      if ok or tries > 20 then
        t:stop(); t:close()
        if not ok then note('Ollama didn\'t start.') end
        cb(ok)
      end
    end))
  end))
end

-- POST to Ollama and call on_obj for each line of its streamed JSON.
local function post(path, body, on_obj, on_exit)
  local pending = ''
  S.job = vim.system({ 'curl', '-sN', '-X', 'POST', host() .. path, '-H', 'Content-Type: application/json', '-d', '@-' }, {
    stdin = vim.json.encode(body),
    stdout = function(_, chunk)
      if not chunk then return end
      pending = pending .. chunk
      while true do
        local nl = pending:find('\n', 1, true)
        if not nl then break end
        local line = pending:sub(1, nl - 1)
        pending = pending:sub(nl + 1)
        local ok, obj = pcall(vim.json.decode, line)
        if ok and type(obj) == 'table' then vim.schedule(function() on_obj(obj) end) end
      end
    end,
  }, vim.schedule_wrap(function(r) S.job = nil; if on_exit then on_exit(r) end end))
end

send = function(text)
  text = vim.trim(text or '')
  if text == '' then return end
  S.messages[#S.messages + 1] = { role = 'user', content = text }
  S.items[#S.items + 1] = { role = 'user', text = text }
  animate(true)
  ensure_server(function(ok)
    if not ok then table.remove(S.messages); animate(false) return end
    local item, err = nil, nil
    local msgs = { { role = 'system', content = context() } }
    vim.list_extend(msgs, S.messages)
    post('/api/chat', {
      model = model(), messages = msgs, stream = true, think = false,
      options = { num_ctx = 16384, temperature = 0.6 }, keep_alive = '30m',
    }, function(obj)
      if obj.error then err = obj.error return end
      local piece = obj.message and obj.message.content or ''
      if piece == '' then return end
      if not item then
        piece = piece:gsub('^%s+', '')
        if piece == '' then return end
        item = { role = 'assistant', text = piece, live = true }
        piece = ''
        S.items[#S.items + 1] = item
        animate(false)
      end
      item.text = item.text .. piece
      render_soon()
    end, function()
      animate(false)
      placeholder()
      if item then
        item.live = false
        S.messages[#S.messages + 1] = { role = 'assistant', content = item.text }
      else
        table.remove(S.messages)
        if err and err:match('not found') then
          note(('Model %s isn\'t downloaded. :tutor pull gets it, :tutor model picks another.'):format(model()))
        elseif err then note('Error: ' .. err) end
      end
      render()
    end)
    placeholder()
  end)
end

function M._busy() return S.job ~= nil end

function M.stop()
  if not S.job then return end
  pcall(function() S.job:kill(15) end)
  S.job = nil
  animate(false)
  note('stopped')
end

-- /tutor download: fetch the current model through Ollama (progress shows in the window).
function M.download()
  open_win(false)
  ensure_server(function(ok)
    if not ok then return end
    local item = { role = 'note', text = 'Downloading ' .. model() .. '…' }
    S.items[#S.items + 1] = item
    local last = ''
    post('/api/pull', { model = model(), stream = true }, function(obj)
      local msg = obj.error or obj.status or ''
      if obj.total and obj.completed then msg = ('%s %d%%'):format(msg, math.floor(obj.completed * 100 / obj.total)) end
      if msg == last then return end
      last = msg
      item.text = 'Downloading ' .. model() .. ': ' .. msg
      render_soon()
    end, function() note(last == 'success' and 'Ready. Ask away.' or 'Download stopped: ' .. last) end)
  end)
end

-- ------------------------------------------------------------------------- files
local function norm(f) return vim.fn.fnamemodify(vim.fn.expand(f), ':p') end

local function complain(say, msg) if say then say(msg) else vim.notify('tutor: ' .. msg, vim.log.levels.WARN) end end

function M.addfile(f, say)
  if not f or f == '' then return complain(say, 'addfile <file>') end
  local p = norm(f)
  if vim.fn.filereadable(p) ~= 1 and vim.fn.bufnr(p) == -1 then
    return complain(say, 'no such file: ' .. f)
  end
  if vim.tbl_contains(S.files, p) then return complain(say, 'already reading ' .. f) end
  S.files[#S.files + 1] = p
  refresh_bar()
  note('reading ' .. vim.fn.fnamemodify(p, ':~:.'))
end

function M.removefile(f, say)
  local p = norm(f or '')
  if S.follow and S.current and (S.current == p or vim.fn.fnamemodify(S.current, ':t') == f)
    and not vim.tbl_contains(S.files, S.current) then
    S.follow = false
    refresh_bar()
    return note('stopped following ' .. vim.fn.fnamemodify(S.current, ':t') .. ' (/tutor follow turns it back on)')
  end
  for i, x in ipairs(S.files) do
    if x == p or vim.fn.fnamemodify(x, ':t') == f then
      table.remove(S.files, i)
      refresh_bar()
      note('stopped reading ' .. vim.fn.fnamemodify(x, ':~:.'))
      return
    end
  end
  complain(say, 'not reading ' .. (f or ''))
end

-- ------------------------------------------------------------------------- open / kill
-- The file you're working in: the last ordinary file buffer you were in.
local function track(buf)
  buf = buf or api.nvim_get_current_buf()
  if not vb(buf) or vim.bo[buf].buftype ~= '' then return end
  local name = api.nvim_buf_get_name(buf)
  if name == '' or vim.fn.isdirectory(name) == 1 then return end
  name = vim.fn.fnamemodify(name, ':p')
  if name == S.current then return end
  S.current = name
  refresh_bar()
end

function M.follow(say)
  S.follow = not S.follow
  track()
  refresh_bar()
  ;(say or note)(S.follow and ('following the file you\'re in' .. (S.current and (': ' .. vim.fn.fnamemodify(S.current, ':t')) or ''))
    or 'not following; it reads only the files you added')
end

-- Loading 18 GB from disk takes about a minute, so start it as soon as the window opens
-- instead of on your first question. Stays loaded for 30 min after the last reply.
local function warm()
  if S.warm == model() then return end
  S.warm = model()
  ensure_server(function(ok)
    if not ok then S.warm = nil return end
    vim.system({ 'curl', '-s', '-X', 'POST', host() .. '/api/generate', '-d',
      vim.json.encode({ model = model(), keep_alive = '30m', options = { num_ctx = 16384 } }) }, {}, function() end)
  end)
end

function M.open(focus)
  track()
  S.opened_once = true
  open_win(focus)
  warm()
end

local function reset()
  if S.job then pcall(function() S.job:kill(15) end); S.job = nil end
  animate(false)
  M.hide()
  for _, b in ipairs({ S.tbuf, S.cbuf }) do if vb(b) then api.nvim_buf_delete(b, { force = true }) end end
  S.tbuf, S.cbuf, S.messages, S.items, S.files, S.opened_once, S.conv_id = nil, nil, {}, {}, {}, false, nil
  S.follow, S.seen = true, {}
end

-- ------------------------------------------------------------------------- history
-- Saved conversations: SAVED/<id>.md, the id being when it started, 24-hour clock:
-- 11-28-2026-13:24:20. Plain Markdown you can read; "### You" / "### Tutor" start each message.
local ID_FMT = '%m-%d-%Y-%H:%M:%S'
local ID_PAT = '^(%d%d)-(%d%d)-(%d%d%d%d)-(%d%d):(%d%d):(%d%d)$'

local function sort_key(id)
  local mo, d, y, h, mi, se = id:match(ID_PAT)
  return y and (y .. mo .. d .. h .. mi .. se) or ''
end

local function history()
  local ids = {}
  if vim.fn.isdirectory(SAVED) == 0 then return ids end
  for name, kind in vim.fs.dir(SAVED) do
    local id = kind == 'file' and name:match('^(.*)%.md$')
    if id and id:match(ID_PAT) then ids[#ids + 1] = id end
  end
  table.sort(ids, function(x, y) return sort_key(x) > sort_key(y) end) -- newest first
  return ids
end

local function path_of(id) return ('%s/%s.md'):format(SAVED, id) end

-- Write the conversation to its file (a new id the first time). Returns id, path; nil if empty.
local function save()
  if #S.messages == 0 then return nil end
  vim.fn.mkdir(SAVED, 'p')
  S.conv_id = S.conv_id or os.date(ID_FMT)
  local out = { '# Tutor conversation ' .. S.conv_id, '',
    'Model: ' .. model(),
    'Files: ' .. (#context_files() > 0 and table.concat(vim.tbl_map(function(f) return vim.fn.fnamemodify(f, ':~') end, context_files()), ', ') or 'none'),
    '' }
  for _, m in ipairs(S.messages) do
    out[#out + 1] = m.role == 'user' and '### You' or '### Tutor'
    vim.list_extend(out, vim.split(m.content, '\n', { plain = true }))
    out[#out + 1] = ''
  end
  local path = path_of(S.conv_id)
  vim.fn.writefile(out, path)
  return S.conv_id, path
end

local function load(id)
  local lines = vim.fn.readfile(path_of(id))
  local msgs, files, cur = {}, {}, nil
  for _, l in ipairs(lines) do
    local who = l:match('^### (You)$') or l:match('^### (Tutor)$')
    if who then
      cur = { role = who == 'You' and 'user' or 'assistant', lines = {} }
      msgs[#msgs + 1] = cur
    elseif cur then
      cur.lines[#cur.lines + 1] = l
    elseif l:match('^Files: ') and not l:match('^Files: none$') then
      for f in l:sub(8):gmatch('[^,]+') do
        local p = vim.fn.expand(vim.trim(f))
        if vim.fn.filereadable(p) == 1 then files[#files + 1] = p end
      end
    end
  end
  for i, m in ipairs(msgs) do
    msgs[i] = { role = m.role, content = vim.trim(table.concat(m.lines, '\n')) }
  end
  return msgs, files
end

local function first_question(id)
  local lines = vim.fn.readfile(path_of(id), '', 40)
  for i, l in ipairs(lines) do
    if l == '### You' and lines[i + 1] then return lines[i + 1] end
  end
  return ''
end

-- Say several lines: notes in the window, or an echo on the command line.
local function say_lines(lines, from_window)
  if from_window then
    for _, l in ipairs(lines) do
      if type(l) == 'table' then S.items[#S.items + 1] = { role = 'note', cmd = l[1], text = l[2] }
      else S.items[#S.items + 1] = { role = 'note', text = l } end
    end
    return render_soon()
  end
  local chunks = {}
  for i, l in ipairs(lines) do
    if type(l) == 'table' then
      chunks[#chunks + 1] = { l[1], 'TutorCmd' }
      chunks[#chunks + 1] = { '  ' .. l[2] }
    else chunks[#chunks + 1] = { l } end
    if i < #lines then chunks[#chunks + 1] = { '\n' } end
  end
  api.nvim_echo(chunks, true, {})
end

function M.history(from_window)
  local ids = history()
  local lines = {}
  if #ids == 0 then lines[1] = 'no saved conversations yet (/tutor new saves this one)' end
  for i, id in ipairs(ids) do
    if i > 20 then lines[#lines + 1] = ('… and %d older'):format(#ids - 20) break end
    local q = first_question(id)
    if vim.fn.strchars(q) > 34 then q = vim.fn.strcharpart(q, 0, 33) .. '…' end
    lines[#lines + 1] = { id, q }
  end
  lines[#lines + 1] = vim.fn.fnamemodify(SAVED, ':~') .. '/'
  say_lines(lines, from_window)
end

-- Continue a saved conversation: it comes back in the window and the model sees all of it.
function M.pull(arg, say)
  say = say or print
  arg = vim.trim(arg or '')
  if arg == '' then return say('pull <id> (see /tutor history) or pull -l for the latest') end
  local id = arg
  if arg == '-l' or arg == '-latest' or arg == '--latest' then
    id = history()[1]
    if not id then return say('no saved conversations yet') end
  end
  if vim.fn.filereadable(path_of(id)) ~= 1 then return say('no conversation ' .. id .. ' (see /tutor history)') end
  if S.job then M.stop() end
  local saved
  if #S.messages > 0 and S.conv_id ~= id then saved = save() end
  local msgs, files = load(id)
  S.messages, S.conv_id = msgs, id
  if #files > 0 then S.files = files end
  S.opened_once = true
  S.items = {}
  if saved then S.items[1] = { role = 'note', text = 'saved the last conversation as ' .. saved } end
  for _, m in ipairs(msgs) do S.items[#S.items + 1] = { role = m.role, text = m.content } end
  S.items[#S.items + 1] = { role = 'note', text = 'continuing ' .. id }
  open_win(false)
  refresh_bar()
  render()
  warm()
end

-- -------------------------------------------------------------------------  new / clear / kill
-- /tutor new: save this conversation (prints its id and path, path copied) and start a fresh one.
-- The window, the files and the model stay.
function M.new(from_window)
  if S.job then M.stop() end
  local id, path = save()
  S.messages, S.items, S.conv_id = {}, {}, nil
  if id then
    vim.fn.setreg('+', path)
    vim.fn.setreg('"', path)
  end
  local msg = id and ('saved as ' .. id .. ' (path copied)') or 'nothing to save'
  S.items[1] = { role = 'note', text = msg .. ' · new conversation' }
  render()
  if not from_window then api.nvim_echo({ { 'tutor: ' .. msg, 'TutorNote' } }, true, {}) end
end

-- /tutor clear: wipe the window. The tutor still remembers everything said so far.
function M.clear()
  S.items = {}
  render()
end

-- /tutor kill: delete it entirely, nothing saved: the conversation, the files it could read,
-- the window. The next :tutor starts from scratch. (Conversations already in history stay.)
function M.kill()
  reset()
  api.nvim_echo({ { 'tutor: deleted (nothing saved)', 'TutorNote' } }, true, {})
end

-- For :refresh (dreamcore/refresh.lua): the conversation survives the restart.
function M.snapshot()
  return { open = valid_win() or false, files = S.files, messages = S.messages, opened_once = S.opened_once,
           conv_id = S.conv_id, follow = S.follow }
end

function M.restore(t)
  S.files, S.messages, S.opened_once, S.conv_id = t.files or {}, t.messages or {}, t.opened_once or false, t.conv_id
  S.follow = t.follow ~= false
  S.items = {}
  for _, m in ipairs(S.messages) do S.items[#S.items + 1] = { role = m.role, text = m.content } end
  make_bufs()
end

function M.is_open() return valid_win() or false end

-- Save quietly if there's anything to save (on quit, and before :refresh restarts).
function M.autosave() pcall(save) end

-- ------------------------------------------------------------------------- command
local HELP = {
  { '/tutor help', 'this list' },
  { '/tutor addfile <file>', 'let it read a file (% = the current one)' },
  { '/tutor removefile <file>', 'stop it reading a file' },
  { '/tutor files', 'what it can read' },
  { '/tutor follow', 'read the file you\'re in, as you switch (on by default)' },
  { '/tutor model [name]', 'show or change the model' },
  { '/tutor download', 'download the current model' },
  { '/tutor history', 'saved conversations, newest first' },
  { '/tutor pull <id>', 'continue a saved conversation (-l: the latest)' },
  { '/tutor new', 'save this conversation, start a fresh one' },
  { '/tutor clear', 'clear the window (it still remembers)' },
  { '/tutor kill', 'delete it all, nothing saved, close' },
  'Enter sends · Shift-Enter new line · Tab completes · Ctrl-C stops · q hides',
}
local SUBS = { 'help', 'addfile', 'removefile', 'files', 'follow', 'model', 'download', 'history', 'pull', 'new', 'clear', 'kill' }

-- from_window: typed as /tutor … in the composer, so answers go in the window, not :messages.
run_command = function(args, from_window)
  local say = from_window and note or print
  local sub, rest = args:match('^(%S*)%s*(.-)%s*$')
  if sub == '' and not from_window then return M.open(true) end -- :tutor opens the window
  if sub == '' or sub == 'help' then
    local lines = vim.deepcopy(HELP)
    if not from_window then -- on the command line it's :tutor
      for _, l in ipairs(lines) do if type(l) == 'table' then l[1] = l[1]:gsub('^/', ':') end end
    end
    return say_lines(lines, from_window)
  end
  local quiet = from_window and say or nil
  if sub == 'addfile' then return M.addfile(rest, quiet)
  elseif sub == 'removefile' then return M.removefile(rest, quiet)
  elseif sub == 'files' then
    local names = vim.tbl_map(function(f)
      return vim.fn.fnamemodify(f, ':~:.') .. (S.follow and f == S.current and ' (following)' or '')
    end, context_files())
    return say(#names > 0 and 'reads: ' .. table.concat(names, ', ') or 'reads no files')
  elseif sub == 'model' then
    if rest == '' then return say('model: ' .. model()) end
    if vim.g.tutor_model then vim.notify('tutor: vim.g.tutor_model is set and wins over this', vim.log.levels.WARN) end
    save_model(rest)
    refresh_bar()
    S.warm = nil
    if valid_win() then vim.schedule(warm) end
    return say('model: ' .. rest)
  elseif sub == 'download' then return M.download()
  elseif sub == 'history' then return M.history(from_window)
  elseif sub == 'follow' then return M.follow(say)
  elseif sub == 'pull' then return M.pull(rest, say)
  elseif sub == 'new' then return M.new(from_window)
  elseif sub == 'clear' then return M.clear()
  elseif sub == 'kill' then return M.kill()
  end
  local msg = 'unknown: /tutor ' .. sub .. ' (/tutor help lists them)'
  if from_window then return say(msg) end
  vim.notify('tutor: ' .. msg, vim.log.levels.ERROR)
end

local function command(opts) return run_command(opts.args, false) end

local function complete(arg, line)
  local words = vim.split(line, '%s+', { trimempty = false })
  if #words <= 2 then
    return vim.tbl_filter(function(s) return s:find(arg, 1, true) == 1 end, SUBS)
  end
  local sub = words[2]
  if sub == 'addfile' then return vim.fn.getcompletion(arg, 'file') end
  if sub == 'removefile' then
    return vim.tbl_map(function(f) return vim.fn.fnamemodify(f, ':~:.') end, context_files())
  end
  if sub == 'pull' then
    local out = { '-l', '-latest' }
    vim.list_extend(out, history())
    return vim.tbl_filter(function(s) return s:find(arg, 1, true) == 1 end, out)
  end
  if sub == 'model' then
    local r = vim.system({ 'curl', '-s', '-m', '1', host() .. '/api/tags' }, { text = true }):wait()
    local ok, data = pcall(vim.json.decode, r.stdout or '')
    if not ok or type(data) ~= 'table' or not data.models then return {} end
    return vim.tbl_map(function(m) return m.name end, data.models)
  end
  return {}
end

function M.setup()
  -- Toasts ("✎ Study mode active", …) sit just left of the tutor instead of on top of it.
  require('dreamcore.toast').edge = function()
    if not valid_win() then return nil end
    if floating() then return vim.o.columns - W - 1 end -- a new float's position isn't known until redraw
    return api.nvim_win_get_position(S.twin)[2] - 1
  end
  api.nvim_create_autocmd('BufEnter', { callback = function(ev) track(ev.buf) end })
  api.nvim_create_user_command('Tutor', command, { nargs = '*', complete = complete, desc = 'Study-mode tutor (local Qwen)' })
  vim.cmd([[cnoreabbrev <expr> tutor getcmdtype() == ':' && getcmdline() ==# 'tutor' ? 'Tutor' : 'tutor']])
  api.nvim_create_autocmd('ColorScheme', { callback = set_hl })
  api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, { callback = function()
    if valid_win() then layout() end
  end })
  api.nvim_create_autocmd('WinClosed', { callback = function(ev)
    local id = tonumber(ev.match)
    -- One of the pair closed (e.g. :q in it): close the other one too.
    if (id == S.twin or id == S.cwin) and not S.closing then
      vim.schedule(function() M.hide() end)
    end
    -- The diagram above it closed: don't leave the tutor filling that column, float it instead.
    if id == S.diag_win then
      S.diag_win = nil
      if valid_win() and vim.fn.win_gettype(S.twin) == '' then
        vim.schedule(function() if valid_win() then M.hide(); open_win(false) end end)
      end
    end
  end })
  -- Quitting saves the conversation into /tutor history (so /tutor pull -l always has it).
  api.nvim_create_autocmd('VimLeavePre', { callback = function() M.stop(); M.autosave() end })
end

return M
