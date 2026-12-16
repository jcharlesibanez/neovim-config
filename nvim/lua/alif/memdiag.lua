-- Memory diagram for study mode (C++ only). A panel on the right that shows what your
-- program's memory looks like: the call stack with every variable, objects on the heap
-- (what points to them, leaks, dangling pointers), your classes (layout, bases, vtables),
-- the order constructors / destructors / new / delete ran in, and the program's output.
--
-- How: as you type, the buffer is compiled with g++ (-g -O0 plus a small tracer that logs
-- new/delete and calls into your functions) and run under gdb to a pause point, where a
-- Python script (scripts/memdiag/dump.py) reads memory. The pause point follows the cursor:
--   cursor inside a function body  → memory right after that line runs
--   cursor anywhere else           → end of main(), with everything still alive
-- If the code doesn't build, the panel just says DOES NOT COMPILE (it's study mode: no hints).
--
-- Linux: g++ + gdb (dump.py). macOS: clang + lldb from the Xcode Command Line Tools
-- (dump_lldb.py, same JSON), since Apple Silicon has no gdb; Linux falls back to that too when
-- gdb is missing. :diagram (or :diag) turns it on or off, study mode or not; q in the panel
-- closes it.
--
-- Arche files (.arc) get the same panel showing their reasoning instead: what follows and why
-- (alif/arche.lua draws it; :diag given / forget / why work on it).
local M = {}

local api = vim.api
local SCRIPTS = vim.fn.stdpath('config') .. '/scripts/memdiag'
local CACHE = vim.fn.stdpath('cache') .. '/memdiag'
local NS = api.nvim_create_namespace('memdiag')
local GROUP = 'dream_memdiag'

local S = {
  enabled = false, win = nil, buf = nil, src = nil,
  timer = nil, busy = false, again = false, gen = 0,
  built_hash = nil, built_ok = nil, stop_key = nil,
  data = nil, dir = nil, nomain = false,
  lang = nil, -- 'cpp' or 'arche': what the panel is showing
}

-- ------------------------------------------------------------------------- colors
local CLASS = { -- one color per class: border/text, then two shades for the byte strip
  { '#5fd4c4', '#1f5c55', '#174842' }, { '#ff90a0', '#6b2a35', '#55212a' }, { '#6cb6ff', '#1f4670', '#183757' },
  { '#9ccc7a', '#3b5a26', '#2e471e' }, { '#e0b070', '#6a4a1c', '#533a16' }, { '#c8a0ff', '#4c3270', '#3c2758' },
}
local function set_hl()
  local hl = function(name, spec) api.nvim_set_hl(0, name, spec) end
  hl('MemTitle',   { fg = '#ff1a3a', bold = true })
  hl('MemEdge',    { fg = '#ff1a3a' })
  hl('MemStepLine', { bg = '#3a0f19' }) -- the line the timeline is on, in your code
  hl('MemSection', { fg = '#ff7a8c', bold = true })
  hl('MemBox',     { fg = '#5a3a44' })
  hl('MemFrame',   { fg = '#ff7a8c' })
  hl('MemHeapBox', { fg = '#ff5878' })
  hl('MemDim',     { fg = '#6b7280' })
  hl('MemAddr',    { fg = '#4c5260' })
  hl('MemType',    { fg = '#5fd4c4' })
  hl('MemName',    { fg = '#c9d1d9' })
  hl('MemValue',   { fg = '#b5e3ff', bold = true })
  hl('MemString',  { fg = '#9ccc7a' })
  hl('MemPtr',     { fg = '#ffb86c', bold = true })
  hl('MemHeap',    { fg = '#ff5878', bold = true })
  hl('MemFn',      { fg = '#e6e6e6', bold = true })
  hl('MemCtor',    { fg = '#9ccc7a' })
  hl('MemDtor',    { fg = '#ff3d5c' })
  hl('MemWarn',    { fg = '#ff3d5c', bold = true })
  hl('MemNote',    { fg = '#8b949e', italic = true })
  hl('MemBig',     { fg = '#ff1a3a', bold = true })
  hl('MemPad',     { fg = '#3a3a42', bg = '#1a1a1f' })
  for i, c in ipairs(CLASS) do
    hl('MemC' .. i .. 'fg', { fg = c[1], bold = true })
    hl('MemC' .. i .. 'a', { fg = '#f2f2f2', bg = c[2] })
    hl('MemC' .. i .. 'b', { fg = '#f2f2f2', bg = c[3] })
  end
end

-- ------------------------------------------------------------------------- panel
local draw = require('alif.memdiag_draw')

-- S.width is the width you dragged the panel to; it sticks when the panel reopens.
local MIN_W = 30
local function panel_width()
  local w = S.width or math.max(64, math.floor(vim.o.columns * 0.45))
  return math.max(MIN_W, math.min(w, vim.o.columns - 20))
end

local function valid_win()
  return S.win and api.nvim_win_is_valid(S.win) and api.nvim_win_get_buf(S.win) == S.buf
end

local function flush(lines, marks)
  local buf = S.buf
  vim.bo[buf].modifiable = true
  if valid_win() then -- pad to the window's height so the red edge runs top to bottom
    lines = vim.list_extend(vim.list_slice(lines), {})
    for _ = #lines + 1, api.nvim_win_get_height(S.win) do lines[#lines + 1] = '' end
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for _, m in ipairs(marks) do
    pcall(api.nvim_buf_set_extmark, buf, NS, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
end

local function win_size()
  if valid_win() then return api.nvim_win_get_width(S.win), api.nvim_win_get_height(S.win) end
  return panel_width(), 40
end

local function render()
  if not (S.buf and api.nvim_buf_is_valid(S.buf)) then return end
  local w, h = win_size()
  if S.lang == 'arche' then
    local view = valid_win() and api.nvim_win_call(S.win, vim.fn.winsaveview)
    local ok, lines, marks = pcall(require('alif.arche').view, w - 1, h)
    if not ok then return flush({ '', '  couldn\'t draw: ' .. tostring(lines) }, {}) end
    flush(lines, marks)
    if view then pcall(api.nvim_win_call, S.win, function() vim.fn.winrestview(view) end) end
    return
  end
  if S.tl then return M._render_step(w) end
  if S.built_ok == false then return flush(draw.banner('DOES NOT COMPILE', w, h)) end
  local d = S.data
  if not d or d.failed then
    return flush({ '', '  ' .. (d and d.failed or '…') }, { { 1, 0, 200, 'MemNote' } })
  end
  local view = valid_win() and api.nvim_win_call(S.win, vim.fn.winsaveview)
  local ok, lines, marks = pcall(draw.draw, vim.deepcopy(d), w - 1,
    { nomain = S.nomain, line = S.line, after = S.after }, { trace = S.trace, replay_hint = true })
  if not ok then return flush({ '', '  couldn\'t draw: ' .. tostring(lines) }, {}) end
  flush(lines, marks)
  if view then pcall(api.nvim_win_call, S.win, function() vim.fn.winrestview(view) end) end
end

local function open_panel(target)
  if valid_win() then return end
  if not (S.buf and api.nvim_buf_is_valid(S.buf)) then
    S.buf = api.nvim_create_buf(false, true)
    vim.bo[S.buf].buftype = 'nofile'
    vim.bo[S.buf].bufhidden = 'hide'
    vim.bo[S.buf].swapfile = false
    vim.bo[S.buf].filetype = 'memdiag'
    pcall(api.nvim_buf_set_name, S.buf, 'memory-diagram')
    vim.keymap.set('n', 'q', function() M.close_panel() end, { buffer = S.buf, nowait = true, desc = 'Close memory diagram' })
    -- C++ keys; showing Arche they do what they normally do (move around the panel)
    local tk = function(keys, fn, desc)
      for _, k in ipairs(keys) do
        vim.keymap.set('n', k, function()
          if S.lang == 'arche' then return api.nvim_feedkeys(vim.keycode(k), 'n', false) end
          fn()
        end, { buffer = S.buf, nowait = true, desc = desc })
      end
    end
    tk({ 't' }, function() S.trace = not S.trace; render() end, 'Show/hide the call trace')
    -- Arche: <CR> on a fact explains it
    vim.keymap.set('n', '<CR>', function()
      if not (S.lang == 'arche' and require('alif.arche').pick_row(api.nvim_win_get_cursor(0)[1] - 1)) then
        api.nvim_feedkeys(vim.keycode('<CR>'), 'n', false)
      end
    end, { buffer = S.buf, nowait = true, desc = 'Why this fact (Arche)' })
    -- the timeline: step through the run (see "timeline" below)
    tk({ 'l', '<Right>' }, function() M.timeline(S.tl and S.tl.steps and S.tl.i + 1 or 'first') end, 'Next step')
    tk({ 'h', '<Left>' }, function() M.timeline(S.tl and S.tl.steps and S.tl.i - 1 or 'last') end, 'Previous step')
    tk({ '0', '<Home>', 'gg' }, function() M.timeline('first') end, 'First step')
    tk({ '$', '<End>', 'G' }, function() M.timeline('last') end, 'Last step')
    tk({ '<Space>' }, function() M.timeline_play() end, 'Play / pause the run')
    tk({ '<Esc>' }, function() M.timeline_exit() end, 'Back to live')
  end
  local cur = api.nvim_get_current_win()
  if target then
    S.previous = api.nvim_win_get_buf(target)
    api.nvim_win_set_buf(target, S.buf)
    S.win = target
  else
    S.previous = nil
    S.win = require('alif.windows').open_buffer(S.buf, false, cur)
  end
  local wo = vim.wo[S.win][0]
  wo.number, wo.relativenumber, wo.signcolumn = false, false, 'no'
  wo.wrap, wo.cursorline, wo.list, wo.spell = false, false, false, false
  -- The red line down the left edge is the handle: drag it (or the gap beside it) to resize.
  wo.foldcolumn, wo.winfixwidth = '0', false
  wo.number, wo.numberwidth, wo.statuscolumn = true, 1, '%#MemEdge#▏'
  wo.sidescrolloff = 0
  if api.nvim_win_is_valid(cur) then api.nvim_set_current_win(cur) end
  render()
end

function M.close_panel()
  if S.tl then M.timeline_exit() end
  local win, previous = valid_win() and S.win, S.previous
  S.win, S.previous = nil, nil
  if not win then return end
  if previous then
    if not api.nvim_buf_is_valid(previous) then previous = api.nvim_create_buf(true, false) end
    api.nvim_win_set_buf(win, previous)
    require('alif.startup').show(win)
  else
    pcall(api.nvim_win_close, win, true)
  end
end

-- ------------------------------------------------------------------------- building & running
local function hash(lines_) return vim.fn.sha256(table.concat(lines_, '\n')) end

local function has_main(lines_)
  local text = table.concat(lines_, '\n'):gsub('//[^\n]*', ''):gsub('/%*.-%*/', '')
  return text:find('[%s;}]main%s*%(') ~= nil or text:find('^main%s*%(') ~= nil
    or text:find('int%s+main%s*%(') ~= nil
end

local function code_line(s)
  s = s:gsub('//.*$', ''):gsub('^%s+', ''):gsub('%s+$', '')
  return s ~= '' and not s:match('^[{}%s;]*$') and not s:match('^/?%*')
end

-- Where to pause, from the cursor. Returns line, mode:
--   0 at the start of the function   1 right after that line runs
--   2 at the end of the function, just before it returns (a one-line function, or its `}`)
local function stop_point(buf)
  local win = vim.fn.bufwinid(buf)
  if win == -1 or S.nomain then return 0, 0 end
  local row = api.nvim_win_get_cursor(win)[1] - 1
  local ok, parser = pcall(vim.treesitter.get_parser, buf, 'cpp')
  if not ok or not parser then return 0, 0 end
  local tree = parser:parse()[1]
  if not tree then return 0, 0 end
  local text = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
  local col = math.max(0, (text:find('%S') or 1) - 1)
  local node = tree:root():named_descendant_for_range(row, col, row, col)
  local fn
  while node do
    if node:type() == 'function_definition' then fn = node break end
    node = node:parent()
  end
  if not fn then return 0, 0 end
  local body = fn:field('body')[1]
  if not body then return 0, 0 end
  local srow, _, erow = body:range()
  if row < srow or row > erow then return 0, 0 end
  -- main's closing brace: the very end, all locals alive
  local name = vim.treesitter.get_node_text(fn:field('declarator')[1] or fn, buf)
  local is_main = name:match('^main%s*%(') ~= nil
  if is_main and row == erow then return 0, 0 end
  if srow == erow or row == erow then return row + 1, 2 end
  local lines_ = api.nvim_buf_get_lines(buf, srow, row + 1, false)
  for r = row, srow, -1 do
    local s = lines_[r - srow + 1] or ''
    if r == srow then s = s:gsub('^.-{', '') end
    if code_line(s) then return r + 1, r == srow and 2 or 1 end
  end
  return srow + 1, 0
end

-- The line of main's closing brace (1-based), or 0.
local function main_end(buf)
  local ok, parser = pcall(vim.treesitter.get_parser, buf, 'cpp')
  if not ok or not parser then return 0 end
  local tree = parser:parse()[1]
  if not tree then return 0 end
  for _, fn in ipairs(tree:root():named_children()) do
    if fn:type() == 'function_definition' then
      local decl = fn:field('declarator')[1]
      if decl and vim.treesitter.get_node_text(decl, buf):match('^main%s*%(') then
        local _, _, erow = fn:range()
        return erow + 1
      end
    end
  end
  return 0
end

-- ------------------------------------------------------------------------- toolchain
local function toolchain()
  if S.tc then return S.tc end
  local mac = vim.fn.has('mac') == 1
  local has = function(x) return vim.fn.executable(x) == 1 end
  -- vim.g.memdiag_debugger = 'lldb' picks the clang + lldb route on Linux too
  if not mac and vim.g.memdiag_debugger ~= 'lldb' and has('g++') and has('gdb') then
    S.tc = { name = 'gdb', cxx = 'g++' }
  elseif has('lldb') and (has('clang++') or (mac and has('c++'))) then
    S.tc = { name = 'lldb', cxx = has('clang++') and 'clang++' or 'c++' }
  else
    S.tc = { name = 'missing', mac = mac }
  end
  return S.tc
end

local function missing_message()
  if vim.fn.has('mac') == 1 then
    return 'Memory diagram needs clang and lldb from the Xcode Command Line Tools: xcode-select --install'
  end
  return 'Memory diagram needs g++ and gdb (sudo apt install g++ gdb)'
end

-- The compile command, and whether its stdout is the vtable dump (clang prints it there).
local function compile_cmd(obj, incdir)
  local tc = toolchain()
  local src, prog = S.dir .. '/main.cpp', S.dir .. '/prog'
  if tc.name == 'gdb' then
    return { 'g++', '-std=c++20', '-g', '-O0', '-fno-omit-frame-pointer', '-fno-eliminate-unused-debug-types',
      '-femit-class-debug-always', '-finstrument-functions', '-finstrument-functions-exclude-file-list=/usr/',
      '-fdump-lang-class=' .. S.dir .. '/classes.txt', '-I', incdir, src, obj, '-o', prog }, false
  end
  return { tc.cxx, '-std=c++20', '-g', '-O0', '-fno-omit-frame-pointer', '-fstandalone-debug',
    '-finstrument-functions', '-Xclang', '-fdump-vtable-layouts', '-I', incdir, src, obj, '-o', prog }, true
end

-- The debugger running the dump script, plus anything it needs in its environment.
local function debugger_cmd(env)
  if toolchain().name == 'gdb' then
    return { 'gdb', '-nx', '-batch', '-q', '-x', SCRIPTS .. '/dump.py', S.dir .. '/prog' }
  end
  env.DEBUGINFOD_URLS = '' -- don't go looking for system libraries' symbols online (seconds per run)
  return { 'lldb', '-b', '-O', 'settings set symbols.enable-external-lookup false',
    '-o', 'command script import "' .. SCRIPTS .. '/dump_lldb.py"', '--', S.dir .. '/prog' }
end

local function ensure_tracer(cb)
  local src = SCRIPTS .. '/memtrace.cpp'
  local obj = CACHE .. '/memtrace-' .. toolchain().name .. '.o'
  local s1, s2 = vim.uv.fs_stat(src), vim.uv.fs_stat(obj)
  if s2 and s1 and s2.mtime.sec >= s1.mtime.sec then return cb(obj) end
  vim.fn.mkdir(CACHE, 'p')
  vim.system({ toolchain().cxx, '-c', '-O1', '-fPIC', '-fno-omit-frame-pointer', src, '-o', obj }, { text = true }, vim.schedule_wrap(function(r)
    cb(r.code == 0 and obj or nil, r.stderr)
  end))
end

local function finish(gen)
  if gen ~= S.gen then return end
  S.busy = false
  if S.again then
    S.again = false
    M.refresh()
  end
end

local function run_gdb(gen, line_, after)
  local env = {
    MEMDIAG_SRC = S.dir .. '/main.cpp', MEMDIAG_LINE = tostring(line_), MEMDIAG_AFTER = tostring(after),
    MEMDIAG_LOG = S.dir .. '/trace.log', MEMDIAG_CLASSDUMP = S.dir .. '/classes.txt',
    MEMDIAG_MAINEND = tostring(S.src and api.nvim_buf_is_valid(S.src) and main_end(S.src) or 0), MEMDIAG_OUT = S.dir .. '/snapshot.json', MEMDIAG_STDOUT = S.dir .. '/stdout.txt',
    PYTHONDONTWRITEBYTECODE = '1',
  }
  os.remove(env.MEMDIAG_OUT)
  vim.system(debugger_cmd(env),
    { env = env, text = true, timeout = 12000, cwd = S.dir }, vim.schedule_wrap(function(r)
      if gen ~= S.gen then return end
      local f = io.open(env.MEMDIAG_OUT, 'r')
      local ok, data = false, nil
      if f then
        ok, data = pcall(vim.json.decode, f:read('*a'), { luanil = { object = true, array = true } })
        f:close()
      end
      if ok and type(data) == 'table' then
        S.data = data
      else
        local why
        if r.signal == 15 or r.signal == 9 then
          why = 'the program took too long (infinite loop?)'
        else
          why = 'gdb couldn\'t read the program' .. ((r.stderr or '') ~= '' and (': ' .. r.stderr:match('[^\n]*')) or '')
        end
        S.data = { failed = why }
      end
      S.line, S.after = line_, after
      render()
      finish(gen)
    end))
end

-- ------------------------------------------------------------------------- timeline
-- Replay the run: the program stepped through from the start of main (into your functions,
-- constructors and destructors) with a snapshot at every step (dump.py, MEMDIAG_TIMELINE=1).
-- In the panel: ←/→ (h/l) step, space plays, 0/$ first/last, Esc back to the live diagram.
-- Your code's current line is highlighted; editing the code ends the replay.
local STEP_NS = api.nvim_create_namespace('memdiag_step')

local function mark_line()
  if not (S.src and api.nvim_buf_is_valid(S.src)) then return end
  api.nvim_buf_clear_namespace(S.src, STEP_NS, 0, -1)
  local st = S.tl and S.tl.steps and S.tl.steps[S.tl.i]
  if not st or not st.line or st.line < 1 or st.line > api.nvim_buf_line_count(S.src) then return end
  pcall(api.nvim_buf_set_extmark, S.src, STEP_NS, st.line - 1, 0,
    { line_hl_group = 'MemStepLine', sign_text = '▶', sign_hl_group = 'MemTitle', priority = 200 })
  local win = vim.fn.bufwinid(S.src)
  if win ~= -1 then
    local top, bot = vim.fn.line('w0', win), vim.fn.line('w$', win)
    if st.line < top or st.line > bot then
      api.nvim_win_call(win, function()
        vim.fn.winrestview({ topline = math.max(1, st.line - math.floor(api.nvim_win_get_height(win) / 2)) })
      end)
    end
  end
end

local function stop_playing()
  if S.tl and S.tl.timer then S.tl.timer:stop(); S.tl.timer:close(); S.tl.timer = nil end
end

function M.timeline_exit()
  if not S.tl then return end
  stop_playing()
  S.tl = nil
  if S.src and api.nvim_buf_is_valid(S.src) then api.nvim_buf_clear_namespace(S.src, STEP_NS, 0, -1) end
  render()
  vim.defer_fn(function() M.refresh() end, 10) -- catch up with wherever the cursor is now
end

local function goto_step(i)
  local tl = S.tl
  if not (tl and tl.steps) then return end
  tl.i = math.max(1, math.min(#tl.steps, i))
  mark_line()
  render()
end

-- What happened on the way to step i: constructors, destructors, new, delete.
local function caption(i)
  local steps = S.tl.steps
  local st, prev = steps[i], steps[i - 1]
  local new = (st.events_total or 0) - (prev and prev.events_total or 0)
  local evs = st.events or {}
  local out = {}
  for k = math.max(1, #evs - math.min(new, 3) + 1), (new > 0 and #evs or 0) do
    local e = evs[k]
    if e.k == 'call' then
      local cls, rest = e.fn:match('^(.-)::(~?[%w_]+)%(')
      local tail = cls and cls:match('([%w_]+)$')
      local name = (e.fn:match('([%w_:~]+)%(') or e.fn):gsub('^.*::(.-::)', '%1')
      if tail and rest == tail then out[#out + 1] = { '▸ ' .. name .. '() builds', 'MemCtor' }
      elseif tail and rest == '~' .. tail then out[#out + 1] = { '◂ ' .. name .. '() tears down', 'MemDtor' }
      else out[#out + 1] = { '· ' .. name .. '()', 'MemFn' } end
    elseif e.k == 'new' then out[#out + 1] = { '◆ new ' .. e.id .. ' (' .. (e.size or '?') .. ' B)', 'MemHeap' }
    elseif e.k == 'delete' then out[#out + 1] = { '◇ delete ' .. e.id, 'MemDtor' }
    else out[#out + 1] = { '✖ bad delete', 'MemWarn' } end
  end
  if st['end'] then
    if st.crash then out[#out + 1] = { '✖ crashed: ' .. st.crash, 'MemWarn' }
    else
      local leaks = #(st.heap or {})
      out[#out + 1] = leaks > 0 and { ('■ program ended · %d block%s leaked'):format(leaks, leaks == 1 and '' or 's'), 'MemWarn' }
        or { '■ program ended · nothing leaked', 'MemNote' }
    end
  elseif #out == 0 then
    out[1] = { 'line ' .. st.line .. ' in ' .. (st.fn ~= '' and st.fn or '?'), 'MemDim' }
  end
  return out
end

function M._render_step(w)
  local tl = S.tl
  if tl.busy then
    return flush({ '', '  ▶ recording the run, step by step…' }, { { 1, 0, 200, 'MemNote' } })
  end
  local ok, lines, marks = pcall(M._step_view, tl.i, w - 1, tl.timer ~= nil)
  if not ok then return flush({ '', '  couldn\'t draw: ' .. tostring(lines) }, {}) end
  flush(lines, marks)
end

-- One step of the replay, drawn: lines, marks (also used for the GIF export).
function M._step_view(i, w, playing)
  local tl = S.tl
  local st = tl.steps[i]
  local d = {
    frames = st.frames or {}, globals = st.globals or {}, heap = st.heap or {}, freed = st.freed or {},
    events = st.events or {}, output = st.output or '', classes = tl.classes or {}, notes = {},
  }
  if st['end'] and st.crash then d.stop = { reason = 'signal', signal = st.crash, line = st.line }
  elseif st['end'] then d.stop = { reason = 'exited' }; d.leaked_at_exit = true
  else d.stop = { reason = 'breakpoint', where = 'line', line = st.line } end
  return draw.draw(d, w, { line = st.line, after = 0 }, {
    trace = S.trace,
    step = { i = i, n = #tl.steps, line = st.line, caption = caption(i), playing = playing, truncated = tl.truncated },
  })
end

local function record(cb)
  local out = S.dir .. '/timeline.json'
  local env = {
    MEMDIAG_SRC = S.dir .. '/main.cpp', MEMDIAG_LINE = '0', MEMDIAG_AFTER = '0', MEMDIAG_MAINEND = '0',
    MEMDIAG_LOG = S.dir .. '/trace.log', MEMDIAG_CLASSDUMP = S.dir .. '/classes.txt',
    MEMDIAG_OUT = out, MEMDIAG_STDOUT = S.dir .. '/stdout.txt', MEMDIAG_TIMELINE = '1',
    PYTHONDONTWRITEBYTECODE = '1',
  }
  os.remove(out)
  vim.system(debugger_cmd(env),
    { env = env, text = true, timeout = 40000, cwd = S.dir }, vim.schedule_wrap(function(r)
      local f = io.open(out, 'r')
      if not f then
        return cb(nil, (r.signal == 15 or r.signal == 9) and 'the run took too long' or 'gdb couldn\'t step through it')
      end
      local ok, data = pcall(vim.json.decode, f:read('*a'), { luanil = { object = true, array = true } })
      f:close()
      if not ok or type(data) ~= 'table' or type(data.timeline) ~= 'table' then return cb(nil, 'couldn\'t read the recording') end
      cb(data)
    end))
end

-- Go to a step: 'first', 'last' or a number. Records the run first if needed.
function M.timeline(at, play)
  if not (S.enabled and valid_win() and S.src and api.nvim_buf_is_valid(S.src)) then
    return vim.notify('memory diagram: open it in a C++ file first (:diag)')
  end
  if S.lang == 'arche' then return vim.notify('the timeline replays C++ programs; Arche has no run to step through') end
  if S.tl and S.tl.steps then
    goto_step(at == 'first' and 1 or at == 'last' and #S.tl.steps or at)
    if play then M.timeline_play() end
    return
  end
  if S.tl and S.tl.busy then return end
  if S.nomain then return vim.notify('memory diagram: nothing to replay without main()') end
  if S.built_ok == false then return vim.notify('memory diagram: it doesn\'t compile') end
  if not S.built_ok or S.built_hash ~= hash(api.nvim_buf_get_lines(S.src, 0, -1, false)) then
    return vim.notify('memory diagram: still building, try again in a moment')
  end
  S.tl = { busy = true, hash = S.built_hash }
  render()
  record(function(data, why)
    if not (S.tl and S.tl.busy and S.tl.hash == S.built_hash) then return end
    if not data or #data.timeline == 0 then
      S.tl = nil
      render()
      return vim.notify('memory diagram: ' .. (why or 'nothing to replay'), vim.log.levels.WARN)
    end
    S.tl = { steps = data.timeline, classes = data.classes, truncated = data.truncated, hash = S.built_hash, i = 1 }
    goto_step(at == 'last' and #S.tl.steps or 1)
    if play then M.timeline_play() end
  end)
end

-- Space: play from here (from the start if at the end), about two steps a second; again pauses.
function M.timeline_play()
  if not (S.tl and S.tl.steps) then return M.timeline('first', true) end
  if S.tl.timer then stop_playing(); return render() end
  if S.tl.i >= #S.tl.steps then goto_step(1) end
  S.tl.timer = vim.uv.new_timer()
  S.tl.timer:start(550, 550, vim.schedule_wrap(function()
    if not (S.tl and S.tl.steps) then return end
    if S.tl.i >= #S.tl.steps then stop_playing(); return render() end
    goto_step(S.tl.i + 1)
  end))
  render()
end

-- ------------------------------------------------------------------------- export
-- :diag export       the diagram as you see it → PNG
-- :diag export gif   the whole replay, step by step → animated GIF
-- Rendered by scripts/memdiag/export.py in Alif's glass style, saved to ~/Pictures/Alif/
-- (path copied to the clipboard).
local function resolve_marks(marks)
  local cache, out = {}, {}
  for _, m in ipairs(marks) do
    local c = cache[m[4]]
    if not c then
      local h = api.nvim_get_hl(0, { name = m[4], link = false })
      c = { h.fg and ('#%06x'):format(h.fg) or false, h.bg and ('#%06x'):format(h.bg) or false, h.bold or false, h.italic or false }
      cache[m[4]] = c
    end
    out[#out + 1] = { m[1], m[2], m[3], c[1], c[2], c[3], c[4] }
  end
  return out
end

-- The panel's key hint ("t trace · ←/→ …") means nothing in a picture: drop it.
local function without_hint(lines, marks)
  local last = #lines
  while last > 0 and vim.trim(lines[last]) == '' do last = last - 1 end
  if last > 0 and (lines[last]:find('t trace', 1, true) or lines[last]:find('t hide trace', 1, true)
    or lines[last]:find('<CR> why', 1, true)) then
    lines = vim.list_slice(lines, 1, last - 1)
    marks = vim.tbl_filter(function(m) return m[1] < last - 1 end, marks)
  end
  return lines, marks
end

local function export_toast(msg, timeout)
  require('alif.toast').show(msg, { id = 'memdiag_export', color = '#ff7a8c', timeout = timeout or 5000, order = 90 })
end

local function write_export(frames, ext)
  local dir = vim.fn.expand('~/Pictures/Alif')
  vim.fn.mkdir(dir, 'p')
  local file = S.src and api.nvim_buf_is_valid(S.src) and vim.fn.fnamemodify(api.nvim_buf_get_name(S.src), ':t') or ''
  local src = vim.fn.fnamemodify(file, ':r')
  local out = ('%s/%s-%s.%s'):format(dir, src ~= '' and src or 'diagram', os.date('%m-%d-%Y-%H%M%S'), ext)
  local normal = api.nvim_get_hl(0, { name = 'Normal', link = false })
  local spec = {
    title = S.lang == 'arche' and 'reasoning' or 'memory', delay = 700, frames = frames,
    subtitle = (file ~= '' and (file .. ' · ') or '') .. (ext == 'gif' and (#frames .. ' steps') or os.date('%b %d %Y')),
    fg = normal.fg and ('#%06x'):format(normal.fg) or '#c9d1d9',
  }
  local json = vim.fn.tempname() .. '.json'
  vim.fn.writefile({ vim.json.encode(spec) }, json)
  export_toast(ext == 'gif' and ('rendering ' .. #frames .. ' frames…') or 'rendering…', false)
  vim.system({ 'python3', SCRIPTS .. '/export.py', json, out }, { text = true, timeout = 180000 }, vim.schedule_wrap(function(r)
    os.remove(json)
    if r.code ~= 0 then
      local err = (r.stderr or ''):match("No module named 'PIL'") and 'needs Pillow: pip3 install --user pillow'
        or ((r.stderr or ''):match('([^\n]+)\n?$') or 'export failed')
      return export_toast('diagram export: ' .. err, 8000)
    end
    vim.fn.setreg('+', out)
    vim.fn.setreg('"', out)
    export_toast('saved ' .. vim.fn.fnamemodify(out, ':~') .. ' (path copied)', 6000)
  end))
end

function M.export(kind)
  if not (S.enabled and valid_win() and S.buf) then return vim.notify('memory diagram: open it first (:diag)') end
  local w = api.nvim_win_get_width(S.win) - 1
  if kind == 'gif' and S.lang == 'arche' then return vim.notify('the GIF is the C++ replay; :diag export saves the Arche diagram as a PNG') end
  if kind == 'gif' then
    local function go()
      local frames = {}
      for i = 1, #S.tl.steps do
        local lines, marks = without_hint(M._step_view(i, w, true))
        frames[#frames + 1] = { lines = lines, marks = resolve_marks(marks) }
      end
      write_export(frames, 'gif')
    end
    if S.tl and S.tl.steps then return go() end
    -- record the run first, then come back to the live diagram
    M.timeline('first')
    local tries = 0
    local t = vim.uv.new_timer()
    t:start(200, 200, vim.schedule_wrap(function()
      tries = tries + 1
      if S.tl and S.tl.steps then t:stop(); t:close(); go(); M.timeline_exit()
      elseif not S.tl or tries > 250 then t:stop(); t:close() end
    end))
    return
  end
  -- what's on screen right now
  local lines = api.nvim_buf_get_lines(S.buf, 0, -1, false)
  local marks = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(S.buf, NS, 0, -1, { details = true })) do
    local d = m[4]
    if d.hl_group then marks[#marks + 1] = { m[2], m[3], d.end_col or m[3], d.hl_group } end
  end
  lines, marks = without_hint(lines, marks)
  write_export({ { lines = lines, marks = resolve_marks(marks) } }, 'png')
end

function M.refresh()
  if not S.enabled or not valid_win() then return end
  if S.tl then return end -- replaying: the live diagram waits
  local buf = S.src
  if not (buf and api.nvim_buf_is_valid(buf)) then return end
  if S.lang == 'arche' then return require('alif.arche').refresh(buf, vim.fn.bufwinid(buf)) end
  if toolchain().name == 'missing' then S.data = { failed = missing_message() }; return render() end
  if S.busy then S.again = true return end
  local lines_ = api.nvim_buf_get_lines(buf, 0, -1, false)
  local h = hash(lines_)
  local line_, after = 0, 0
  local build = h ~= S.built_hash
  if not build then line_, after = stop_point(buf) end
  local key = line_ .. ':' .. after
  if not build and (S.built_ok == false or key == S.stop_key) then return end
  S.busy = true
  S.gen = S.gen + 1
  local gen = S.gen
  if not build then
    S.stop_key = key
    return run_gdb(gen, line_, after)
  end
  S.dir = S.dir or vim.fn.tempname() .. '-memdiag'
  vim.fn.mkdir(S.dir, 'p')
  S.nomain = not has_main(lines_)
  local out = vim.list_extend({}, lines_)
  if S.nomain then out[#out + 1] = 'int main() {}' end
  vim.fn.writefile(out, S.dir .. '/main.cpp')
  ensure_tracer(function(obj, err)
    if gen ~= S.gen then return end
    if not obj then
      S.data = { failed = 'couldn\'t build the tracer: ' .. ((err or ''):match('[^\n]*') or '') }
      render()
      return finish(gen)
    end
    local name = api.nvim_buf_get_name(buf)
    local incdir = name ~= '' and vim.fn.fnamemodify(name, ':p:h') or vim.fn.getcwd()
    local cmd, dump_on_stdout = compile_cmd(obj, incdir)
    vim.system(cmd, { text = true, timeout = 30000, cwd = S.dir }, vim.schedule_wrap(function(r)
      if gen ~= S.gen then return end
      if dump_on_stdout then
        vim.fn.writefile(vim.split(r.stdout or '', '\n', { plain = true }), S.dir .. '/classes.txt')
      end
      S.built_hash = h
      S.built_ok = r.code == 0
      S.errors = S.built_ok and nil or (r.stderr or ''):gsub('[^%s:]*%-memdiag/', '')
      if not S.built_ok then
        S.stop_key = nil
        render()
        return finish(gen)
      end
      line_, after = stop_point(buf)
      S.stop_key = line_ .. ':' .. after
      run_gdb(gen, line_, after)
    end))
  end)
end

local function schedule(ms)
  if not S.enabled then return end
  S.timer = S.timer or vim.uv.new_timer()
  S.timer:stop()
  S.timer:start(ms, 0, vim.schedule_wrap(M.refresh))
end

-- ------------------------------------------------------------------------- attach / enable
-- 'cpp' or 'arche' for a file the diagram can show, else nil
local function source_lang(buf)
  if not (api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == '') then return nil end
  local ft = vim.bo[buf].filetype
  return (ft == 'cpp' or ft == 'arche') and ft or nil
end

local function on_enter(buf, target)
  if not S.enabled or buf == S.buf then return end
  if S.previous and valid_win() and not target then return end -- selected source stays pinned
  if vim.bo[buf].buftype ~= '' then return end -- terminals, pickers, the explorer: leave it alone
  local lang = source_lang(buf)
  if lang then
    if S.src ~= buf then
      if S.tl then M.timeline_exit() end -- that replay was of the other file
      S.src, S.built_hash, S.stop_key, S.data, S.built_ok = buf, nil, nil, nil, nil
      S.gen = S.gen + 1
      S.busy = false
    end
    S.lang = lang
    open_panel(target)
    render()
    schedule(10)
  elseif vim.bo[buf].filetype ~= '' then
    M.close_panel() -- not C++ or Arche: nothing to draw
  end
end

function M.enable(source, target)
  if S.enabled then return end
  if toolchain().name == 'missing' and not require('alif.arche').bin() then
    S.tc = nil -- check again next time (maybe it's being installed)
    vim.notify(missing_message(), vim.log.levels.WARN)
    return
  end
  S.enabled = true
  set_hl()
  local g = api.nvim_create_augroup(GROUP, { clear = true })
  api.nvim_create_autocmd('ColorScheme', { group = g, callback = set_hl })
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'TextChangedP' }, { group = g, callback = function(ev)
    if ev.buf == S.src then
      if S.tl then M.timeline_exit() end -- the code changed: that recording is stale
      schedule(450)
    end
  end })
  api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, { group = g, callback = function(ev)
    if ev.buf == S.src then schedule(250) end
  end })
  api.nvim_create_autocmd({ 'BufEnter', 'FileType' }, { group = g, callback = function(ev)
    vim.schedule(function() if api.nvim_get_current_buf() == ev.buf then on_enter(ev.buf) end end)
  end })
  api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, { group = g, callback = function(ev)
    if not valid_win() then return end
    if ev.event == 'WinResized' and vim.tbl_contains(vim.v.event.windows or {}, S.win) then
      S.width = api.nvim_win_get_width(S.win) -- you resized it (dragged, <leader>=): keep that width
    end
    vim.schedule(render)
  end })
  api.nvim_create_autocmd('WinClosed', { group = g, callback = function(ev)
    if tonumber(ev.match) == S.win then S.win, S.previous = nil, nil end
  end })
  api.nvim_create_autocmd('BufDelete', { group = g, callback = function(ev)
    if ev.buf == S.src then S.src = nil; M.close_panel() end
  end })
  on_enter(source or api.nvim_get_current_buf(), target)
  if not valid_win() then
    -- Not in a C++ or Arche file right now: say so once; the panel opens when you go to one.
    require('alif.toast').show('The diagram opens in C++ and Arche files', { id = 'memdiag', color = '#8b949e', timeout = 2500 })
  end
end

function M.disable()
  if S.tl then M.timeline_exit() end
  S.enabled = false
  pcall(api.nvim_del_augroup_by_name, GROUP)
  if S.timer then S.timer:stop() end
  S.gen = S.gen + 1
  S.busy, S.again = false, false
  M.close_panel()
  S.src, S.built_hash, S.stop_key, S.data, S.built_ok, S.lang = nil, nil, nil, nil, nil, nil
  require('alif.arche').reset()
  if S.dir then vim.fn.delete(S.dir, 'rf'); S.dir = nil end
end

function M.toggle_panel()
  if not S.enabled then return M.enable() end
  if valid_win() then M.close_panel() else on_enter(api.nvim_get_current_buf()) end
end

-- :diagram / :diag — the diagram on or off, with or without study mode.
function M.toggle()
  if S.enabled and valid_win() then M.disable() return end
  if S.enabled then on_enter(api.nvim_get_current_buf()) else M.enable() end
end

local function choose_source()
  local sources = vim.tbl_filter(function(info)
    return (info.listed == 1 or #info.windows > 0) and source_lang(info.bufnr) ~= nil
  end, vim.fn.getbufinfo({ bufloaded = 1 }))
  if #sources == 0 then
    vim.notify('Open a C++ or Arche file to use as the diagram source.')
    return
  end
  if #sources == 1 then return sources[1].bufnr end

  local first = 1
  while true do
    local message, choices = { 'Diagram source' }, {}
    for i = first, math.min(first + 8, #sources) do
      local info = sources[i]
      local path = info.name ~= '' and vim.fn.fnamemodify(info.name, ':~:.') or '[Untitled]'
      local key = tostring(i - first + 1)
      message[#message + 1] = key .. '  ' .. vim.fn.strtrans(path)
      choices[#choices + 1] = '&' .. key
    end
    local offsets = {}
    if first > 1 then
      choices[#choices + 1] = '&Previous'
      offsets[#choices] = -9
    end
    if first + 8 < #sources then
      choices[#choices + 1] = '&Next'
      offsets[#choices] = 9
    end
    choices[#choices + 1] = '&Cancel'
    local selected = vim.fn.confirm(table.concat(message, '\n'), table.concat(choices, '\n'), #choices)
    if selected == 0 or selected == #choices then return end
    if not offsets[selected] then return sources[first + selected - 1].bufnr end
    first = first + offsets[selected]
  end
end

local function show_in_empty_tile()
  local target = api.nvim_get_current_win()
  local source = choose_source()
  if not source then return end
  if S.enabled then
    M.close_panel()
    on_enter(source, target)
  else
    M.enable(source, target)
  end
end

-- Grabbing the red edge inside the panel resizes it too (the real border next to it is
-- blank in this config, so the edge is the thing you can see). Native dragging of the
-- border itself keeps working.
local function setup_drag()
  local press, drag, release = vim.keycode('<LeftMouse>'), vim.keycode('<LeftDrag>'), vim.keycode('<LeftRelease>')
  local dragging = false
  vim.on_key(function(_, typed)
    if typed ~= press and typed ~= drag and typed ~= release then return end
    if typed == press then
      if not valid_win() then return end
      local m = vim.fn.getmousepos()
      if m.winid == S.win and m.wincol == 1 then dragging = true return '' end
    elseif dragging then
      if typed == release then dragging = false end
      local col = vim.fn.getmousepos().screencol
      vim.schedule(function()
        if not valid_win() then return end
        local w = math.max(MIN_W, math.min(vim.o.columns - col + 1, vim.o.columns - 20))
        if w ~= api.nvim_win_get_width(S.win) then api.nvim_win_set_width(S.win, w) end
      end)
      return ''
    end
  end, api.nvim_create_namespace('memdiag_drag'))
end

function M.setup()
  setup_drag()
  api.nvim_create_user_command('Diagram', function(o)
    local a = vim.split(vim.trim(o.args), '%s+', { trimempty = true })
    if a[1] == 'export' then return M.export(a[2] == 'gif' and 'gif' or 'png') end
    if a[1] == 'given' or a[1] == 'forget' or a[1] == 'why' then
      -- Arche: :diag given ATOM, :diag forget [ATOM], :diag why ATOM (opens the diagram if it's off)
      local rest = vim.trim(o.args):gsub('^%S+%s*', '')
      if not require('alif.arche').command(a[1], rest) then return end
      if S.enabled and valid_win() and S.lang == 'arche' then return M.refresh() end
      if S.enabled then return on_enter(api.nvim_get_current_buf()) end
      return M.enable()
    end
    local buf = api.nvim_get_current_buf()
    if #a == 0 and not source_lang(buf) and require('alif.ascii').is_empty(buf) then
      return show_in_empty_tile()
    end
    M.toggle()
  end, { nargs = '*', desc = 'Toggle the diagram (C++ memory, Arche reasoning); :diag export [gif] saves it as an image',
    complete = function(arg, line)
      local opts = line:match('export%s') and { 'gif', 'png' }
        or line:match('forget%s') and require('alif.arche').givens()
        or (line:match('given%s') or line:match('why%s')) and {}
        or { 'export', 'given', 'forget', 'why' }
      return vim.tbl_filter(function(x) return x:find(arg, 1, true) == 1 end, opts)
    end })
  vim.cmd([[cnoreabbrev <expr> diagram getcmdtype() == ':' && getcmdline() ==# 'diagram' ? 'Diagram' : 'diagram']])
  vim.cmd([[cnoreabbrev <expr> diag getcmdtype() == ':' && getcmdline() ==# 'diag' ? 'Diagram' : 'diag']])
  -- :timeline — replay the run in the diagram (and focus it so ←/→ work); again to leave.
  api.nvim_create_user_command('Timeline', function()
    if S.tl then return M.timeline_exit() end
    M.timeline('first')
    if valid_win() then api.nvim_set_current_win(S.win) end
  end, { desc = 'Step through the run in the memory diagram' })
  vim.cmd([[cnoreabbrev <expr> timeline getcmdtype() == ':' && getcmdline() ==# 'timeline' ? 'Timeline' : 'timeline']])
  api.nvim_create_user_command('MemoryDiagram', M.toggle_panel, { desc = 'Toggle the diagram panel (C++ memory, Arche reasoning)' })
  vim.cmd([[cnoreabbrev <expr> memorydiagram getcmdtype() == ':' && getcmdline() ==# 'memorydiagram' ? 'MemoryDiagram' : 'memorydiagram']])
  api.nvim_create_autocmd('VimLeavePre', { callback = function()
    if S.dir then vim.fn.delete(S.dir, 'rf') end
  end })
end

-- for tests
M._state = S
M._stop_point = stop_point

-- What the diagram knows right now, for the tutor (alif/tutor.lua).
-- For Arche (lang = 'arche') compiled means it loads, errors are arche's, and arche holds what
-- follows (alif/arche.lua state()).
function M.state()
  if S.lang == 'arche' then
    local a = require('alif.arche').state()
    return {
      enabled = S.enabled, src = S.src, lang = 'arche', compiled = a.loaded, errors = a.errors, arche = a,
      win = valid_win() and S.win or nil,
    }
  end
  return {
    enabled = S.enabled, src = S.src, lang = S.lang, compiled = S.built_ok, errors = S.errors, data = S.data,
    line = S.line, win = valid_win() and S.win or nil,
  }
end

-- Draw again from what's known (alif/arche.lua calls this when its results come in).
function M.redraw() if S.enabled and valid_win() then render() end end

return M
