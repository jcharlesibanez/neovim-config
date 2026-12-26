-- Notes pinned to files and folders, shown in a red bubble in the bottom right. They persist.
--
--   :note <path> -m "text"   write (or replace) the note; \n starts a new line
--   :note <path>             write it in Markdown, in a split (:w saves, :q closes)
--   :note <path> -d          delete it (so does saving it empty)
--   :note                    the file you're in
--   <leader>n                expand a long note, or minimize the bubble
--
-- The bubble shows the note for the file you're in at the bottom, with the notes of the folders
-- it's in stacked above, the nearest folder lowest.
-- In the explorer it follows the item under the cursor.
--
-- Each note is one Markdown file in stdpath('data')/rose-notes, named after the path it
-- belongs to. Renaming a file leaves its note behind.
local M = {}
local api, uv = vim.api, vim.uv or vim.loop
local ns = api.nvim_create_namespace('rose.notes')

local DIR = vim.fn.stdpath('data') .. '/rose-notes'
local CONDENSED = 6 -- most text rows before a note is condensed
local MAXW = 48
local MARGIN = 1 -- empty rows between the lowest note and the status line
-- The same red and ink as the status line's NORMAL pill.
local RED, FG = '#ff1a3a', '#080608'

local target          -- path whose notes are showing
local focused         -- set by the explorer: it overrides the current file
local expanded = false
local minimized = false
local long = false    -- the current note doesn't fit condensed
local bubbles = {}    -- one { win, buf } per note, top to bottom, so each is only as wide as its text

-- ── Storage ─────────────────────────────────────────────────────────────────────────
-- One spelling per file: absolute, no trailing slash, symlinks followed (~/.config/nvim is one).
local function canonical(path)
  path = vim.fs.normalize(vim.fn.fnamemodify(vim.fs.normalize(path), ':p'))
  if #path > 1 then path = path:gsub('/$', '') end
  local real = uv.fs_realpath(path)
  if real then return real end
  local dir = vim.fs.dirname(path)
  if dir == path then return path end
  return (canonical(dir):gsub('/$', '')) .. '/' .. vim.fs.basename(path)
end

-- Readable, but short enough for any path: the end of the path, then a hash of all of it.
local function note_file(path)
  local readable = path:gsub('[^%w%.%-]+', '_'):sub(-60):gsub('^_', '')
  return ('%s/%s-%s.md'):format(DIR, readable, vim.fn.sha256(path):sub(1, 12))
end

-- The note's text as lines (surrounding blank lines removed), or nil.
local function read(path)
  local ok, lines = pcall(vim.fn.readfile, note_file(path))
  if not ok then return end
  while lines[1] and vim.trim(lines[1]) == '' do table.remove(lines, 1) end
  while lines[#lines] and vim.trim(lines[#lines]) == '' do table.remove(lines) end
  if #lines > 0 then return lines end
end

local function write(path, lines)
  vim.fn.mkdir(DIR, 'p')
  return vim.fn.writefile(lines, note_file(path)) == 0
end

-- ── Markdown → rows of highlighted pieces ───────────────────────────────────────────
-- A row is a list of { text, { highlight, ... } }.
local INLINE = {
  { '`([^`]+)`', 'NoteCode', literal = true },
  { '%*%*(.-[^%s])%*%*', 'NoteBold' },
  { '__(.-[^%s])__', 'NoteBold', word = true },
  { '~~(.-[^%s])~~', 'NoteStrike' },
  { '%*([^%s%*][^%*]-)%*', 'NoteItalic' },
  { '_([^%s_][^_]-)_', 'NoteItalic', word = true },
  { '%[([^%]]+)%]%([^%)]*%)', 'NoteLink' },
}

local function inline(text, hls, out)
  while text ~= '' do
    local best
    for _, rule in ipairs(INLINE) do
      local from = 1
      while true do
        local s, e, inner = text:find(rule[1], from)
        if not s then break end
        -- snake_case and __init__.py are not emphasis
        if rule.word and (text:sub(s - 1, s - 1):match('%w') and s > 1 or text:sub(e + 1, e + 1):match('[%w.]')) then
          from = s + 1
        else
          if not best or s < best.s then best = { s = s, e = e, inner = inner, rule = rule } end
          break
        end
      end
    end
    if not best then break end
    if best.s > 1 then out[#out + 1] = { text:sub(1, best.s - 1), hls } end
    local inside = vim.list_extend({ best.rule[2] }, hls)
    if best.rule.literal then out[#out + 1] = { best.inner, inside } else inline(best.inner, inside, out) end
    text = text:sub(best.e + 1)
  end
  if text ~= '' then out[#out + 1] = { text, hls } end
  return out
end

-- Word-wrap pieces to `width` cells; continuation rows are indented by `indent`.
local function wrap(pieces, width, indent, rows)
  local row, w = {}, 0
  local function flush()
    rows[#rows + 1] = row
    row, w = { { string.rep(' ', indent), {} } }, indent
  end
  local function add(text, hls)
    row[#row + 1] = { text, hls }
    w = w + vim.fn.strdisplaywidth(text)
  end
  for _, piece in ipairs(pieces) do
    for space, word in piece[1]:gmatch('(%s*)(%S*)') do
      local need = vim.fn.strdisplaywidth(space .. word)
      if word ~= '' and w + need > width and w > indent then
        flush()
        space = ''
      end
      if space ~= '' then add(space, piece[2]) end
      while vim.fn.strdisplaywidth(word) > width - w do -- a word longer than the row
        local n = vim.fn.strchars(word)
        while n > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(word, 0, n)) > width - w do n = n - 1 end
        add(vim.fn.strcharpart(word, 0, n), piece[2])
        word = vim.fn.strcharpart(word, n)
        flush()
      end
      if word ~= '' then add(word, piece[2]) end
    end
  end
  rows[#rows + 1] = row
end

local function markdown(lines, width, rows)
  local fence = false
  for _, line in ipairs(lines) do
    line = line:gsub('\t', '    ')
    if line:match('^%s*```') or line:match('^%s*~~~') then
      fence = not fence
    elseif fence then
      wrap({ { line, { 'NoteCode' } } }, width, 0, rows)
    else
      local indent, rest = line:match('^(%s*)(.*)$')
      local marks, head = rest:match('^(#+)%s+(.*)$')
      local box, task = rest:match('^[-*+]%s+%[([ xX])%]%s+(.*)$')
      local bullet = rest:match('^[-*+]%s+(.*)$')
      local num, item = rest:match('^(%d+[.)]%s+)(.*)$')
      local quote = rest:match('^>%s?(.*)$')
      local lead, body, hls = '', rest, {}
      if marks then
        body, hls = head, { #marks == 1 and 'NoteH1' or 'NoteH' }
      elseif rest:match('^%-%-%-+$') or rest:match('^%*%*%*+$') then
        lead, body = string.rep('─', width), ''
      elseif box then
        lead, body = box == ' ' and '☐ ' or '☑ ', task
        if box ~= ' ' then hls = { 'NoteStrike' } end
      elseif bullet then
        lead, body = '• ', bullet
      elseif num then
        lead, body = num, item
      elseif quote then
        lead, body, hls = '▎ ', quote, { 'NoteItalic' }
      end
      lead = indent .. lead
      local pieces = inline(body, hls, {})
      if lead ~= '' then table.insert(pieces, 1, { lead, {} }) end
      wrap(pieces, width, math.min(vim.fn.strdisplaywidth(lead), math.floor(width / 2)), rows)
    end
  end
end

-- ── The bubble ──────────────────────────────────────────────────────────────────────
local function set_highlights()
  local hl = function(n, spec) api.nvim_set_hl(0, n, spec) end
  hl('NoteBubble', { fg = FG, bg = RED })
  hl('NoteEdge', { fg = RED, bg = 'NONE' })
  hl('NotePill', { fg = FG, bg = RED, bold = true })
  hl('NoteTitle', { fg = FG, bold = true })
  hl('NoteHint', { fg = '#4a0610', italic = true })
  hl('NoteH1', { fg = FG, bold = true, underline = true })
  hl('NoteH', { fg = FG, bold = true })
  hl('NoteBold', { bold = true })
  hl('NoteItalic', { italic = true })
  hl('NoteStrike', { strikethrough = true })
  hl('NoteLink', { underline = true })
  hl('NoteCode', { fg = '#ffd8dc', bg = '#160e14' })
end

-- Close the bubbles from number `from` on.
local function close_from(from)
  local closed = false
  for i = #bubbles, from, -1 do
    if api.nvim_win_is_valid(bubbles[i].win) then
      pcall(api.nvim_win_close, bubbles[i].win, true)
      closed = true
    end
    bubbles[i] = nil
  end
  return closed
end

local function hide()
  if close_from(1) then require('rose.toast').reflow() end
end

-- The noted paths that apply to `path`: itself first, then each folder above it.
local function chain(path)
  local found = {}
  while path do
    local lines = read(path)
    if lines then found[#found + 1] = { path = path, lines = lines } end
    local up = vim.fs.dirname(path)
    path = up ~= path and up or nil
  end
  return found
end

local function name_of(path)
  if path == uv.os_homedir() then return '~' end
  if path == '/' then return '/' end
  return vim.fs.basename(path) .. (vim.fn.isdirectory(path) == 1 and '/' or '')
end

-- Draw bubble number `i`. One row is a pill like the status line's mode. More rows are one solid
-- block: the round caps are a single row tall, so its four corners are cut with block glyphs.
local CORNERS = { '\u{1fb41}', '\u{1fb4c}', '\u{1fb52}', '\u{1fb5d}' } -- top left, top right, bottom left, bottom right
local function show(i, rows, row_width, top, edge, lone)
  local inner = 1
  for _, row in ipairs(rows) do inner = math.max(inner, row_width(row)) end
  local lines, marks, fills = {}, {}, {}
  for r, row in ipairs(rows) do
    local left, right = ' ', ' '
    if #rows == 1 then left, right = '\u{e0b6}', '\u{e0b4}'
    elseif r == 1 then left, right = CORNERS[1], CORNERS[2]
    elseif r == #rows then left, right = CORNERS[3], CORNERS[4] end
    local text = left
    for _, piece in ipairs(row) do
      for depth, group in ipairs(piece[2] or {}) do -- innermost style first: it wins
        marks[#marks + 1] = { r - 1, #text, #text + #piece[1], group, 200 - depth }
      end
      text = text .. piece[1]
    end
    text = text .. string.rep(' ', inner - row_width(row))
    lines[r] = text .. right
    local edge_row = r == 1 or r == #rows
    fills[r] = { r - 1, edge_row and #left or 0, edge_row and #text or #lines[r] }
  end
  local width = inner + 2

  local b = bubbles[i] or {}
  bubbles[i] = b
  if not (b.buf and api.nvim_buf_is_valid(b.buf)) then
    b.buf = api.nvim_create_buf(false, true)
    vim.bo[b.buf].bufhidden = 'hide'
  end
  api.nvim_buf_set_lines(b.buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(b.buf, ns, 0, -1)
  -- Red everywhere but the end cells of the first and last row, which are see-through outside
  -- their shape.
  local fill = lone and 'NotePill' or 'NoteBubble' -- a lone pill is bold, like the mode
  for _, f in ipairs(fills) do
    api.nvim_buf_set_extmark(b.buf, ns, f[1], f[2], { end_col = f[3], hl_group = fill, priority = 50 })
  end
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(b.buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4], priority = m[5] })
  end

  local cfg = {
    relative = 'editor', width = width, height = #lines, style = 'minimal', focusable = false,
    zindex = focused and 70 or 40, border = 'none', row = top, col = math.max(0, edge - width - 1),
  }
  if b.win and api.nvim_win_is_valid(b.win) and api.nvim_win_get_tabpage(b.win) == api.nvim_get_current_tabpage() then
    api.nvim_win_set_config(b.win, cfg)
    api.nvim_win_set_buf(b.win, b.buf)
  else
    if b.win and api.nvim_win_is_valid(b.win) then api.nvim_win_close(b.win, true) end
    cfg.noautocmd = true
    b.win = api.nvim_open_win(b.buf, false, cfg)
    vim.wo[b.win].winblend = 0
    vim.wo[b.win].wrap = false
  end
  vim.w[b.win].rose_margin = rows.gap -- toasts keep clear of the space too
  vim.wo[b.win].winhighlight = 'Normal:NoteEdge,NormalFloat:NoteEdge'
end

local function draw()
  local shown = focused or target
  local notes = shown and chain(shown) or {}
  if #notes == 0 or require('rose.focus').running() then return hide() end

  local room = vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
  local maxw = math.max(12, math.min(MAXW, vim.o.columns - 6))
  local function row_width(row)
    local w = 0
    for _, piece in ipairs(row) do w = w + vim.fn.strdisplaywidth(piece[1]) end
    return w
  end

  local groups, total = {}, #notes - 1 -- one group of rows per note, closest first
  for i, note in ipairs(notes) do
    local own = {}
    wrap({ { name_of(note.path), { 'NoteTitle' } } }, maxw, 0, own)
    markdown(note.lines, maxw, own)
    -- A one-line note shares a row with its name.
    if #own == 2 and row_width(own[1]) + row_width(own[2]) + 3 <= maxw then
      own[1][#own[1] + 1] = { ' · ', {} }
      own = { vim.list_extend(own[1], own[2]) }
    end
    groups[i] = own
    total = total + #own
  end

  -- The closest note sits lowest, each folder above it higher up. When they don't all fit,
  -- the closest gets the room first. `false` is the see-through gap between two notes.
  local function stack(budget)
    local out = {}
    for i, own in ipairs(groups) do
      local gap = i > 1 and 1 or 0
      local take = math.min(#own, budget - gap)
      if take <= 0 then break end
      budget = budget - take - gap
      if gap == 1 then table.insert(out, 1, false) end
      for j = take, 1, -1 do table.insert(out, 1, own[j]) end
    end
    return out
  end

  local function hint(text) return { { vim.fn.strcharpart(text, 0, maxw), { 'NoteHint' } } } end
  long = total > CONDENSED
  local rows
  if minimized and not long then
    rows = { { { '● note', { 'NoteTitle' } } } }
  else
    local fit = math.max(2, room - 2) -- a row of space below, one above
    local limit = math.min(expanded and fit or CONDENSED, fit)
    if total > limit then
      rows = stack(limit - 1)
      local more = total - #rows
      rows[#rows + 1] = hint(expanded and ('… %d more · :note to read all'):format(more)
        or ('… %d more · Space n'):format(more))
    else
      rows = stack(total)
      if long then rows[#rows + 1] = hint('Space n to minimize') end
    end
  end

  -- A segment is one note, with its own width and window. The hint line is part of the lowest.
  local segments, open = {}, false
  for _, row in ipairs(rows) do
    if row == false then
      segments[#segments].gap, open = 1, false
    else
      if not open then segments[#segments + 1], open = { gap = 0 }, true end
      table.insert(segments[#segments], row)
    end
  end
  segments[#segments].gap = MARGIN -- the space above the status line

  local toast = require('rose.toast')
  local edge = vim.o.columns
  if toast.edge then
    local ok, e = pcall(toast.edge)
    edge = ok and e or edge
  end
  close_from(#segments + 1)
  local bottom = room
  for i = #segments, 1, -1 do
    local segment = segments[i]
    bottom = bottom - segment.gap - #segment
    show(i, segment, row_width, math.max(0, bottom), edge, #rows == 1)
  end
  toast.reflow() -- toasts stack above the bubbles
end

-- Work out which file or folder we're looking at. Floats (pickers, popups) and tool windows
-- keep whatever was showing.
local function retarget()
  local cur = api.nvim_get_current_win()
  if api.nvim_win_get_config(cur).relative == '' then
    local b = api.nvim_win_get_buf(cur)
    local name, kind = api.nvim_buf_get_name(b), vim.bo[b].buftype
    local new
    if vim.b[b].rose_note_for then new = vim.b[b].rose_note_for
    elseif kind == '' and name ~= '' and not name:match('^%a+://') then new = canonical(name)
    elseif kind == '' or not target then new = canonical(vim.fn.getcwd()) end
    if new and new ~= target then target, expanded, minimized = new, false, false end
  end
  draw()
end

local pending = false
local function schedule()
  if pending then return end
  pending = true
  vim.schedule(function() pending = false; retarget() end)
end

-- The explorer points the bubble at the item under its cursor; nil hands it back.
function M.focus(path)
  path = path and canonical(path) or nil
  if path ~= focused then focused, expanded, minimized = path, false, false end
  draw()
end

-- Long note: condensed ↔ expanded. Short one: shown ↔ minimized.
function M.toggle()
  if long then expanded = not expanded else minimized = not minimized end
  draw()
end

-- ── :note ───────────────────────────────────────────────────────────────────────────
local function edit(path)
  local file = note_file(path)
  vim.fn.mkdir(DIR, 'p')
  local shown = vim.fn.bufwinid(file)
  if shown ~= -1 then return api.nvim_set_current_win(shown) end
  vim.cmd('botright ' .. math.max(8, math.floor(vim.o.lines * 0.35)) .. 'split ' .. vim.fn.fnameescape(file))
  local b = api.nvim_get_current_buf()
  vim.b[b].rose_note_for = path
  vim.bo[b].buflisted, vim.bo[b].bufhidden = false, 'wipe'
  local label = vim.fn.fnamemodify(path, ':~'):gsub('%%', '%%%%')
  vim.wo[0][0].winbar = '%#NoteTitle# Note for ' .. label .. ' %#Comment# Markdown · :w saves · :q closes'
  schedule()
end

local function unquote(s)
  s = vim.trim(s)
  return s:match('^"(.*)"$') or s:match("^'(.*)'$") or s
end

local function command(o)
  local args, message, delete = o.args, nil, false
  local before, after = (' ' .. args):match('^(.-)%s%-m%s+(.*)$')
  if before then
    args, message = before, unquote(after):gsub('\\"', '"'):gsub('\\n', '\n')
  elseif args:match('%s%-m$') or args == '-m' then
    return vim.notify('Usage: :note <path> -m "message"', vim.log.levels.WARN)
  else
    local rest = (' ' .. args):match('^(.-)%s%-d%s*$')
    if rest then args, delete = rest, true end
  end

  local path = unquote(args):gsub('\\ ', ' ')
  if path == '' or path == '%' then
    path = vim.b.rose_note_for or (vim.bo.buftype == '' and api.nvim_buf_get_name(0)) or ''
    if path == '' then path = vim.fn.getcwd() end
  end
  path = canonical(path)
  local short = vim.fn.fnamemodify(path, ':~')
  local function say(text)
    require('rose.toast').show(text, { id = 'note', color = '#ff7a8c' })
  end

  if delete then
    local had = read(path) ~= nil
    local open = vim.fn.bufnr(note_file(path))
    if open ~= -1 then pcall(api.nvim_buf_delete, open, { force = true }) end
    vim.fn.delete(note_file(path))
    say((had and 'Note deleted: ' or 'No note for ') .. short)
  elseif message then
    if vim.trim(message) == '' then return vim.notify('That note is empty. :note <path> -d deletes one.', vim.log.levels.WARN) end
    local open = vim.fn.bufnr(note_file(path))
    if open ~= -1 and vim.bo[open].modified then
      return vim.notify('That note is open with unsaved changes: save or close it first.', vim.log.levels.WARN)
    end
    if not write(path, vim.split(message, '\n', { plain = true })) then
      return vim.notify('Could not save the note.', vim.log.levels.ERROR)
    end
    if open ~= -1 then vim.cmd('checktime ' .. open) end
    say('Note saved: ' .. short .. (uv.fs_stat(path) and '' or ' (nothing there yet)'))
  else
    return edit(path)
  end
  expanded, minimized = false, false
  retarget()
end

-- Not complete = 'file': that would make Vim expand # and % inside the message.
local function complete(lead, line)
  if line:match('%s%-m%s') then return {} end
  return vim.tbl_map(function(p) return (p:gsub(' ', '\\ ')) end, vim.fn.getcompletion(lead, 'file'))
end

function M.setup()
  set_highlights()
  api.nvim_create_user_command('Note', command,
    { nargs = '*', complete = complete, desc = 'Pin a Markdown note to a file or folder' })
  vim.cmd([[cnoreabbrev <expr> note getcmdtype() == ':' && getcmdline() ==# 'note' ? 'Note' : 'note']])
  vim.keymap.set('n', '<leader>n', M.toggle, { desc = 'Expand / minimize note' })

  local group = api.nvim_create_augroup('rose.notes', { clear = true })
  api.nvim_create_autocmd({ 'VimEnter', 'BufEnter', 'WinEnter', 'TabEnter', 'DirChanged', 'BufWritePost',
    'BufFilePost', 'VimResized' }, { group = group, callback = schedule })
  api.nvim_create_autocmd('BufWritePost', { group = group, callback = function(ev)
    if vim.b[ev.buf].rose_note_for then minimized = false end
  end })
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = set_highlights })
end

return M
