-- Arche (~/arche: a small rule language, .arc files) in this config.
--
--   filetype  *.arc is `arche` (comments are `--`)
--   errors    `arche check` runs as you edit; its errors and warnings show inline like any other
--             diagnostics, so :errs and study mode hide them like they hide the C++ ones
--   diagram   :diag in an .arc file shows the reasoning instead of memory. The panel is
--             memdiag.lua's; this module fills it: every fact that follows (`arche all`) with the
--             rule behind it, then whatever the cursor is on:
--               a label (P3, A1) or a line of a rule   what it concludes, why, and what cites it
--               a name (ask, weekend_plans)            the facts that mention it, and why
--               a given                                why that fact holds
--             <CR> on a fact in the panel explains that one instead.
--   givens    :diag given ATOM adds a fact about the situation for this file (like the REPL),
--             :diag forget ATOM drops it (:diag forget drops them all), :diag why ATOM explains
--             any fact, including one that doesn't follow.
--
-- The binary: vim.g.arche_bin, else `arche` on PATH, else ~/.cargo/bin/arche, else a build in
-- ~/arche/target (release first). `cargo install --path ~/arche` puts it on PATH.
local M = {}
local api = vim.api

local LINT_NS = api.nvim_create_namespace('arche_check')
local GROUP = 'dream_arche'

-- ------------------------------------------------------------------------- running arche
function M.bin()
  for _, p in ipairs({ vim.g.arche_bin or '', vim.fn.exepath('arche'), '~/.cargo/bin/arche',
    '~/arche/target/release/arche', '~/arche/target/debug/arche' }) do
    if p ~= '' then
      p = vim.fn.expand(p)
      if vim.fn.executable(p) == 1 then return p end
    end
  end
end

-- arche reads files, not buffers: each buffer gets a copy in a temp dir of its own, under the
-- buffer's file name, so messages say `life.arc:12:8`.
local copies = {} -- buf -> { dir, name, text }

local function write_copy(buf, lines)
  local c = copies[buf]
  if not c then
    local name = vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ':t')
    c = { dir = vim.fn.tempname() .. '-arche', name = name ~= '' and name or 'untitled.arc' }
    vim.fn.mkdir(c.dir, 'p')
    copies[buf] = c
  end
  lines = lines or api.nvim_buf_get_lines(buf, 0, -1, false)
  local text = table.concat(lines, '\n')
  if text ~= c.text then
    vim.fn.writefile(lines, c.dir .. '/' .. c.name)
    c.text = text
  end
  return c.dir, c.name
end

local function drop_copy(buf)
  local c = copies[buf]
  if c then vim.fn.delete(c.dir, 'rf') end
  copies[buf] = nil
end

local function run(args, cwd, cb)
  local bin = M.bin()
  if not bin then return end
  vim.system(vim.list_extend({ bin }, args), { text = true, cwd = cwd, timeout = 10000 }, vim.schedule_wrap(cb))
end

local function split(s)
  local out = vim.split(s or '', '\n', { plain = true })
  if out[#out] == '' then out[#out] = nil end
  return out
end

-- ------------------------------------------------------------------------- errors inline
-- `arche check` prints  life.arc:12:8: error: message   then the line, a row of ^ under the
-- problem, and notes indented two spaces. Columns count characters; diagnostics want bytes.
local function byte_col(buf, lnum, chars)
  local line = api.nvim_buf_get_lines(buf, lnum, lnum + 1, false)[1] or ''
  local b = vim.fn.byteidx(line, chars)
  return b >= 0 and b or #line
end

function M.parse_check(out, name, buf)
  local lines, diags = split(out), {}
  local i = 1
  while i <= #lines do
    local file, l, c, sev, msg = lines[i]:match('^(.-):(%d+):(%d+): (%a+): (.*)$')
    if not file then sev, msg = lines[i]:match('^(%a+): (.*)$') end
    if (sev == 'error' or sev == 'warn') and (not file or file == name) then
      local lnum, col, len = file and tonumber(l) - 1 or 0, file and tonumber(c) - 1 or 0, nil
      local j = i + 1
      if lines[j] and lines[j]:match('^%s*%d+ | ') then j = j + 1 end
      local carets = lines[j] and lines[j]:match('^%s+|%s*(%^+)%s*$')
      if carets then len, j = #carets, j + 1 end
      local notes = {}
      while lines[j] and lines[j]:match('^  %S') do notes[#notes + 1] = vim.trim(lines[j]); j = j + 1 end
      if #notes > 0 then msg = msg .. '\n' .. table.concat(notes, '\n') end
      diags[#diags + 1] = {
        lnum = lnum, col = byte_col(buf, lnum, col), end_col = len and byte_col(buf, lnum, col + len) or nil,
        severity = sev == 'error' and vim.diagnostic.severity.ERROR or vim.diagnostic.severity.WARN,
        message = msg, source = 'arche',
      }
      i = j
    else
      i = i + 1
    end
  end
  return diags
end

local function lint(buf)
  if not (api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == 'arche' and M.bin()) then return end
  local tick = api.nvim_buf_get_changedtick(buf)
  local dir, name = write_copy(buf)
  run({ 'check', name }, dir, function(r)
    if not api.nvim_buf_is_valid(buf) or api.nvim_buf_get_changedtick(buf) ~= tick then return end
    vim.diagnostic.set(LINT_NS, buf, M.parse_check(r.stdout, name, buf))
  end)
end

local lint_timers = {}
local function lint_soon(buf, ms)
  local t = lint_timers[buf] or vim.uv.new_timer()
  lint_timers[buf] = t
  t:stop()
  t:start(ms, 0, vim.schedule_wrap(function() lint(buf) end))
end

-- ------------------------------------------------------------------------- the diagram's state
local D = {
  buf = nil, hash = nil, dir = nil, name = nil,
  all = nil,          -- { facts = { {fact, label, suppressed} }, conflicts = {lines} } or { failed = text }
  focus = nil,        -- what the cursor is on: { key, kind = 'label'|'name'|'fact', value }
  pick = nil,         -- a fact chosen with <CR> / :diag why, for as long as the focus stays put
  pick_focus = nil,
  why = nil, deps = nil, pending = {},
  rowfacts = {},      -- panel row -> fact, for <CR>
  missing = false,
}
local givens = {} -- buf -> facts added with :diag given

local function key(fact) return (vim.trim(fact):gsub('^not%s+', '!'):gsub('%s+', '')) end

local function redraw() require('rose.memdiag').redraw() end

local function parse_all(out)
  local facts, conflicts, in_conflicts = {}, {}, false
  for _, line in ipairs(split(out)) do
    if line == 'unresolved conflicts:' then in_conflicts = true
    elseif in_conflicts then
      if line ~= '' then conflicts[#conflicts + 1] = line:sub(3) end
    elseif line ~= '' and line ~= 'no facts.' then
      local fact, label, rest = line:match('^(.-)%s%s%s+(%S+)(.*)$') -- columns are 3+ spaces apart
      if fact then
        facts[#facts + 1] = { fact = fact, label = label, suppressed = rest:match('suppressed') and vim.trim(rest) or nil }
      end
    end
  end
  return { facts = facts, conflicts = conflicts }
end

-- ------------------------------------------------------------------------- what the cursor is on
local ITEMS = { primitive = true, define = true, axiom = true, prop = true, given = true, prefer = true }
local WORDS = { primitive = true, define = true, axiom = true, prop = true, from = true, given = true,
  prefer = true, over = true, note = true, ['and'] = true, ['not'] = true, unless = true }

-- The identifier under the cursor (not the next one along, like <cword>).
local function word_at(line, col)
  local init = 1
  while true do
    local s, e = line:find('[%w_]+', init)
    if not s or s > col + 1 then return nil end
    if e >= col + 1 then return line:sub(s, e), s end
    init = e + 1
  end
end

local function focus_at(buf, win)
  if not (win and win ~= -1 and api.nvim_win_is_valid(win)) then return nil end
  local row, col = unpack(api.nvim_win_get_cursor(win))
  local lines = api.nvim_buf_get_lines(buf, 0, row, false)
  local line = lines[row] or ''
  if line:match('^%s*%-%-') or line:match('^%s*$') then return nil end
  -- The item this row belongs to: the nearest line above that starts at column 0 (rules,
  -- notes and continuations are indented under it). After its `note:` it's all prose.
  local start
  for r = row, 1, -1 do
    if lines[r]:match('^%S') and not lines[r]:match('^%-%-') then start = r break end
  end
  local item = start and lines[start]:gsub('%s*%-%-.*$', '')
  if not (item and ITEMS[item:match('^(%l+)') or '']) then item = nil end
  local prose = line:match('^define[^:]*:()')
  for r = start or row + 1, row do
    local p = lines[r]:gsub('%-%-.*$', ''):find('note:', 1, true)
    if p and (r < row or p <= col + 1) then prose = 1 end
  end
  local comment = line:find('%-%-')
  local w, at = word_at(line, col)
  if w and not (comment and at > comment) then
    if w:match('^%u%d+$') then return { key = 'label:' .. w, kind = 'label', value = w } end
    -- a name: not a keyword, not a variable (one letter), not in prose
    if not WORDS[w] and #w > 1 and w:match('^[%l_]') and not (prose and at >= prose) then
      return { key = 'name:' .. w, kind = 'name', value = w }
    end
  end
  if not item then return nil end
  local label = item:match('^axiom%s+(%u%d+)') or item:match('^prop%s+(%u%d+)')
  if label then return { key = 'label:' .. label, kind = 'label', value = label } end
  local fact = item:match('^given%s+(.-)%s*$')
  if fact and fact ~= '' then return { key = 'fact:' .. key(fact), kind = 'fact', value = fact } end
  local name = item:match('^define%s+([%l_][%w_]*)') or item:match('^primitive%s+([%l_][%w_]*)')
  if name then return { key = 'name:' .. name, kind = 'name', value = name } end
end

-- The facts the focus is about, and the one to explain.
local function mentions(fact, name)
  return (' ' .. fact .. ' '):find('[^%w_]' .. vim.pesc(name) .. '[^%w_]') ~= nil
end

local function focus_rows()
  local f, a, rows = D.focus, D.all, {}
  if not (f and a and a.facts) then return rows end
  for _, x in ipairs(a.facts) do
    if (f.kind == 'label' and x.label == f.value) or (f.kind == 'name' and mentions(x.fact, f.value))
      or (f.kind == 'fact' and key(x.fact) == key(f.value)) then
      rows[#rows + 1] = x.fact
    end
  end
  return rows
end

local function why_target()
  if D.pick then return D.pick end
  local rows = focus_rows()
  if rows[1] then return rows[1] end
  if D.focus and D.focus.kind == 'fact' then return D.focus.value end
end

-- ------------------------------------------------------------------------- refresh
local function with_givens(args, buf)
  for _, g in ipairs(givens[buf] or {}) do vim.list_extend(args, { '--given', g }) end
  return args
end

local function fetch_focus(h)
  local buf = D.buf
  local target = why_target()
  local wk = target and (h .. 'why' .. target)
  if target and not (D.why and D.why.hash == h and D.why.fact == target) and not D.pending[wk] then
    D.pending[wk] = true
    run(with_givens({ 'why', D.name, target }, buf), D.dir, function(r)
      D.pending[wk] = nil
      if h ~= D.hash then return end
      D.why = { hash = h, fact = target, ok = r.code == 0, text = r.code == 0 and r.stdout or r.stderr }
      redraw()
    end)
  end
  local label = D.focus and D.focus.kind == 'label' and D.focus.value
  local dk = label and (h .. 'deps' .. label)
  if label and not (D.deps and D.deps.hash == h and D.deps.label == label) and not D.pending[dk] then
    D.pending[dk] = true
    run({ 'deps', D.name, label }, D.dir, function(r)
      D.pending[dk] = nil
      if h ~= D.hash then return end
      D.deps = { hash = h, label = label, ok = r.code == 0, text = r.code == 0 and r.stdout or r.stderr }
      redraw()
    end)
  end
end

-- Called by memdiag.lua whenever the diagram should catch up (edits, cursor moves).
function M.refresh(buf, win)
  if D.buf ~= buf then
    D.buf, D.hash, D.all, D.why, D.deps, D.pick, D.pending = buf, nil, nil, nil, nil, nil, {}
  end
  D.missing = not M.bin()
  if D.missing then return redraw() end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local h = vim.fn.sha256(table.concat(lines, '\n') .. '\n\1givens\n' .. table.concat(givens[buf] or {}, '\n'))
  D.focus = focus_at(buf, win)
  if D.pick and D.pick_focus ~= (D.focus and D.focus.key) then D.pick = nil end
  if h == D.hash then
    if D.all and not D.all.failed then fetch_focus(h) end
    return redraw()
  end
  -- something changed: work out every fact again (the old picture stays up meanwhile)
  D.hash = h
  D.dir, D.name = write_copy(buf, lines)
  run(with_givens({ 'all', D.name }, buf), D.dir, function(r)
    if h ~= D.hash then return end
    if r.code == 0 or r.code == 2 then
      D.all = parse_all(r.stdout)
      fetch_focus(h)
    elseif r.code == 1 then
      D.all = { failed = r.stderr ~= '' and r.stderr or r.stdout }
    else
      D.all = { failed = 'arche stopped: ' .. ((r.signal == 15 or r.signal == 9) and 'it took too long' or ('exit ' .. r.code)) }
    end
    redraw()
  end)
end

-- <CR> in the panel: explain the fact on that row. Returns false when there's none there.
function M.pick_row(row)
  local fact = D.rowfacts[row]
  if not fact then return false end
  D.pick, D.pick_focus = fact, D.focus and D.focus.key
  M.refresh(D.buf, vim.fn.bufwinid(D.buf))
  return true
end

-- ------------------------------------------------------------------------- drawing
-- On memdiag_draw's canvas, in the memory diagram's colors:
--
--   🌹 reasoning                                 3 facts
--
--    facts
--   ╭───────────────────────────────────────────────╮
--   │   uncertain(weekend_plans)    given           │
--   │ ▶ ask(weekend_plans)          P1              │
--   ╰───────────────────────────────────────────────╯
--   ╭ why ask(weekend_plans) ───────────────────────╮
--   │ …the `arche why` tree…                        │
--   ╰───────────────────────────────────────────────╯
local chars

local function fit(s, n)
  if n <= 0 then return '' end
  local cs = chars(s)
  if #cs <= n then return s end
  return table.concat(cs, '', 1, math.max(1, n - 1)) .. '…'
end

local function width(s) return #chars(s) end

-- Rows (lists of {text, hl}) laid out in `room` columns, word-wrapped: a row too long carries
-- on below, two columns deeper than it starts. Returns the lines (lists of {x, text, hl}) and,
-- for each line, the row it came from.
local function wrap(rows, room)
  local out, from = {}, {}
  for i, r in ipairs(rows) do
    local lead = (r[1] and not r[1][2]) and width(r[1][1]:match('^ *')) or 0
    local line, x, start = {}, 0, 0
    for _, seg in ipairs(r) do
      local s, pos = seg[1], 1
      while pos <= #s do
        local a, b = s:find('^%s*%S+', pos) -- spaces, then a word
        if not a then a, b = pos, #s end   -- only spaces left
        local tok = s:sub(a, b)
        pos = b + 1
        if x + width(tok) > room and x > start then
          out[#out + 1], from[#out + 1] = line, i
          start = math.min(lead + 2, math.floor(room / 2))
          line, x = {}, start
          tok = tok:gsub('^%s+', '')
        end
        tok = fit(tok, room - x)
        if tok ~= '' then line[#line + 1] = { x, tok, seg[2] } end
        x = x + width(tok)
      end
    end
    out[#out + 1], from[#out + 1] = line, i
  end
  return out, from
end

-- A box across the panel around rows. on_row(i, y): row i landed on panel line y. Returns the
-- line below the box.
local function section(c, y, w, title, rows, border, on_row)
  local lines, from = wrap(rows, w - 6) -- text runs from column 3 to w-4
  local h = math.max(1, #lines) + 2
  c:box(1, y, w - 2, h, border or 'MemBox')
  if title then
    local x = 3
    for _, t in ipairs(title) do x = c:put(x, y, fit(t[1], w - 3 - x), t[2]) end
  end
  for k, l in ipairs(lines) do
    for _, p in ipairs(l) do c:put(3 + p[1], y + k, p[2], p[3]) end
    if on_row then on_row(from[k], y + k) end
  end
  return y + h
end

local function fact_segs(fact, hl)
  local neg, rest = fact:match('^(not )(.*)$')
  if neg then return { neg, 'MemDtor' }, { rest, hl } end
  return { fact, hl }
end

-- `arche why` output, colored line by line.
local function why_rows(text)
  local rows, part = {}, 'tree'
  for i, line in ipairs(split(text)) do
    local ind, body = line:match('^(%s*)(.*)$')
    local r = { { ind } }
    local function add(s, hl) if s and s ~= '' then r[#r + 1] = { s, hl } end end
    local function leaf(s, head) -- "rested(sam)        given  (+1 other derivation)"
      local fact, gap, note = s:match('^(.-)(%s%s+)(%S.*)$')
      if not fact then return add(s, head and 'MemFn' or 'MemValue') end
      add(fact, head and 'MemFn' or 'MemName')
      add(gap)
      local word, more = note:match('^(%S+)(.*)$')
      local hl = word:match('^%u%d+$') and 'MemType' or (note:match('^does not follow') and 'MemWarn') or 'MemDim'
      if note:match('^%(see above%)') or note:match('^does not follow') then word, more = note, '' end
      add(word, hl)
      add(more, 'MemDim')
    end
    if i == 1 then
      local fact, tail = body:match('^(.-)( does not follow%.)$')
      local sfact, sup = body:match('^(.-)(%s+%(suppressed: .*)$')
      if fact then add(fact, 'MemFn'); add(tail, 'MemWarn')
      elseif sfact then add(sfact, 'MemDim'); add(sup, 'MemWarn')
      else leaf(body, true) end
    elseif body:match('rests on:$') then part = 'rests'; add(body, 'MemSection')
    elseif body == 'definitions:' then part = 'defs'; add(body, 'MemSection')
    elseif body == 'notes:' then part = 'notes'; add(body, 'MemSection')
    elseif body:match('^conflict:') then add(body, 'MemWarn')
    elseif part ~= 'tree' then
      local name, gap, rest = body:match('^(.-)(%s%s+)(.*)$')
      if #ind > 4 or body:match('^note:') or not name then add(body, 'MemNote')
      else
        add(name, name:match('^%u%d+$') and 'MemType' or 'MemName')
        add(gap)
        add(rest, part == 'rests' and 'MemValue' or 'MemNote')
      end
    else
      local label, with = body:match('^by (%u%d+)(.*)$')
      local could, how = body:match('^(%u%d+)( could conclude it.*)$')
      if label then
        local bind, alt = with:match('^(.-)(%s+%(%+.*)$')
        add('by ', 'MemDim'); add(label, 'MemType'); add(bind or with, 'MemDim'); add(alt, 'MemNote')
      elseif could then add(could, 'MemType'); add(how, 'MemDim')
      elseif body:match(' does not follow$') then
        local f = body:match('^(.-) does not follow$')
        add(f, 'MemName'); add(' does not follow', 'MemWarn')
      elseif body:match('^its conditions') or body:match('^it isn\'t given') then add(body, 'MemDim')
      else leaf(body, false) end
    end
    rows[#rows + 1] = r
  end
  return rows
end

local function deps_rows(text)
  local rows = {}
  for _, line in ipairs(split(text)) do
    local ind, label, gap, body = line:match('^(%s*)(%u%d+)(%s+)(.*)$')
    if label then rows[#rows + 1] = { { ind }, { label, 'MemType' }, { gap }, { body, 'MemValue' } }
    else rows[#rows + 1] = { { line, 'MemDim' } } end
  end
  return rows
end

local function dim_rows(text, hl)
  local rows = {}
  for _, line in ipairs(split(text)) do rows[#rows + 1] = { { line, hl or 'MemDim' } } end
  return rows
end

local function plural(n, word) return ('%d %s%s'):format(n, word, n == 1 and '' or 's') end

function M.view(w, h)
  local draw = require('rose.memdiag_draw')
  chars = draw.chars
  D.rowfacts = {}
  local c = draw.canvas(w)
  local x = c:put(1, 0, '🌹', 'MemTitle')
  c:row(0).ch[x], x = '', x + 1 -- the emoji is two cells wide
  c:put(x + 1, 0, 'reasoning', 'MemSection')
  local function status(text, hl) c:put(math.max(x + 12, w - width(text) - 1), 0, text, hl) end
  if D.missing then
    status('arche not found', 'MemWarn')
    c:put(2, 2, 'The reasoning diagram runs the arche binary. Build and install it:', 'MemNote')
    c:put(4, 4, 'cargo install --path ~/arche', 'MemValue')
    c:put(2, 6, fit('or point vim.g.arche_bin at it.', w - 3), 'MemNote')
    return c:render()
  end
  local a = D.all
  if not a then status('…', 'MemNote'); return c:render() end
  if a.failed then return draw.banner('DOES NOT LOAD', w, h) end

  local facts, conflicts = a.facts, a.conflicts
  local nconf = 0
  for _, l in ipairs(conflicts) do if not l:match('^%s') then nconf = nconf + 1 end end
  if nconf > 0 then status(plural(nconf, 'conflict'), 'MemWarn')
  else status(#facts == 0 and 'no facts' or plural(#facts, 'fact'), 'MemNote') end

  -- every fact, with what it comes from
  local in_focus, target = {}, why_target()
  for _, f in ipairs(focus_rows()) do in_focus[f] = true end
  local fw = 0
  for _, f in ipairs(facts) do fw = math.max(fw, width(f.fact)) end
  fw = math.min(fw, math.max(8, w - 18))
  local rows, row_fact = {}, {}
  for _, f in ipairs(facts) do
    local mark = (target and key(f.fact) == key(target)) and { '▶ ', 'MemTitle' }
      or (in_focus[f.fact] and { '● ', 'MemPtr' }) or { '  ' }
    local hl = f.suppressed and 'MemDim' or (in_focus[f.fact] and 'MemValue' or 'MemName')
    local lab = f.label == 'given' and 'MemDim' or 'MemType'
    local r = { mark }
    vim.list_extend(r, { fact_segs(fit(f.fact, fw), hl) })
    r[#r + 1] = { string.rep(' ', fw - width(fit(f.fact, fw)) + 3) }
    r[#r + 1] = { f.label, f.suppressed and 'MemDim' or lab }
    if f.suppressed then r[#r + 1] = { '  ' .. f.suppressed, 'MemDim' } end
    rows[#rows + 1] = r
    row_fact[#rows] = f.fact
  end
  if #facts == 0 then rows[1] = { { 'nothing follows yet: add a given, or :diag given ATOM', 'MemDim' } } end
  c:put(2, 2, 'facts', 'MemDim')
  local y = section(c, 3, w, nil, rows, 'MemBox', function(i, ry) D.rowfacts[ry] = row_fact[i] end)

  if nconf > 0 then
    local crows = {}
    for _, l in ipairs(conflicts) do crows[#crows + 1] = { { l, l:match('^%s') and 'MemNote' or 'MemWarn' } } end
    y = section(c, y, w, { { ' unresolved conflicts ', 'MemWarn' } }, crows, 'MemWarn')
  end

  -- what the cursor is on
  local f = D.focus
  if target then
    local wy = D.why and D.why.fact == target and D.why
    local wrows = not wy and { { { '…', 'MemDim' } } } or (wy.ok and why_rows(wy.text) or dim_rows(wy.text, 'MemWarn'))
    y = section(c, y, w, { { ' why ', 'MemSection' }, { target .. ' ', 'MemFn' } }, wrows, 'MemFrame')
  elseif f then
    -- (a claim like `A0: inquiry > certainty` never concludes anything: no line for it)
    local dp = D.deps and D.deps.label == f.value and D.deps.ok and D.deps.text
    local rule = dp and (dp:match('^[^\n]*') or ''):find('=>', 1, true)
    local what = f.kind ~= 'label' and ('nothing that follows mentions ' .. f.value)
      or (rule and (f.value .. ' concludes nothing from these givens'))
    if what then
      c:put(2, y, fit(what, w - 3), 'MemDim')
      y = y + 1
    end
  end
  if f and f.kind == 'label' then
    local dp = D.deps and D.deps.label == f.value and D.deps
    local drows = not dp and { { { '…', 'MemDim' } } } or (dp.ok and deps_rows(dp.text) or dim_rows(dp.text))
    y = section(c, y, w, { { ' cited by ', 'MemSection' }, { f.value .. ' ', 'MemType' } }, drows, 'MemBox')
  end
  if not f and not target then
    c:put(2, y + 1, fit('cursor on a rule, a label or a name: why it holds', w - 3), 'MemDim')
    y = y + 2
  end

  local added = givens[D.buf] or {}
  if #added > 0 then
    y = y + 1
    c:put(2, y, 'given here', 'MemDim')
    for _, g in ipairs(added) do y = y + 1; c:put(4, y, fit(g, w - 5), 'MemNote') end
    y = y + 1
  end
  c:put(1, y + 1, fit('<CR> why this fact · :diag given ATOM · :diag why ATOM', w - 2), 'MemAddr')
  return c:render()
end

-- ------------------------------------------------------------------------- :diag given / forget / why
local function target_buf()
  local cur = api.nvim_get_current_buf()
  if vim.bo[cur].filetype == 'arche' then return cur end
  if D.buf and api.nvim_buf_is_valid(D.buf) then return D.buf end
end

local function unquote(s) return (vim.trim(s):gsub('^"(.*)"$', '%1')) end

-- Checks one fact with arche itself. Returns nil or the error.
local function bad_fact(fact)
  local dir = vim.fn.stdpath('cache') .. '/arche'
  vim.fn.mkdir(dir, 'p')
  if vim.fn.filereadable(dir .. '/empty.arc') == 0 then vim.fn.writefile({}, dir .. '/empty.arc') end
  local r = vim.system({ M.bin(), 'what', 'empty.arc', '--given', fact }, { text = true, cwd = dir }):wait()
  if r.code ~= 1 then return nil end
  return ((r.stderr or ''):match('error: ([^\n]*)') or 'not a fact')
end

-- Returns true when the diagram should catch up.
function M.command(sub, arg)
  local buf = target_buf()
  if not buf then vim.notify('Arche: open an .arc file first'); return false end
  if not M.bin() then vim.notify('Arche: arche not found (cargo install --path ~/arche)', vim.log.levels.WARN); return false end
  arg = unquote(arg or '')
  local list = givens[buf] or {}
  givens[buf] = list
  if sub == 'given' then
    if arg == '' then vim.notify('Usage: :diag given ATOM'); return false end
    local err = bad_fact(arg)
    if err then vim.notify('Arche: ' .. err, vim.log.levels.WARN); return false end
    for _, g in ipairs(list) do if key(g) == key(arg) then vim.notify(arg .. ' is already given'); return false end end
    list[#list + 1] = arg
  elseif sub == 'forget' then
    if arg == '' then givens[buf] = {}
    else
      local i
      for k, g in ipairs(list) do if key(g) == key(arg) then i = k end end
      if not i then vim.notify(arg .. ' isn\'t a given added with :diag given'); return false end
      table.remove(list, i)
    end
  elseif sub == 'why' then
    if arg == '' then vim.notify('Usage: :diag why ATOM'); return false end
    D.pick, D.pick_focus = arg, D.focus and D.focus.key
  end
  return true
end

function M.givens()
  return givens[target_buf() or -1] or {}
end

-- ------------------------------------------------------------------------- for memdiag / the tutor
function M.state()
  local a = D.all
  local loaded
  if a then loaded = not a.failed end
  return {
    loaded = loaded,
    errors = a and a.failed or nil,
    facts = a and a.facts,
    why = D.why and D.why.ok and D.why.text or nil,
  }
end

function M.reset()
  D.buf, D.hash, D.all, D.why, D.deps, D.pick, D.focus, D.pending = nil, nil, nil, nil, nil, nil, nil, {}
end

-- ------------------------------------------------------------------------- setup
function M.setup()
  vim.filetype.add({ extension = { arc = 'arche' } })
  local g = api.nvim_create_augroup(GROUP, { clear = true })
  api.nvim_create_autocmd('FileType', { group = g, pattern = 'arche', callback = function(ev)
    vim.bo[ev.buf].commentstring = '-- %s'
    vim.bo[ev.buf].comments = ':--'
    lint_soon(ev.buf, 0)
    api.nvim_clear_autocmds({ group = g, buffer = ev.buf }) -- FileType can fire again (:e, :set ft)
    api.nvim_create_autocmd({ 'TextChanged', 'InsertLeave', 'BufWritePost' }, { group = g, buffer = ev.buf,
      callback = function() lint_soon(ev.buf, 300) end })
  end })
  api.nvim_create_autocmd({ 'BufDelete', 'BufWipeout' }, { group = g, callback = function(ev)
    if copies[ev.buf] then drop_copy(ev.buf) end
    givens[ev.buf] = nil
    local t = lint_timers[ev.buf]
    if t then t:stop(); t:close(); lint_timers[ev.buf] = nil end
  end })
  api.nvim_create_autocmd('VimLeavePre', { group = g, callback = function()
    for buf in pairs(copies) do drop_copy(buf) end
  end })
end

return M
