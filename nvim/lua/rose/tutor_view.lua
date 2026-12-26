-- Draws the tutor's transcript: chat bubbles (yours on the right, the tutor's on the left)
-- with the Markdown bits the model uses rendered: `inline code`, **bold**, *italic*, # headings,
-- "- " bullets and ``` fenced code blocks (syntax-highlighted with treesitter).
-- Pure layout: render(items, width, frame) → lines, marks; tutor.lua puts them in a buffer.
local M = {}

local CAP_L, CAP_R = '', '' -- rounded bubble ends (Nerd Font; Ghostty ships these)
local CARET = '▍'

function M.set_hl()
  local hl = function(n, spec) vim.api.nvim_set_hl(0, n, spec) end
  local you, bot, block = '#5c1220', '#262a31', '#15181d'
  hl('TutorYouBg', { fg = '#ffffff', bg = you })
  hl('TutorYouCap', { fg = you })
  hl('TutorYouCode', { fg = '#ffd7a8', bg = '#7d1b2e' })
  hl('TutorYouBold', { fg = '#ffffff', bg = you, bold = true })
  hl('TutorYouItalic', { fg = '#ffffff', bg = you, italic = true })
  hl('TutorBotBg', { fg = '#e8e8e8', bg = bot })
  hl('TutorBotCap', { fg = bot })
  hl('TutorBotCode', { fg = '#ffb86c', bg = '#363c46' })
  hl('TutorBotBold', { fg = '#ffffff', bg = bot, bold = true })
  hl('TutorBotItalic', { fg = '#e8e8e8', bg = bot, italic = true })
  hl('TutorBlock', { fg = '#d8d8d8', bg = block })
  hl('TutorCaret', { fg = '#ff1a3a', bg = bot })
  hl('TutorDot1', { fg = '#ffffff', bg = bot, bold = true })
  hl('TutorDot2', { fg = '#a0a6ae', bg = bot })
  hl('TutorDot3', { fg = '#4f5660', bg = bot })
  hl('TutorNote', { fg = '#8b949e', italic = true })
end

local width = vim.fn.strdisplaywidth

-- ------------------------------------------------------------------------- inline markdown
local function inline(s, you)
  local base = you and 'TutorYouBg' or 'TutorBotBg'
  local code = you and 'TutorYouCode' or 'TutorBotCode'
  local bold = you and 'TutorYouBold' or 'TutorBotBold'
  local italic = you and 'TutorYouItalic' or 'TutorBotItalic'
  local h = s:match('^%s*#+%s+(.*)$')
  if h then s, base = h, bold end
  s = s:gsub('^(%s*)[-*]%s+', '%1• ')
  local out, i = {}, 1
  while i <= #s do
    local a, b = s:find('`[^`]+`', i)
    local c, d = s:find('%*%*[^*]+%*%*', i)
    local e, f = s:find('%*[^*%s][^*]-%*', i) -- *italic* (not ** and not "a * b")
    local first = math.min(a or math.huge, c or math.huge, e or math.huge)
    if first == math.huge then out[#out + 1] = { s:sub(i), base } break end
    if first > i then out[#out + 1] = { s:sub(i, first - 1), base } end
    if first == a then
      out[#out + 1] = { s:sub(a + 1, b - 1), code }
      i = b + 1
    elseif first == c then
      out[#out + 1] = { s:sub(c + 2, d - 2), bold }
      i = d + 1
    else
      out[#out + 1] = { s:sub(e + 1, f - 1), italic }
      i = f + 1
    end
  end
  return out
end

-- Greedy word wrap of styled tokens into rows of at most maxw cells.
local function wrap(tokens, maxw)
  local rows, row, w = {}, {}, 0
  local function flush() rows[#rows + 1] = { pieces = row, w = w }; row, w = {}, 0 end
  local pending -- a space waiting to see if the next word fits on this line
  for _, t in ipairs(tokens) do
    for sp, word in t[1]:gmatch('(%s*)(%S*)') do
      if sp ~= '' then pending = { ' ', t[2] } end
      if word ~= '' then
        local ww = width(word)
        local need = ww + ((pending and w > 0) and 1 or 0)
        if w > 0 and w + need > maxw then flush(); pending = nil end
        if pending and w > 0 then row[#row + 1] = pending; w = w + 1 end
        pending = nil
        while ww > maxw do -- a word longer than the bubble: cut it
          local cut = vim.fn.strcharpart(word, 0, maxw - w)
          row[#row + 1] = { cut, t[2] }; w = w + width(cut)
          word = vim.fn.strcharpart(word, vim.fn.strchars(cut))
          ww = width(word)
          flush()
        end
        if word ~= '' then row[#row + 1] = { word, t[2] }; w = w + ww end
      end
    end
  end
  if #row > 0 or #rows == 0 then flush() end
  return rows
end

-- ------------------------------------------------------------------------- code blocks
local LANG = { ['c++'] = 'cpp', cc = 'cpp', cxx = 'cpp', hpp = 'cpp', h = 'cpp', [''] = 'cpp', sh = 'bash', py = 'python' }

local function code_rows(lines, lang, maxw, rows)
  lang = LANG[lang] or lang
  for i, l in ipairs(lines) do lines[i] = l:gsub('\t', '  ') end
  local src = table.concat(lines, '\n')
  local cap = {} -- cap[row][byte] = highlight group
  pcall(function()
    local parser = vim.treesitter.get_string_parser(src, lang)
    local q = vim.treesitter.query.get(lang, 'highlights')
    if not q then return end
    for id, node in q:iter_captures(parser:parse()[1]:root(), src) do
      local name = q.captures[id]
      if not name:find('^_') and name ~= 'spell' and name ~= 'nospell' then
        local sr, sc, er, ec = node:range()
        for r = sr, er do
          local line = lines[r + 1] or ''
          cap[r] = cap[r] or {}
          for c = (r == sr and sc or 0), (r == er and ec or #line) - 1 do cap[r][c] = '@' .. name .. '.' .. lang end
        end
      end
    end
  end)
  for r, line in ipairs(lines) do
    -- runs of bytes with the same highlight
    local runs, start = {}, 0
    local caps = cap[r - 1] or {}
    for c = 1, #line do
      if c == #line or caps[c] ~= caps[start] then
        runs[#runs + 1] = { line:sub(start + 1, c), caps[start] }
        start = c
      end
    end
    if #line == 0 then runs = {} end
    -- hard-wrap to the bubble (code isn't reflowed)
    local row, w = {}, 0
    for _, run in ipairs(runs) do
      local text = run[1]
      while text ~= '' do
        local room = maxw - w
        if room <= 0 then rows[#rows + 1] = { pieces = row, w = w, code = true }; row, w = {}, 0; room = maxw end
        local part = vim.fn.strcharpart(text, 0, room)
        row[#row + 1] = { part, run[2], code = true }
        w = w + width(part)
        text = vim.fn.strcharpart(text, vim.fn.strchars(part))
      end
    end
    rows[#rows + 1] = { pieces = row, w = w, code = true }
  end
end

local function layout(text, maxw, you)
  local rows, code, lang = {}, nil, nil
  for _, l in ipairs(vim.split(text, '\n', { plain = true })) do
    local fence = l:match('^%s*```%s*([%w+#_-]*)')
    if fence then
      if code then code_rows(code, lang, maxw, rows); code = nil
      else code, lang = {}, fence:lower() end
    elseif code then code[#code + 1] = l
    elseif vim.trim(l) == '' then
      if #rows > 0 then rows[#rows + 1] = { pieces = {}, w = 0 } end
    else
      vim.list_extend(rows, wrap(inline(vim.trim(l), you), maxw))
    end
  end
  if code then code_rows(code, lang, maxw, rows) end -- still streaming in
  while #rows > 1 and rows[#rows].w == 0 and not rows[#rows].code do rows[#rows] = nil end
  if #rows == 0 then rows[1] = { pieces = {}, w = 0 } end
  return rows
end

-- ------------------------------------------------------------------------- render
-- items: { role = 'user'|'assistant'|'note', text, live? }; typing: show the … bubble.
function M.render(items, avail, frame, typing)
  local lines, marks = {}, {}
  local function emit(pieces)
    local parts, col = {}, 0
    for _, p in ipairs(pieces) do
      if p[1] ~= '' then
        parts[#parts + 1] = p[1]
        if p.bg then marks[#marks + 1] = { #lines, col, col + #p[1], p.bg, 100 } end
        if p[2] then marks[#marks + 1] = { #lines, col, col + #p[1], p[2], p.bg and 110 or 100 } end
        col = col + #p[1]
      end
    end
    lines[#lines + 1] = table.concat(parts)
  end

  local function bubble(rows, you)
    local inner = 0
    for _, r in ipairs(rows) do inner = math.max(inner, r.w) end
    local bw = inner + 4
    local indent = you and math.max(0, avail - bw - 1) or 1
    local bg = you and 'TutorYouBg' or 'TutorBotBg'
    local cap = you and 'TutorYouCap' or 'TutorBotCap'
    for _, r in ipairs(rows) do
      local p = { { string.rep(' ', indent) }, { CAP_L, cap }, { ' ', bg } }
      for _, piece in ipairs(r.pieces) do
        p[#p + 1] = piece.code and { piece[1], piece[2], bg = 'TutorBlock' } or { piece[1], piece[2] or bg }
      end
      p[#p + 1] = { string.rep(' ', inner - r.w), r.code and 'TutorBlock' or bg }
      p[#p + 1] = { ' ', bg }
      p[#p + 1] = { CAP_R, cap }
      emit(p)
    end
  end

  local maxw = math.max(8, math.floor(avail * 0.82) - 4)
  for i, it in ipairs(items) do
    -- a blank line between messages; notes in a row stay together
    if i > 1 and not (it.role == 'note' and items[i - 1].role == 'note') then emit({}) end
    if it.role == 'note' then
      local toks = it.cmd and { { it.cmd, 'TutorCmd' }, { '  ' .. it.text, 'TutorNote' } } or { { it.text, 'TutorNote' } }
      for _, r in ipairs(wrap(toks, avail - 2)) do
        local p = { { ' ' } }
        vim.list_extend(p, r.pieces)
        emit(p)
      end
    else
      local you = it.role == 'user'
      local rows = layout(it.text, maxw, you)
      if it.live then
        local last = rows[#rows]
        last.pieces[#last.pieces + 1] = { CARET, 'TutorCaret' }
        last.w = last.w + 1
      end
      bubble(rows, you)
    end
  end
  if typing then
    if #items > 0 then emit({}) end
    -- three dots in a wave: the bright, big one walks left to right
    local p = {}
    for d = 0, 2 do
      local k = (frame - d) % 6
      local hl = k == 0 and 'TutorDot1' or (k == 1 or k == 5) and 'TutorDot2' or 'TutorDot3'
      p[#p + 1] = { k == 0 and '●' or '•', hl }
      if d < 2 then p[#p + 1] = { ' ', 'TutorBotBg' } end
    end
    bubble({ { pieces = p, w = 5 } }, false)
  end
  return lines, marks
end

return M
