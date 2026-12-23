-- :Quran (or :quran) — a Quran reader, laid out like quran.com: the Arabic (KFGQPC Hafs) with
-- Saheeh International underneath, all in red on black. :Quran 2 or :Quran 2:255 opens a place.
--
--   j / k         next / previous verse (counts work; j ends at the Allah ending, k on the
--                 header goes back into the previous surah)
--   h / l         previous / next surah (also [[ / ]])
--   <leader>ff    pick a surah        <leader>fg   search the text (English or Arabic)
--   <CR>          recite from the verse under the cursor (Mahmoud Khalil Al-Husary, as on quran.com)
--   <CR> (visual) recite just the selected verses
--   <Space>       pause / resume      <Esc> / s    stop reciting       q   close
--   b / B         bookmark this verse / pick a bookmark
--   y             copy the verse (Arabic, English, reference)
--   K             the translator's footnotes for this verse
--   w             word by word: each Arabic word with its transliteration and meaning
--   m             this verse in the mushaf: the printed book, page by page (alif/quran_mushaf.lua)
--   H             back to the home screen
-- :quran (or `nvim quran` from a shell) opens the home screen: continue where you left off, your
-- recent surahs, browse, search, bookmarks. :quran 2:255, :quran juz 30, :quran page 604 jump.
local shape = require("alif.quran_shape")
local img = require("alif.quran_img")

local M = {}
local DATA = vim.fn.stdpath("config") .. "/assets/quran/quran.json"
-- Mahmoud Khalil Al-Husary (Murattal), quran.com's recitation 6, from its audio mirror at 128 kbps
-- (quran.com itself streams the same recitation at 64 kbps).
local RECITER = "Mahmoud Khalil Al-Husary"
local AUDIO_URL = "https://mirrors.quranicaudio.com/everyayah/Husary_128kbps/%03d%03d.mp3"
local AUDIO_DIR = vim.fn.stdpath("cache") .. "/quran/Husary"
-- The same recitation as one recording per surah (64 kbps, without the basmala), from quran.com's
-- CDN. assets/quran/timings.json holds where each verse starts in it (ms), from quran.com's API.
local SURAH_URL = "https://download.quranicaudio.com/qdc/khalil_al_husary/murattal/%d.mp3"
local SURAH_DIR = vim.fn.stdpath("cache") .. "/quran/Husary-surah"
local TIMINGS = vim.fn.stdpath("config") .. "/assets/quran/timings.json"
-- Each surah's own basmala, which the recordings above leave out: the opening of the same
-- reciter's full-surah file on mp3quran.net. assets/quran/basmala.json says where in it (ms).
local BASMALA_URL = "https://server13.mp3quran.net/husr/%03d.mp3"
local BASMALA_BYTES = "0-399999" -- the first ~24 s, which holds any of the basmalas
local BASMALA_DIR = vim.fn.stdpath("cache") .. "/quran/Husary-basmala"
local BASMALAS = vim.fn.stdpath("config") .. "/assets/quran/basmala.json"
local ns = vim.api.nvim_create_namespace("quran")
local ns_cur = vim.api.nvim_create_namespace("quran_cursor")

local STORE = vim.env.QURAN_STORE or (vim.fn.stdpath("data") .. "/quran.json") -- last position, recent, bookmarks
local WORDS = vim.fn.stdpath("config") .. "/assets/quran/words.json"
local ns_bm = vim.api.nvim_create_namespace("quran_bookmarks")

local Q -- decoded data
local state = { buf = nil, chapter = 1, rows = {}, starts = {}, mode = "read" } -- mode: "home" or "read"
local Home = {} -- the home screen (filled in below)
local player = { proc = nil, queue = {}, stopped = true, playing = nil }
M._state = state
M._player = function() return player end

local function load()
  if Q then return Q end
  local f = assert(io.open(DATA, "r"))
  Q = vim.json.decode(f:read("*a"))
  f:close()
  return Q
end
M.data = load

-- ── Saved position + bookmarks ──────────────────────────────────────────────────
-- Several Neovims can have the reader open at once, so the file is never just overwritten: every
-- save first merges in what's on disk. The newest place wins, recent surahs and bookmarks are
-- combined, and a removed bookmark leaves a dated note in `removed` so another copy can't bring it
-- back (bookmarking it again later still works).
local store
local function read_disk()
  local f = io.open(STORE, "r")
  if not f then return {} end
  local ok, d = pcall(vim.json.decode, f:read("*a"))
  f:close()
  return ok and type(d) == "table" and d or {}
end

local function bkey(b) return b.chapter .. ":" .. b.verse end
local function merge(a, b) -- a: this Neovim's copy, b: the file's; ties go to a
  local out = {}
  local la, lb = a.last, b.last
  out.last = (la and lb) and (((lb.time or 0) > (la.time or 0)) and lb or la) or la or lb
  local newest = {}
  for _, list in ipairs({ a.recent or {}, b.recent or {} }) do
    for _, r in ipairs(list) do
      local cur = newest[r.chapter]
      if not cur or (r.time or 0) > (cur.time or 0) then newest[r.chapter] = r end
    end
  end
  out.recent = vim.tbl_values(newest)
  table.sort(out.recent, function(x, y) return (x.time or 0) > (y.time or 0) end)
  while #out.recent > 6 do table.remove(out.recent) end
  out.removed = {}
  local month = 86400 * 180 -- forget removal notes after six months
  for _, m in ipairs({ a.removed or {}, b.removed or {} }) do
    for k, t in pairs(m) do
      if os.time() - t < month and (out.removed[k] or 0) < t then out.removed[k] = t end
    end
  end
  local marks = {}
  for _, list in ipairs({ a.bookmarks or {}, b.bookmarks or {} }) do
    for _, bm in ipairs(list) do
      local k = bkey(bm)
      if (out.removed[k] or -1) < (bm.time or 0) and (not marks[k] or (bm.time or 0) > (marks[k].time or 0)) then marks[k] = bm end
    end
  end
  out.bookmarks = vim.tbl_values(marks)
  table.sort(out.bookmarks, function(x, y) return (x.time or 0) > (y.time or 0) end)
  return out
end

local function get_store()
  if store then return store end
  store = merge(read_disk(), {})
  return store
end
-- pick up what other Neovims have saved since
local function sync_store()
  store = merge(get_store(), read_disk())
  return store
end
local function save_store()
  sync_store()
  local tmp = STORE .. ".tmp" .. vim.fn.getpid()
  local f = io.open(tmp, "w")
  if not f then return end
  f:write(vim.json.encode(store))
  f:close()
  vim.uv.fs_rename(tmp, STORE) -- all at once, so a reader never sees half a file
end

local words
local function load_words()
  if not words then
    local f = assert(io.open(WORDS, "r"))
    words = vim.json.decode(f:read("*a"))
    f:close()
  end
  return words
end

-- One step off pure black: kitty makes cells in its own background colour (black) translucent.
local BLACK = "#000001"
local function set_hl()
  local hl = function(n, o) vim.api.nvim_set_hl(0, n, o) end
  hl("QuranEnglish", { fg = "#ff4d4d" })
  hl("QuranArabic", { fg = "#ff4d4d" })
  hl("QuranNum", { fg = "#7a3a3a" })
  hl("QuranAyah", { fg = "#c9a45c" })
  hl("QuranSep", { fg = "#3a2a2a" })
  hl("QuranTitle", { fg = "#ff4d4d", bold = true })
  hl("QuranTitleAr", { fg = "#ff4d4d" })
  hl("QuranMeta", { fg = "#8b6b6b", italic = true })
  hl("QuranBasmala", { fg = "#ff4d4d" })
  hl("QuranNormal", { fg = "#ff4d4d", bg = BLACK })
  hl("QuranCurrent", { bg = "#140708" })
  hl("QuranPlaying", { bg = "#3a1418" })
  hl("QuranHiddenCursor", { blend = 100, nocombine = true }) -- blend 100 = Neovim hides the cursor
  hl("QuranBookmark", { fg = "#ff4d4d", bg = BLACK })
  hl("QuranFloat", { fg = "#ff4d4d", bg = BLACK })
  hl("QuranFloatBorder", { fg = "#5a2a2a", bg = BLACK })
  hl("QuranFloatTitle", { fg = "#ff4d4d", bg = BLACK, bold = true })
end
M.set_hl = set_hl

local function arabic_digits(n)
  return (tostring(n):gsub("%d", function(d) return vim.fn.nr2char(0x0660 + tonumber(d)) end))
end

local function dw(s) return vim.fn.strdisplaywidth(s) end

local function wrap_en(s, width)
  local lines, cur = {}, ""
  for word in s:gmatch("%S+") do
    if cur ~= "" and dw(cur) + 1 + dw(word) > width then
      lines[#lines + 1] = cur
      cur = word
    else
      cur = cur == "" and word or (cur .. " " .. word)
    end
  end
  if cur ~= "" then lines[#lines + 1] = cur end
  return lines
end

-- A line built from pieces, remembering where each highlighted piece sits.
local function Line()
  local l = { parts = {}, len = 0, hls = {} }
  function l:add(text, group)
    if group and text ~= "" then self.hls[#self.hls + 1] = { group, self.len, self.len + #text } end
    self.parts[#self.parts + 1] = text
    self.len = self.len + #text
    return self
  end
  function l:pad(n) return self:add(string.rep(" ", math.max(0, n))) end
  function l:str() return table.concat(self.parts) end
  return l
end

local function centered(width, text, group)
  return Line():pad(math.floor((width - dw(text)) / 2)):add(text, group)
end

local function render_text()
  local buf = state.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then return end
  local win = vim.fn.bufwinid(buf)
  local W = win ~= -1 and vim.api.nvim_win_get_width(win) or vim.o.columns
  local q = load()
  local ch = q.chapters[state.chapter]
  local verses = q.verses[state.chapter]

  local margin, numw, gap = 3, 5, 5
  local avail = W - margin * 2 - numw - gap
  local en_w = math.floor(avail * 0.46)
  local ar_w = avail - en_w

  local lines = {}
  local function push(l) lines[#lines + 1] = l end

  -- Header
  push(Line())
  push(centered(W, ("%d · %s · %s"):format(ch.n, ch.name, ch.en), "QuranTitle"))
  push(centered(W, shape.visual("سورة " .. ch.ar), "QuranTitleAr"))
  push(centered(W, ("%s · %d verses"):format(ch.place == "makkah" and "Meccan" or "Medinan", ch.count), "QuranMeta"))
  push(Line())
  if ch.bism and ch.n ~= 1 then
    push(centered(W, shape.visual("بِسْمِ ٱللَّهِ ٱلرَّحْمَـٰنِ ٱلرَّحِيمِ"), "QuranBasmala"))
    push(Line())
  end
  push(centered(W, string.rep("─", math.min(W - 2 * margin, 60)), "QuranSep"))
  push(Line())

  state.rows, state.starts = {}, {}
  for v, verse in ipairs(verses) do
    local en = wrap_en(verse.en, en_w)
    local ar = shape.wrap(verse.ar, ar_w - 6)
    local marker = "﴾" .. arabic_digits(v) .. "﴿"
    local n = math.max(#en, #ar)
    state.starts[v] = #lines + 1
    for r = 1, n do
      local l = Line():pad(margin)
      local num = r == 1 and tostring(v) or ""
      l:add(num, "QuranNum"):pad(numw - #num)
      local e = en[r] or ""
      l:add(e, "QuranEnglish"):pad(en_w - dw(e))
      l:pad(math.floor(gap / 2)):add("│", "QuranSep"):pad(gap - math.floor(gap / 2) - 1)
      local a = ar[r] and shape.visual(ar[r]) or ""
      if r == #ar then
        -- the verse number closes the verse, at its left end
        local w = dw(a) + 1 + dw(marker)
        l:pad(ar_w - w):add(marker, "QuranAyah"):add(" "):add(a, "QuranArabic")
      else
        l:pad(ar_w - dw(a)):add(a, "QuranArabic")
      end
      push(l)
      state.rows[#lines] = v
    end
    push(Line())
  end

  vim.bo[buf].modifiable = true
  local text = {}
  for i, l in ipairs(lines) do text[i] = l:str():gsub("%s+$", "") end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for i, l in ipairs(lines) do
    local max = #text[i]
    for _, h in ipairs(l.hls) do
      if h[2] < max then
        vim.api.nvim_buf_set_extmark(buf, ns, i - 1, h[2], { end_col = math.min(h[3], max), hl_group = h[1] })
      end
    end
  end
  vim.api.nvim_buf_set_name(buf, ("quran://%d %s"):format(ch.n, ch.name))
end

-- ── Typeset images (Ghostty / kitty) ──────────────────────────────────────────
local IMG_BASE = 0x510000 -- image numbers: IMG_BASE + chapter * 1000 + verse (verse 0 = header)
local ns_img = vim.api.nvim_create_namespace("quran_img")
state.images = {} -- { row = first buffer row, id, path, cols, rows }

local function layout(W, cw, ch, H)
  if not cw then cw, ch = img.cell() end
  local margin = 4
  local cols = W - margin * 2
  return { cw = cw, ch = ch, margin = margin, cols = cols, W = W, H = H,
    px = math.floor(cols * cw), full_px = math.floor((W - 2) * cw) }
end

-- quran.com's Arabic: the King Fahd Complex's page fonts (QCF V2), one per page of the printed
-- Madinah mushaf, where every word is a single glyph drawn from that page's calligraphy. Each
-- verse in quran.json carries its glyph codes (`g`, words separated by spaces) and page (`gp`).
-- The fonts (~40–120 KB each) are fetched the first time a surah on their page is opened.
-- Linux takes the uncompressed files: its text shaper (HarfBuzz) can't read WOFF2.
local PAGE_FONT_TYPE = vim.fn.has("mac") == 1 and "woff2" or "ttf"
local PAGE_FONT_URL = "https://verses.quran.foundation/fonts/quran/hafs/v2/" .. PAGE_FONT_TYPE .. "/p%d." .. PAGE_FONT_TYPE
local PAGE_FONT_DIR = vim.fn.stdpath("cache") .. "/quran/qcf2"
local function page_font(p) return ("%s/p%d.%s"):format(PAGE_FONT_DIR, p, PAGE_FONT_TYPE) end
-- After a surah's last verse the page scrolls on by one window's height, to the word Allah alone
-- in the middle of it: ٱللَّهُ as it opens 2:255 (page 42), in the same calligraphy as the verses.
local END_PAGE = 42
local function end_glyph() return vim.split(load().verses[2][255].g, " ")[1] end
local function end_path(dir, L) return ("%s/end_%d.png"):format(dir, L.H) end

local font_waiters = {}
-- cb(true) once every page font surah c needs is on disk; cb(false) if any couldn't be fetched.
local function with_page_fonts(c, cb)
  local need, seen = {}, {}
  if not vim.uv.fs_stat(page_font(END_PAGE)) then seen[END_PAGE] = true; need[1] = END_PAGE end
  for _, verse in ipairs(load().verses[c]) do
    local p = verse.gp
    if p and not seen[p] and not vim.uv.fs_stat(page_font(p)) then seen[p] = true; need[#need + 1] = p end
  end
  if #need == 0 then return cb(true) end
  if font_waiters[c] then table.insert(font_waiters[c], cb); return end
  font_waiters[c] = { cb }
  vim.fn.mkdir(PAGE_FONT_DIR, "p")
  local cmd = { "curl", "-sfL", "--retry", "2", "--parallel", "--parallel-max", "8" }
  for _, p in ipairs(need) do vim.list_extend(cmd, { "-o", page_font(p) .. ".part", PAGE_FONT_URL:format(p) }) end
  vim.system(cmd, {}, function()
    local ok = true
    for _, p in ipairs(need) do
      local st = vim.uv.fs_stat(page_font(p) .. ".part")
      if st and st.size > 1000 then vim.uv.fs_rename(page_font(p) .. ".part", page_font(p))
      else ok = false; os.remove(page_font(p) .. ".part") end
    end
    vim.schedule(function()
      local cbs = font_waiters[c]
      font_waiters[c] = nil
      for _, f in ipairs(cbs) do f(ok) end
    end)
  end)
end

-- Typeset surah c, then cb(rows, dir). Without its page fonts (offline the first time) it falls
-- back to the KFGQPC Hafs font, in a separate folder so those images aren't kept once the
-- fonts arrive.
local jobs_for
local function typeset_chapter(c, L, cb)
  with_page_fonts(c, function(ok)
    local dir = img.dir(L.px, L.ch) .. (ok and "" or "-hafs")
    img.typeset(dir, jobs_for(c, L, dir, ok), function(rows) cb(rows, dir) end)
  end)
end

-- The layout follows quran.com: verse key, the Arabic (KFGQPC Hafs, the Madinah mushaf's font,
-- whose verse numbers come out inside the round ornament), then the translation underneath,
-- then a hairline divider. Everything in the reader's red.
function jobs_for(c, L, dir, glyphs)
  local st, q = img.style, load()
  local ch = q.chapters[c]
  local ens, ars = L.ch * st.en_scale, L.ch * st.ar_scale
  local jobs = {}
  -- Header: the surah's name in large Arabic, its English name, and the basmala.
  local T, E = L.ch * 2.4, L.ch * 1.1
  local blocks = {
    { text = "سُورَةُ " .. ch.ar, font = st.ar_font, size = T, x = 0, width = L.full_px, color = st.color,
      rtl = true, align = "center" },
    { text = ("%s  ·  %s"):format(ch.name, ch.en), font = st.en_bold or st.en_font, size = E, x = 0, width = L.full_px,
      color = st.color, align = "center", after = 0, gap = L.ch * 0.2 },
    { text = ("Surah %d  ·  %s  ·  %d verses"):format(ch.n, ch.place == "makkah" and "Meccan" or "Medinan", ch.count),
      font = st.en_font, size = E * 0.72, x = 0, width = L.full_px, color = st.dim, align = "center",
      after = 1, gap = L.ch * 0.15 },
  }
  if ch.n ~= 9 and ch.n ~= 1 then
    -- U+FDFD: the whole basmala as one calligraphic glyph (Damascus draws it as a single sweep).
    -- Not on At-Tawbah, which has none, nor Al-Fatihah, whose verse 1 is the basmala itself.
    blocks[#blocks + 1] = { text = "\u{FDFD}", font = st.bism_font, size = ars * 2.3,
      x = 0, width = L.full_px, color = st.color, rtl = true, align = "center", after = 2, gap = L.ch * 1.5 }
  end
  jobs[1] = { out = ("%s/%03d_000.png"):format(dir, c), width = L.full_px, cellH = L.ch,
    padTop = L.ch * 0.6, padBottom = L.ch * 0.4, blocks = blocks }
  for v, verse in ipairs(q.verses[c]) do
    jobs[#jobs + 1] = {
      out = ("%s/%03d_%03d.png"):format(dir, c, v), width = L.px, cellH = L.ch,
      padTop = L.ch * 0.5, padBottom = L.ch * 0.9, hrule = 0.16, ruleColor = st.color,
      blocks = {
        { text = ("%d:%d   ·   Juz %d   ·   Page %d"):format(c, v, verse.juz or 0, verse.page or 0),
          font = st.en_font, size = L.ch * 0.9, x = 0, width = L.px, color = st.dim },
        glyphs and verse.g and {
          text = verse.g, font = ("QCF2%03d"):format(verse.gp), fontFile = page_font(verse.gp),
          -- the page glyphs' ink reaches past their advance widths, so keep them off the edges
          size = ars * st.glyph_scale, x = math.floor(L.px * 0.025), width = math.floor(L.px * 0.95), color = st.color,
          rtl = true, align = "right", lineHeight = st.glyph_line, after = 0, gap = L.ch * 0.1 }
        or { text = verse.hafs or verse.ar, font = st.ar_font, size = ars, x = 0, width = L.px, color = st.color,
          rtl = true, align = "right", lineHeight = 1.05, after = 0, gap = L.ch * 0.1 },
        { text = verse.enm or verse.en, font = st.en_font, size = ens, x = 0, width = math.floor(L.px * 0.9),
          color = st.color, supColor = st.dim, lineHeight = 1.3, after = 1, gap = L.ch * 0.55 },
      },
    }
  end
  if L.H then
    local fit = { out = end_path(dir, L), width = L.full_px, cellH = L.ch, minRows = L.H, vcenter = true }
    fit.blocks = { glyphs
      and { text = end_glyph(), font = ("QCF2%03d"):format(END_PAGE), fontFile = page_font(END_PAGE),
        size = ars * st.glyph_scale, x = 0, width = L.full_px, color = st.color, rtl = true, align = "center" }
      or { text = "ٱللَّهُ", font = st.ar_font, size = ars, x = 0, width = L.full_px, color = st.color,
        rtl = true, align = "center" } }
    jobs[#jobs + 1] = fit
  end
  return jobs
end

-- Typeset chapter `c` for a W-column window with the given cell size, without drawing it:
-- cb({ { path, col, row, cols, rows }, ... }, total_rows). Used for previews made off-screen.
function M.preview(c, W, cw, ch, cb, H)
  local L = layout(W, cw, ch, H)
  typeset_chapter(c, L, function(rows, dir)
    if not rows then return cb(nil) end
    local out, row = {}, 0
    local h = rows[("%s/%03d_000.png"):format(dir, c)]
    out[1] = { ("%s/%03d_000.png"):format(dir, c), 1, row, L.W - 2, h }
    row = row + h + 1
    for v = 1, #load().verses[c] do
      local p = ("%s/%03d_%03d.png"):format(dir, c, v)
      out[#out + 1] = { p, L.margin, row, L.cols, rows[p] }
      row = row + rows[p] + 1
    end
    local ep = L.H and end_path(dir, L)
    if ep and rows[ep] then
      out[#out + 1] = { ep, 1, row, L.W - 2, rows[ep] }
      row = row + rows[ep]
    end
    cb(out, row)
  end)
end

local function ui_ready()
  return vim.v.vim_did_enter == 1 and #vim.api.nvim_list_uis() > 0
end

local function show_visible()
  local win = vim.fn.bufwinid(state.buf or -1)
  if win == -1 then return end
  -- Images sent before the UI has switched the terminal to its alternate screen land on the
  -- other screen and never show, so at startup wait for the UI (see the UIEnter autocmd).
  if not ui_ready() then return end
  if state.loading and state.loading.frames then
    for _, f in ipairs(state.loading.frames) do img.show(f.id, f.path, f.cols, f.rows) end
    return
  end
  if not state.image_mode then return end
  local top, bot = vim.fn.line("w0", win), vim.fn.line("w$", win)
  local h = bot - top + 1
  for _, im in ipairs(state.images) do
    if im.row + im.rows >= top - h and im.row <= bot + h then img.show(im.id, im.path, im.cols, im.rows) end
  end
end

local function render_images(c, L, dir, rows)
  local buf = state.buf
  local q = load()
  local lines, overlays = {}, {}
  state.rows, state.starts, state.images = {}, {}, {}
  local function add_image(id, path, col, cols, nrows, first_line)
    local first = #lines + 1
    for r = 1, nrows do
      lines[#lines + 1] = r == 1 and first_line or ""
      overlays[#overlays + 1] = { #lines, col, img.row(r, cols), img.hl(id) }
    end
    state.images[#state.images + 1] = { row = first, id = id, path = path, cols = cols, rows = nrows }
    return first
  end
  local hpath = ("%s/%03d_000.png"):format(dir, c)
  add_image(IMG_BASE + c * 1000, hpath, 1, L.W - 2, rows[hpath] or 1, "")
  lines[#lines + 1] = ""
  for v = 1, #q.verses[c] do
    local path = ("%s/%03d_%03d.png"):format(dir, c, v)
    local n = rows[path] or 1
    local first = add_image(IMG_BASE + c * 1000 + v, path, L.margin, L.cols, n, "")
    state.starts[v] = first
    for r = first, first + n - 1 do state.rows[r] = v end
    lines[#lines + 1] = ""
  end
  state.end_first = nil
  local ep = L.H and end_path(dir, L)
  if ep and rows[ep] then
    state.end_first = add_image(IMG_BASE + c * 1000 + 999, ep, 1, L.W - 2, rows[ep], "")
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(buf, ns_img, 0, -1)
  for _, o in ipairs(overlays) do
    vim.api.nvim_buf_set_extmark(buf, ns_img, o[1] - 1, 0, {
      virt_text = { { o[3], o[4] } }, virt_text_win_col = o[2], hl_mode = "combine",
    })
  end
  vim.api.nvim_buf_set_name(buf, ("quran://%d %s"):format(c, q.chapters[c].name))
  state.image_mode = true
  state.L, state.dir, state.glowing = L, dir, {}
  img.forget() -- a full redraw may have cleared the terminal's copies
  show_visible()
end

-- ── Loading screen ───────────────────────────────────────────────────────────────
-- While a surah is being typeset: the basmala (U+FDFD) written out stroke by stroke, the way a
-- calligrapher would, then held, then written again. The frames are made once by
-- native/basmala_write.swift into assets/quran/loading/. Every frame is its own image; the
-- animation only changes which image id one highlight group names, so the placeholder cells stay
-- put and nothing is re-sent while it plays.
local LOAD_DIR = vim.fn.stdpath("config") .. "/assets/quran/loading"
local LOAD_ID = IMG_BASE - 2000 -- frame ids: LOAD_ID + 1 … LOAD_ID + frames
local LOAD_W, LOAD_H = 1481, 303 -- frame size in px
local HOLD_STEPS, FRAME_MS = 16, 55

local function stop_loading()
  local ld = state.loading
  if not ld then return end
  state.loading = nil
  if ld.timer then ld.timer:stop(); ld.timer:close() end
end

M.stop_loading = stop_loading

local function show_loading(c) -- c: surah number, or the buffer's name
  local buf = state.buf
  local win = vim.fn.bufwinid(buf)
  if win == -1 then return end
  stop_loading()
  local ld = {}
  state.loading = ld
  state.image_mode = false
  state.rows, state.starts, state.images = {}, {}, {}
  local W, H = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  local blank = {}
  for i = 1, H do blank[i] = "" end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, blank)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  for _, n in ipairs({ ns, ns_img, ns_cur, ns_bm }) do vim.api.nvim_buf_clear_namespace(buf, n, 0, -1) end
  vim.api.nvim_buf_set_name(buf, type(c) == "number" and ("quran://%d %s"):format(c, load().chapters[c].name) or c)
  vim.api.nvim_win_set_cursor(win, { 1, 0 })

  local paths = vim.fn.glob(LOAD_DIR .. "/write_*.png", false, true)
  table.sort(paths)
  if #paths == 0 then return end
  local cw, ch = img.cell()
  local cols = math.floor(W * 0.5)
  local rows = math.max(1, math.floor(cols * cw * LOAD_H / LOAD_W / ch + 0.5))
  ld.frames = {}
  for i, p in ipairs(paths) do ld.frames[i] = { id = LOAD_ID + i, path = p, cols = cols, rows = rows } end
  local top = math.max(0, math.floor((H - rows) / 2) - 1)
  local col = math.floor((W - cols) / 2)
  vim.api.nvim_set_hl(0, "QuranLoading", { fg = LOAD_ID + 1, sp = 1, nocombine = true })
  for k = 1, rows do
    vim.api.nvim_buf_set_extmark(buf, ns_img, top + k - 1, 0, {
      virt_text = { { img.row(k, cols), "QuranLoading" } }, virt_text_win_col = col, hl_mode = "combine" })
  end
  for _, f in ipairs(ld.frames) do img.forget(f.id) end
  show_visible()
  -- write it out, hold it a moment, then write it again
  local step, n = 0, #ld.frames
  ld.timer = vim.uv.new_timer()
  ld.timer:start(FRAME_MS, FRAME_MS, vim.schedule_wrap(function()
    if state.loading ~= ld then return end
    step = (step + 1) % (n + HOLD_STEPS)
    vim.api.nvim_set_hl(0, "QuranLoading", { fg = LOAD_ID + math.min(step + 1, n), sp = 1, nocombine = true })
  end))
end

-- Draw the chapter with its typeset images. The screen keeps what it shows until they're ready;
-- if that takes a while (a surah's first opening) the loading screen plays meanwhile. Plain text
-- is only for terminals without image support, or if typesetting fails.
local LOADING_AFTER_MS = 120
local function render(cb)
  local buf = state.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then return end
  local c = state.chapter
  local function text()
    stop_loading()
    state.pending = nil
    state.image_mode = false
    vim.api.nvim_buf_clear_namespace(buf, ns_img, 0, -1)
    render_text()
    if cb then cb() end
  end
  if not img.supported() then return text() end
  local win = vim.fn.bufwinid(buf)
  local L = layout(win ~= -1 and vim.api.nvim_win_get_width(win) or vim.o.columns, nil, nil,
    win ~= -1 and vim.api.nvim_win_get_height(win) or (vim.o.lines - 2))
  local token = {}
  state.token = token
  local done = false
  -- Quick typesetting (the usual case) goes straight to the page; anything slower gets the
  -- loading screen, and opening the reader gets it at once instead of an empty window.
  local fresh = vim.api.nvim_buf_line_count(buf) <= 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
  vim.defer_fn(function()
    if not done and state.token == token and vim.api.nvim_buf_is_valid(buf) then show_loading(c) end
  end, fresh and 0 or LOADING_AFTER_MS)
  typeset_chapter(c, L, function(rows, dir)
    if state.token ~= token or state.chapter ~= c or not vim.api.nvim_buf_is_valid(buf) then return end
    if not rows then -- typesetting failed: stay readable in text
      if not done then done = true; text() end
      return
    end
    done = true
    state.pending = nil
    stop_loading()
    render_images(c, L, dir, rows)
    -- typeset the neighbouring surahs in the background so ]] / [[ / reading on is instant
    for _, n in ipairs({ c + 1, c - 1 }) do
      if n >= 1 and n <= 114 then typeset_chapter(n, L, function() end) end
    end
    if cb then cb() end
    -- The uploads above went out while Neovim was redrawing the whole screen for the new surah;
    -- send what's on screen once more after that redraw so no verse is left blank.
    vim.defer_fn(function()
      if state.token == token and state.image_mode then img.forget(); show_visible() end
    end, 80)
  end)
end

-- first line after verse v: the next verse, or after the last one the closing Allah (or the end)
local function next_start(v)
  return state.starts[v + 1] or state.end_first or (vim.api.nvim_buf_line_count(state.buf) + 1)
end

local function verse_at(row)
  -- blank rows between verses belong to the verse above
  for r = row, 1, -1 do
    if state.rows[r] then return state.rows[r] end
  end
  return 1
end

local function highlight_block(group, v, id)
  local buf = state.buf
  if not v or not state.starts[v] then return end
  local s = state.starts[v]
  local e = next_start(v) - 2
  return vim.api.nvim_buf_set_extmark(buf, ns_cur, s - 1, 0, {
    id = id, end_row = e, end_col = 0, hl_group = group, hl_eol = true, priority = group == "QuranPlaying" and 20 or 10,
  })
end

-- a red bar in the left margin beside bookmarked verses
local function draw_bookmarks()
  local buf = state.buf
  vim.api.nvim_buf_clear_namespace(buf, ns_bm, 0, -1)
  for _, b in ipairs(get_store().bookmarks) do
    local s = b.chapter == state.chapter and state.starts[b.verse]
    if s then
      local e = next_start(b.verse) - 2
      for r = s, math.max(s, e) do
        vim.api.nvim_buf_set_extmark(buf, ns_bm, r - 1, 0, {
          virt_text = { { "▌", "QuranBookmark" } }, virt_text_win_col = 1, priority = 200 })
      end
    end
  end
end

local save_timer
local function remember(v)
  local st = get_store()
  if st.last and st.last.chapter == state.chapter and st.last.verse == v then return end
  st.last = { chapter = state.chapter, verse = v, time = os.time() }
  -- recent surahs, newest first, one entry each
  st.recent = vim.tbl_filter(function(r) return r.chapter ~= state.chapter end, st.recent or {})
  table.insert(st.recent, 1, { chapter = state.chapter, verse = v, time = os.time() })
  while #st.recent > 6 do table.remove(st.recent) end
  save_timer = save_timer or vim.uv.new_timer()
  save_timer:stop()
  save_timer:start(800, 0, vim.schedule_wrap(save_store))
end

local cursor_mark, playing_mark
-- the Allah ending below the last verse
local function on_ending(line) return state.end_first ~= nil and line >= state.end_first end

-- show the ending on its own, filling the window (k from there goes back to the last verse)
local function show_ending(win)
  if not state.end_first then return end
  vim.wo[win].scrolloff = 0
  vim.api.nvim_win_call(win, function()
    vim.fn.winrestview({ topline = state.end_first, lnum = state.end_first, col = 0 })
  end)
end

-- The recited verse glows: a copy of its image with a soft halo behind the Arabic, in the
-- glyphs' own shape (typeset on demand, then cached), shown in place of the plain one.
-- k = 0 is the header (its basmala), k = v is verse v.
local glow_pending = {}
local function glow_path(k)
  return ("%s/%03d_%03d_glow.png"):format(state.dir, state.chapter, k)
end
local function glow_job(c, k)
  local L, st = state.L, img.style
  local job = vim.deepcopy(jobs_for(c, L, state.dir, not state.dir:match("%-hafs$"))[k + 1])
  -- the Arabic: verse blocks are key, Arabic, English; the header's basmala is its last block
  local b = job.blocks[k == 0 and #job.blocks or 2]
  if k == 0 and (c == 9 or c == 1) then return nil end -- no basmala in these headers
  b.glow, b.glowAlpha = L.ch * st.glow, st.glow_alpha
  job.out = glow_path(k)
  return job
end
-- typeset verse k's glowing copy ahead of time (cb(true) once it exists)
local glow_waiters = {}
local function prepare_glow(c, k, cb)
  cb = cb or function() end
  if not (state.dir and state.L) or c ~= state.chapter then return cb(false) end
  local out, dir = glow_path(k), state.dir
  if vim.uv.fs_stat(out) then return cb(true) end
  if glow_pending[out] then table.insert(glow_waiters[out], cb); return end
  local job = glow_job(c, k)
  if not job then return cb(false) end
  glow_pending[out], glow_waiters[out] = true, { cb }
  img.typeset(dir, { job }, function()
    local ws = glow_waiters[out] or {}
    glow_pending[out], glow_waiters[out] = nil, nil
    local ok = vim.uv.fs_stat(out) ~= nil
    for _, f in ipairs(ws) do f(ok) end
  end)
end

local function want_glow()
  local pl, w = player.playing, {}
  if not (pl and state.image_mode and pl.chapter == state.chapter and state.dir) or state.pending then return w end
  if pl.basmala then w[0] = true else w[pl.verse] = true end
  return w
end
local function apply_glow()
  if not (state.image_mode and state.images and state.dir) then return end
  local c, w = state.chapter, want_glow()
  state.glowing = state.glowing or {}
  for k, im in pairs(state.glowing) do -- back to plain
    if not w[k] then
      state.glowing[k] = nil
      im.path = im.plain
      if ui_ready() then img.show(im.id, im.path, im.cols, im.rows) end
    end
  end
  for k in pairs(w) do
    local im = state.images[k + 1]
    if im and not state.glowing[k] then
      local out, dir = glow_path(k), state.dir
      local function swap()
        -- still wanted, and still the same surah on screen?
        if state.dir ~= dir or state.chapter ~= c or not want_glow()[k] or state.glowing[k] then return end
        im.plain = im.plain or im.path
        im.path = out
        state.glowing[k] = im
        if ui_ready() then img.show(im.id, im.path, im.cols, im.rows) end
      end
      prepare_glow(c, k, function(ok) if ok then swap() end end)
    end
  end
end

local function refresh_marks()
  if not (state.buf and vim.api.nvim_buf_is_valid(state.buf)) then return end
  if state.loading or state.mode == "home" then return show_visible() end -- nothing to mark there
  show_visible()
  draw_bookmarks()
  vim.api.nvim_buf_clear_namespace(state.buf, ns_cur, 0, -1)
  local win = vim.fn.bufwinid(state.buf)
  if win ~= -1 then
    local line = vim.api.nvim_win_get_cursor(win)[1]
    if line >= (state.starts[1] or 1) and not on_ending(line) then
      local v = verse_at(line)
      -- while reciting (or paused) the recited verse is marked by its glow alone
      if not player.session then cursor_mark = highlight_block("QuranCurrent", v) end
      remember(v)
    end
  end
  local pl = player.playing
  apply_glow()
  if pl and pl.chapter == state.chapter and not state.image_mode then -- text mode: a highlight instead
    if pl.basmala then
      local e = (state.starts[1] or 2) - 2
      if e >= 0 then
        playing_mark = vim.api.nvim_buf_set_extmark(state.buf, ns_cur, 0, 0,
          { end_row = e, end_col = 0, hl_group = "QuranPlaying", hl_eol = true, priority = 20 })
      end
    else
      playing_mark = highlight_block("QuranPlaying", pl.verse)
    end
  end
end

-- Put the cursor on verse v (0 = the surah header) and scroll so the verse sits in the
-- middle of the window. A verse taller than the window starts at the top; near the ends
-- of the surah the view is clamped so the window never shows blank space past the end.
local function center_verse(win, v)
  if win == -1 or not vim.api.nvim_win_is_valid(win) then return end
  local s = v == 0 and 1 or state.starts[v]
  if not s then return end
  vim.wo[win].scrolloff = 0 -- the centring is done here; scrolloff would push tall verses down
  vim.api.nvim_win_set_cursor(win, { s, 0 })
  vim.api.nvim_win_call(win, function()
    local n = vim.api.nvim_buf_line_count(0)
    local e = v == 0 and (state.starts[1] or 1) - 1 or next_start(v) - 1
    local h = vim.api.nvim_win_get_height(0)
    local top
    if e - s + 1 >= h then top = s
    else top = s - math.floor((h - (e - s + 1)) / 2) end
    top = math.max(1, math.min(top, n - h + 1))
    vim.fn.winrestview({ topline = top, lnum = s, col = 0 })
  end)
end

local function goto_verse(v)
  local win = vim.fn.bufwinid(state.buf)
  if win == -1 or not state.starts[v] then return end
  center_verse(win, v)
end

local function show_chapter(n, v, after)
  state.chapter = math.max(1, math.min(114, n))
  state.pending = true -- the buffer still shows the old surah until this one is drawn
  state.mode = "read"
  render(function()
    center_verse(vim.fn.bufwinid(state.buf), v or 0)
    refresh_marks()
    if after then after() end
  end)
end

-- ── Audio ────────────────────────────────────────────────────────────────────
-- Al-Husary (see RECITER above). Each surah plays from its one recording, a verse at a time
-- (a verse is a time range of it), so the reader can follow along. Every surah's recording is
-- downloaded in the background when the reader opens (M.download_all). Until a surah's is
-- there, its verses play from the per-verse recordings, fetched a few ahead.
local function audio_file(c, v) return ("%s/%03d%03d.mp3"):format(AUDIO_DIR, c, v) end
local function surah_file(c) return ("%s/%03d.mp3"):format(SURAH_DIR, c) end

local fetching = {}
local function download(url, path, cb, range)
  if vim.uv.fs_stat(path) then return cb(path) end
  if fetching[path] then table.insert(fetching[path], cb); return end
  fetching[path] = { cb }
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local cmd = { "curl", "-sfL", "--retry", "2", "-o", path .. ".part", url }
  if range then vim.list_extend(cmd, { "-r", range }) end
  vim.system(cmd, {}, function(r)
    if r.code == 0 then vim.uv.fs_rename(path .. ".part", path) else os.remove(path .. ".part") end
    vim.schedule(function()
      local cbs = fetching[path]
      fetching[path] = nil
      for _, f in ipairs(cbs) do f(r.code == 0 and path or nil) end
    end)
  end)
end

local function fetch(c, v, cb) download(AUDIO_URL:format(c, v), audio_file(c, v), cb) end

local timings -- [chapter] = { verse start times (ms), end of the recording (ms) }
local function verse_range(c, v)
  if not timings then
    local f = io.open(TIMINGS, "r")
    timings = f and vim.json.decode(f:read("*a")).chapters or {}
    if f then f:close() end
  end
  local t = timings[c]
  if not (t and t[1][v]) then return nil end
  return t[1][v], t[1][v + 1] or -1 -- the last verse plays to the end of the recording
end

local basmalas -- [tostring(chapter)] = { from, to } (ms) in that surah's mp3quran file
local function basmala_range(c)
  if not basmalas then
    local f = io.open(BASMALAS, "r")
    basmalas = f and vim.json.decode(f:read("*a")).chapters or {}
    if f then f:close() end
  end
  return basmalas[tostring(c)]
end
local function basmala_file(c) return ("%s/%03d.mp3"):format(BASMALA_DIR, c) end
local function fetch_basmala(c, cb) download(BASMALA_URL:format(c), basmala_file(c), cb, BASMALA_BYTES) end

-- Download every surah's recording and basmala, one after another, skipping those already here.
local downloading
function M.download_all()
  if downloading or vim.fn.executable("curl") == 0 then return end
  local jobs = {}
  for c = 1, 114 do
    if not vim.uv.fs_stat(surah_file(c)) then
      jobs[#jobs + 1] = function(cb) download(SURAH_URL:format(c), surah_file(c), cb) end
    end
  end
  for c = 1, 114 do
    if basmala_range(c) and not vim.uv.fs_stat(basmala_file(c)) then
      jobs[#jobs + 1] = function(cb) fetch_basmala(c, cb) end
    end
  end
  downloading = true
  local i, got, missed = 0, 0, 0
  local function step()
    i = i + 1
    if not jobs[i] then
      downloading = false
      if missed > 0 then
        vim.notify(("Quran: %d recordings didn't download; they'll be retried next time"):format(missed), vim.log.levels.WARN)
      elseif got > 0 then
        vim.notify("Quran: every surah's recitation is downloaded")
      end
      return
    end
    jobs[i](function(path)
      if path then got = got + 1 else missed = missed + 1 end
      step()
    end)
  end
  step()
end

-- move the cursor to verse v (0 = the header) and keep as much of it on screen as fits
local function show_verse(v)
  center_verse(vim.fn.bufwinid(state.buf or -1), v)
end

-- The verses play back to back in one native/quran_audio.swift process, so a surah sounds like
-- the one recording it is. A separate `afplay` per verse paused and clicked between verses; it's
-- only the fallback when the player can't be built (and plays the per-verse recordings).
-- Linux runs native/quran_audio.py instead (same commands and events), which needs mpv and ffmpeg.
local AUDIO_SRC = vim.fn.stdpath("config") .. "/native/quran_audio.swift"
local AUDIO_BIN = vim.fn.stdpath("cache") .. "/quran/quran_audio"
local MAC = vim.fn.has("mac") == 1
local AUDIO_CMD = MAC and { AUDIO_BIN }
  or { "python3", "-I", vim.fn.stdpath("config") .. "/native/quran_audio.py" }
local AHEAD = 3 -- verses handed to the player before they start, so the next is always ready

local function audio_player(cb)
  if not MAC then
    return cb(vim.fn.executable("python3") == 1 and vim.fn.executable("mpv") == 1 and vim.fn.executable("ffmpeg") == 1)
  end
  local b, s = vim.uv.fs_stat(AUDIO_BIN), vim.uv.fs_stat(AUDIO_SRC)
  if b and not (s and s.mtime.sec > b.mtime.sec) then return cb(true) end
  if vim.fn.executable("swiftc") == 0 then return cb(false) end
  vim.fn.mkdir(vim.fs.dirname(AUDIO_BIN), "p")
  vim.system({ "swiftc", "-O", "-o", AUDIO_BIN, AUDIO_SRC }, {}, function(r)
    vim.schedule(function() cb(r.code == 0) end)
  end)
end

-- The verse recording that stands for an item. A basmala is shown on its surah's header, and
-- 1:1's recording stands in for it where its own can't be played (no download, or `afplay`).
local function recording(item)
  if item.basmala then return 1, 1 end
  return item.chapter, item.verse
end

-- cb(path, fromMs, toMs) for an item: a range of its surah's recording once that's downloaded,
-- else the verse's own recording; cb(nil) if that couldn't be downloaded.
local function verse_source(item, cb)
  local c, v = recording(item)
  if vim.uv.fs_stat(surah_file(c)) then
    local from, to = verse_range(c, v)
    if from then return cb(surah_file(c), from, to) end
  end
  fetch(c, v, function(path) cb(path, 0, -1) end)
end

-- The same, with a basmala coming from its own surah's recording.
local function source(item, cb)
  local range = item.basmala and basmala_range(item.chapter)
  if not range then return verse_source(item, cb) end
  fetch_basmala(item.chapter, function(path)
    if path then return cb(path, range[1], range[2]) end
    verse_source(item, cb)
  end)
end

local function prefetch(item)
  if item.basmala and basmala_range(item.chapter) then return fetch_basmala(item.chapter, function() end) end
  local c, v = recording(item)
  if not vim.uv.fs_stat(surah_file(c)) then fetch(c, v, function() end) end
end

function M.stop(restarting)
  local session = player.session
  player.session = nil
  player.queue = {}
  player.playing = nil
  player.paused = false
  if player.proc then
    pcall(function() player.proc:kill("sigcont") end)
    pcall(function() player.proc:kill("sigterm") end)
  end
  player.proc = nil
  if session and session.hooks then session.hooks.stop() end -- another view's recitation (the mushaf)
  if restarting == true then return end -- M.play starts the next verse at once; no flash of the plain marks
  refresh_marks()
end

-- `item` has started playing; `upcoming` are the next ones, to fetch and typeset ahead.
local function began(session, item, upcoming)
  player.playing = item
  if session.hooks then
    session.hooks.item(item)
  elseif item.chapter == state.chapter and not state.pending then
    show_verse(item.basmala and 0 or item.verse)
  end
  if not session.hooks then refresh_marks() end
  for i = 1, 2 do -- fetch ahead, and typeset the next verses' glow
    local n = upcoming[i]
    if n then prefetch(n) end
    if n and not n.basmala then
      if session.hooks then session.hooks.ahead(n)
      elseif n.chapter == state.chapter then prepare_glow(n.chapter, n.verse) end
    end
  end
end

local function failed(ac, av)
  vim.notify(("Quran: couldn't play the recitation of %d:%d"):format(ac, av), vim.log.levels.WARN)
  M.stop()
end

-- Gapless: hand the player the next verses, in order, as each finishes downloading.
local function feed(session)
  if player.session ~= session or session.feeding then return end
  if session.unstarted >= AHEAD or #player.queue == 0 then return end
  local item = table.remove(player.queue, 1)
  local ac, av = recording(item)
  session.feeding = true
  source(item, function(path, from, to)
    session.feeding = false
    if player.session ~= session then return end
    if not path then return failed(ac, av) end
    session.n = session.n + 1
    session.sent[session.n] = item
    session.unstarted = session.unstarted + 1
    player.proc:write(("add %d %d %d %s\n"):format(session.n, from, to, path))
    feed(session)
  end)
end

local function on_event(session, line)
  if player.session ~= session then return end
  local ev, id = line:match("^(%a+)%s*(%d*)$")
  id = tonumber(id)
  if ev == "start" and session.sent[id] then
    local item = session.sent[id]
    session.unstarted = session.unstarted - 1
    local upcoming = {}
    for j = id + 1, session.n do upcoming[#upcoming + 1] = session.sent[j] end
    for _, q in ipairs(player.queue) do
      if #upcoming >= 2 then break end
      upcoming[#upcoming + 1] = q
    end
    began(session, item, upcoming)
    feed(session)
  elseif ev == "idle" then
    -- finished everything; or the next verse is still downloading and starts once it's added
    if #player.queue == 0 and not session.feeding and session.unstarted == 0 then M.stop() end
  elseif ev == "error" and session.sent[id] then
    failed(recording(session.sent[id]))
  end
end

local function start_gapless(session)
  session.n, session.sent, session.unstarted = 0, {}, 0
  local pending = ""
  local proc
  proc = vim.system(AUDIO_CMD, {
    stdin = true,
    stdout = function(_, data)
      if not data then return end
      pending = pending .. data
      for line in pending:gmatch("([^\n]*)\n") do
        vim.schedule(function() on_event(session, line) end)
      end
      pending = pending:match("[^\n]*$")
    end,
  }, function()
    vim.schedule(function()
      if player.session == session and player.proc == proc then M.stop() end -- the player quit early
    end)
  end)
  player.proc = proc
  feed(session)
end

-- Fallback: one `afplay` per verse.
local function play_next(session)
  if player.session ~= session then return end
  local item = table.remove(player.queue, 1)
  if not item then return M.stop() end
  local ac, av = recording(item)
  fetch(ac, av, function(path)
    if player.session ~= session then return end
    if not path then return failed(ac, av) end
    began(session, item, player.queue)
    player.proc = vim.system({ "afplay", path }, {}, function()
      vim.schedule(function()
        if player.session ~= session then return end -- stopped or restarted meanwhile
        player.proc = nil
        play_next(session)
      end)
    end)
  end)
end

local function start(session)
  audio_player(function(ok)
    if player.session ~= session then return end
    session.gapless = ok
    if not ok and not MAC then
      vim.notify("Quran: recitation needs mpv and ffmpeg (sudo pacman -S mpv ffmpeg)", vim.log.levels.WARN)
      return M.stop()
    end
    if ok then start_gapless(session) else play_next(session) end
  end)
end

-- Recite verses `from`…`to` (default: to the end of the surah) of the surah on screen.
function M.play(from, to)
  M.stop(true)
  local c = state.chapter
  local count = load().chapters[c].count
  local session = {}
  player.session = session
  if from == 1 and c ~= 1 and c ~= 9 then
    player.queue[1] = { chapter = c, verse = 0, basmala = true }
  end
  for v = from, math.min(to or count, count) do
    player.queue[#player.queue + 1] = { chapter = c, verse = v }
  end
  download(SURAH_URL:format(c), surah_file(c), function() end) -- this surah first, if it isn't here yet
  start(session)
end

-- Recite `items` ({ chapter, verse } or { chapter, basmala = true }) for another view: the
-- mushaf. hooks.item(item) as each begins, hooks.ahead(item) for the next ones (to prepare),
-- hooks.stop() when the recitation ends or is stopped.
function M.recite(items, hooks)
  M.stop(true)
  local session = { hooks = hooks }
  player.session = session
  player.queue = items
  start(session)
end

function M.toggle_pause()
  local session = player.session
  if not (session and player.proc) then return end
  player.paused = not player.paused
  if session.gapless then
    pcall(function() player.proc:write(player.paused and "pause\n" or "resume\n") end)
  else
    pcall(function() player.proc:kill(player.paused and "sigstop" or "sigcont") end)
  end
end

-- ── Pickers ──────────────────────────────────────────────────────────────────
-- The pickers get the reader's solid black: with the theme's own (transparent) colours the
-- desktop showed through them, since the terminal itself is translucent.
local function solid(picker)
  local wins = {}
  for _, w in pairs(picker.layout and picker.layout.wins or {}) do wins[#wins + 1] = w.win end
  if picker.layout and picker.layout.root then wins[#wins + 1] = picker.layout.root.win end
  for _, win in ipairs(wins) do
    if win and vim.api.nvim_win_is_valid(win) then
      local wh = vim.wo[win].winhighlight
      local map = { Normal = "QuranFloat", NormalFloat = "QuranFloat", FloatBorder = "QuranFloatBorder",
        FloatTitle = "QuranFloatTitle", FloatFooter = "QuranFloatTitle", EndOfBuffer = "QuranFloat" }
      for k, v in pairs(map) do
        if wh:find("%f[%w]" .. k .. ":") then wh = wh:gsub("%f[%w]" .. k .. ":[^,]*", k .. ":" .. v)
        else wh = (wh == "" and "" or wh .. ",") .. k .. ":" .. v end
      end
      vim.wo[win].winhighlight = wh
    end
  end
end

function M.pick_chapter()
  local items = {}
  for _, c in ipairs(load().chapters) do
    items[#items + 1] = {
      text = ("%d %s %s %s"):format(c.n, c.name, c.en, c.ar), chapter = c.n,
      label = ("%3d  %-16s %-28s"):format(c.n, c.name, c.en), ar = shape.visual(c.ar), count = c.count,
    }
  end
  Snacks.picker.pick({
    title = "Surah",
    items = items,
    layout = { preset = "select" },
    on_show = solid,
    format = function(item)
      return { { item.label, "QuranEnglish" }, { item.ar, "QuranTitleAr" }, { ("  %d verses"):format(item.count), "QuranMeta" } }
    end,
    confirm = function(picker, item)
      picker:close()
      if item then show_chapter(item.chapter) end
    end,
  })
end

local search_items
function M.search()
  if not search_items then
    search_items = {}
    local q = load()
    for c, verses in ipairs(q.verses) do
      local name = q.chapters[c].name
      for v, verse in ipairs(verses) do
        search_items[#search_items + 1] = {
          text = verse.en .. " " .. shape.plain(verse.ar),
          chapter = c, verse = v, key = ("%d:%d"):format(c, v), name = name, en = verse.en,
        }
      end
    end
  end
  Snacks.picker.pick({
    title = "Search the Quran",
    items = search_items,
    matcher = { fuzzy = false, smartcase = true },
    layout = { preset = "select" },
    on_show = solid,
    format = function(item)
      return { { ("%-8s"):format(item.key), "QuranAyah" }, { ("%-14s "):format(item.name), "QuranMeta" }, { item.en, "QuranEnglish" } }
    end,
    confirm = function(picker, item)
      picker:close()
      if item then M.goto(item.chapter, item.verse) end
    end,
  })
end

-- ── Bookmarks, copying, footnotes, word by word ──────────────────────────────────
local function cur_verse()
  local line = vim.fn.line(".")
  if line < (state.starts[1] or 1) or on_ending(line) then return nil end
  return verse_at(line)
end

function M.toggle_bookmark()
  local v = cur_verse()
  if not v then return end
  local bms = sync_store().bookmarks
  for i, b in ipairs(bms) do
    if b.chapter == state.chapter and b.verse == v then
      table.remove(bms, i)
      get_store().removed = get_store().removed or {}
      get_store().removed[bkey(b)] = os.time()
      save_store(); draw_bookmarks()
      vim.notify(("Bookmark removed: %d:%d"):format(state.chapter, v))
      return
    end
  end
  -- a bookmark made in the same second it was removed must still win over its removal note
  local rm = (get_store().removed or {})[("%d:%d"):format(state.chapter, v)]
  table.insert(bms, 1, { chapter = state.chapter, verse = v, time = math.max(os.time(), (rm or 0) + 1) })
  save_store(); draw_bookmarks()
  vim.notify(("Bookmarked %d:%d"):format(state.chapter, v))
end

function M.pick_bookmark()
  sync_store()
  local q = load()
  local items = {}
  for _, b in ipairs(get_store().bookmarks) do
    local verse = q.verses[b.chapter][b.verse]
    items[#items + 1] = { text = ("%d:%d %s %s"):format(b.chapter, b.verse, q.chapters[b.chapter].name, verse.en),
      chapter = b.chapter, verse = b.verse, key = ("%d:%d"):format(b.chapter, b.verse),
      name = q.chapters[b.chapter].name, en = verse.en }
  end
  if #items == 0 then return vim.notify("No bookmarks yet: press b on a verse") end
  Snacks.picker.pick({
    title = "Bookmarks",
    items = items,
    layout = { preset = "select" },
    on_show = solid,
    format = function(item)
      return { { ("%-8s"):format(item.key), "QuranAyah" }, { ("%-14s "):format(item.name), "QuranMeta" }, { item.en, "QuranEnglish" } }
    end,
    confirm = function(picker, item)
      picker:close()
      if item then M.goto(item.chapter, item.verse) end
    end,
  })
end

function M.yank()
  local v = cur_verse()
  if not v then return end
  local c = state.chapter
  local verse = load().verses[c][v]
  local text = ("%s\n\n%s\n\n— Quran %d:%d (%s), Saheeh International"):format(
    verse.ar, verse.en, c, v, load().chapters[c].name)
  vim.fn.setreg('"', text)
  pcall(vim.fn.setreg, "+", text)
  vim.notify(("Copied %d:%d"):format(c, v))
end

-- A small float in the reader's colours, closed with q, <Esc> or the key that opened it.
local function float(lines, title, width, height, key)
  local fbuf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, lines)
  vim.bo[fbuf].modifiable, vim.bo[fbuf].bufhidden = false, "wipe"
  local win = vim.api.nvim_open_win(fbuf, true, {
    relative = "editor", style = "minimal", border = "rounded", title = " " .. title .. " ", title_pos = "center",
    width = width, height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1), col = math.floor((vim.o.columns - width) / 2),
  })
  vim.wo[win].winhighlight = "Normal:QuranFloat,NormalFloat:QuranFloat,FloatBorder:QuranFloatBorder,FloatTitle:QuranFloatTitle"
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  for _, k in ipairs({ "q", "<Esc>", key }) do
    vim.keymap.set("n", k, function() pcall(vim.api.nvim_win_close, win, true) end, { buffer = fbuf, nowait = true })
  end
  return fbuf, win
end

function M.footnotes()
  local v = cur_verse()
  if not v then return end
  local verse = load().verses[state.chapter][v]
  if not verse.notes then return vim.notify(("%d:%d has no footnotes"):format(state.chapter, v)) end
  local width = math.min(90, vim.o.columns - 8)
  local lines = {}
  for i, n in ipairs(verse.notes) do
    if i > 1 then lines[#lines + 1] = "" end
    lines[#lines + 1] = ("%d.  %s"):format(n[1], n[2])
  end
  local height = 0
  for _, l in ipairs(lines) do height = height + math.max(1, math.ceil(dw(l) / width)) end
  float(lines, ("Footnotes · %d:%d"):format(state.chapter, v), width, math.min(height, vim.o.lines - 6), "K")
end

function M.word_by_word()
  local v = cur_verse()
  if not v then return end
  local c = state.chapter
  local items = load_words()[c][v]
  local title = ("Word by word · %d:%d"):format(c, v)
  local width = math.min(vim.o.columns - 8, 160)
  if img.supported() and state.image_mode then
    -- typeset the words as a grid image, like quran.com's word by word view
    local cw, ch = img.cell()
    local px = math.floor((width - 4) * cw)
    local dir = img.dir(px, ch)
    local st = img.style
    local out = ("%s/w%03d_%03d.png"):format(dir, c, v)
    img.typeset(dir, { {
      out = out, width = px, cellH = ch, padTop = ch * 0.4, padBottom = ch * 0.4,
      blocks = {},
      words = { items = items, arFont = st.ar_font, arSize = ch * st.ar_scale, enFont = st.en_font,
        enSize = ch * 0.95, color = st.color, dim = st.dim, gapX = cw * 3, gapY = ch * 0.8, maxColW = px / 3 },
    } }, function(rows)
      if not rows or not rows[out] then return end
      local n = math.min(rows[out], vim.o.lines - 6)
      local lines = {}
      for _ = 1, n do lines[#lines + 1] = "" end
      local fbuf, win = float(lines, title, width, n, "w")
      vim.wo[win].wrap = false
      local id = IMG_BASE - 1000 + 1 -- one id for whichever word grid is open
      for r = 1, n do
        vim.api.nvim_buf_set_extmark(fbuf, ns_img, r - 1, 0, {
          virt_text = { { img.row(r, width - 4), img.hl(id) } }, virt_text_win_col = 2, hl_mode = "combine" })
      end
      img.forget(id)
      img.show(id, out, width - 4, n)
    end)
    return
  end
  local lines = {}
  for _, w in ipairs(items) do
    lines[#lines + 1] = ("%s   %s   %s"):format(shape.visual(w[1]), w[2], w[3])
  end
  float(lines, title, math.min(width, 80), math.min(#lines, vim.o.lines - 6), "w")
end

-- first verse of a juz or mushaf page
local function find_by(field, n)
  for c, verses in ipairs(load().verses) do
    for v, verse in ipairs(verses) do
      if verse[field] == n then return c, v end
    end
  end
end

-- ── Buffer ───────────────────────────────────────────────────────────────────
local function setup_buffer(buf)
  vim.api.nvim_buf_create_user_command(buf, "Home", function() M.home() end, { desc = "Open Quran home" })
  vim.cmd([[cnoreabbrev <buffer> <expr> home getcmdtype() == ':' && getcmdline() ==# 'home' ? 'Home' : 'home']])
  local map = function(mode, lhs, rhs, desc)
    -- reading keys do nothing on the home screen (it has its own j/k/h/l/<CR>, below)
    local fn = type(rhs) == "function" and function(...) if state.mode ~= "home" then return rhs(...) end end or rhs
    vim.keymap.set(mode, lhs, fn, { buffer = buf, desc = desc, nowait = true })
  end
  local both = function(mode, lhs, rhs, desc) vim.keymap.set(mode, lhs, rhs, { buffer = buf, desc = desc, nowait = true }) end
  both("n", "<CR>", function()
    if state.mode == "home" then return Home.activate() end
    if state.pending or state.loading or on_ending(vim.fn.line(".")) then return end
    M.play(cur_verse() or 1)
  end, "Recite from this verse / open card")
  map("n", "<Space>", M.toggle_pause, "Pause / resume reciting")
  -- Clicking a verse selects it (and centres it, like j/k); while reciting, the recitation
  -- moves to the clicked verse. Clicks anywhere else behave as usual.
  both("n", "<LeftMouse>", function()
    local m = vim.fn.getmousepos()
    local win = vim.fn.bufwinid(buf)
    if state.mode ~= "read" or m.winid ~= win or m.line < 1 or state.pending or state.loading
      or (state.end_first and m.line >= state.end_first) then
      return vim.api.nvim_feedkeys(vim.keycode("<LeftMouse>"), "n", false)
    end
    local v = m.line < (state.starts[1] or 1) and 0 or verse_at(m.line)
    center_verse(win, v)
    if player.session then M.play(math.max(1, v)) end -- the header plays from the basmala
  end, "Select the clicked verse")
  map("x", "<CR>", function()
    local a, b = verse_at(vim.fn.line("v")), verse_at(vim.fn.line("."))
    vim.cmd("normal! \27")
    M.play(math.min(a, b), math.max(a, b))
  end, "Recite selected verses")
  map("n", "<Esc>", M.stop, "Stop reciting")
  map("n", "s", M.stop, "Stop reciting")
  both("n", "<leader>ff", M.pick_chapter, "Quran: pick surah")
  both("n", "<leader>fg", M.search, "Quran: search text")
  -- j / k (and the arrows) move a whole verse at a time, with counts (3j = three verses down).
  local function step(dir)
    return function()
      if state.pending then return end -- a held key mustn't skip surahs while one is loading
      local count = load().chapters[state.chapter].count
      local line = vim.fn.line(".")
      local win = vim.api.nvim_get_current_win()
      local cur = line < (state.starts[1] or 1) and 0 or on_ending(line) and count + 1 or verse_at(line)
      -- 0 = the header, count + 1 = the Allah ending. j on the last verse goes to the ending,
      -- where j stops; k on the header opens the previous surah at its last verse (h/l change
      -- surah). While reciting (or paused), the recitation moves with you: it carries on from
      -- the verse you land on (the header recites from the basmala).
      local reciting = player.session ~= nil
      local function recite(v) if reciting then M.play(math.max(1, v)) end end
      if dir > 0 and cur >= count then
        if cur == count and state.end_first then
          if reciting then M.stop() end
          show_ending(win)
          refresh_marks()
        end
        return
      end
      if dir < 0 and cur == 0 then
        local prev = state.chapter - 1
        local last = prev >= 1 and load().chapters[prev].count
        if prev >= 1 then show_chapter(prev, last, function() recite(last) end) end
        return
      end
      local target = math.max(1, math.min(count, cur + dir * vim.v.count1))
      if dir < 0 and cur == 1 then target = 0 end -- k on verse 1 shows the surah header
      center_verse(win, target)
      recite(target)
    end
  end
  local function nav(d, reading)
    return function() if state.mode == "home" then Home.move(d) elseif reading then reading() end end
  end
  for _, k in ipairs({ "j", "<Down>" }) do both("n", k, nav(1, step(1)), "Next verse") end
  for _, k in ipairs({ "k", "<Up>" }) do both("n", k, nav(-1, step(-1)), "Previous verse") end
  -- h/l: previous/next surah, at its header (reciting carries on from its basmala)
  local function surah(d)
    return function()
      if state.pending then return end
      local n = state.chapter + d
      if n < 1 or n > 114 then return end
      local reciting = player.session ~= nil
      show_chapter(n, nil, function() if reciting then M.play(1) end end)
    end
  end
  for _, k in ipairs({ "l", "<Right>" }) do both("n", k, nav(1, surah(1)), "Next surah / card") end
  for _, k in ipairs({ "h", "<Left>" }) do both("n", k, nav(-1, surah(-1)), "Previous surah / card") end
  both("n", "H", M.home, "Quran home")
  map("n", "]]", function() show_chapter(state.chapter + 1) end, "Next surah")
  map("n", "[[", function() show_chapter(state.chapter - 1) end, "Previous surah")
  both("n", "q", function() M.stop(); require('alif.windows').close() end, "Close Quran")
  map("n", "b", M.toggle_bookmark, "Bookmark this verse")
  both("n", "B", M.pick_bookmark, "Quran: bookmarks")
  map("n", "y", M.yank, "Copy this verse")
  map("n", "K", M.footnotes, "Footnotes")
  map("n", "w", M.word_by_word, "Word by word")
  map("n", "m", function()
    local v = cur_verse() or 1
    require("alif.quran_mushaf").open(tonumber(load().verses[state.chapter][v].page))
  end, "This verse in the mushaf")

  local g = vim.api.nvim_create_augroup("quran_buf", { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", { group = g, buffer = buf, callback = refresh_marks })
  -- The page ends with the window-tall Allah: scrolling stops once it fills the window, rather
  -- than going on into empty space past the end of the buffer.
  vim.api.nvim_create_autocmd("WinScrolled", { group = g, callback = function()
    local win = vim.fn.bufwinid(buf)
    if win ~= -1 and state.mode == "read" and state.end_first then
      local last = vim.api.nvim_buf_line_count(buf) - vim.api.nvim_win_get_height(win) + 1
      if vim.fn.line("w0", win) > last then
        vim.api.nvim_win_call(win, function() vim.fn.winrestview({ topline = math.max(1, last) }) end)
      end
    end
    show_visible()
  end })
  -- the terminal forgets uploaded images when Neovim's screen is cleared on re-entering
  -- Ghostty drops uploaded images when Neovim clears the screen (resizes, resuming, :redraw!),
  -- so send the visible ones again afterwards.
  vim.api.nvim_create_autocmd({ "VimResume", "FocusGained", "VimResized" }, { group = g, callback = function()
    img.forget(); vim.schedule(show_visible)
  end })
  vim.api.nvim_create_autocmd("UIEnter", { group = g, callback = function()
    vim.defer_fn(function() img.forget(); show_visible() end, 100)
  end })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = g,
    callback = function()
      if vim.fn.bufwinid(buf) == -1 then return end
      if state.mode == "home" then return Home.show() end
      local v = verse_at(vim.fn.line("."))
      render(function() goto_verse(v); refresh_marks() end)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", { group = g, buffer = buf, callback = M.stop })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = g, callback = M.stop })
  vim.api.nvim_create_autocmd({ "BufWipeout", "VimLeavePre" }, { group = g, callback = function()
    if store then save_store() end
  end })
  -- No cursor block or statusline while reading: the verse highlight shows where you are. Both come back in
  -- any other window, and on the command line.
  local saved
  local function hide()
    if saved then return end
    saved = { cursor = vim.o.guicursor, status = vim.o.laststatus, ruler = vim.o.ruler, showcmd = vim.o.showcmd }
    vim.o.guicursor = "n-v-o-sm:block-QuranHiddenCursor,c-ci-cr-i-ve:ver25,r:hor20"
    vim.o.laststatus = 0 -- no statusline under the page either
    vim.o.ruler, vim.o.showcmd = false, false -- nor the cursor position and typed keys under it
  end
  local function restore()
    if not saved then return end
    vim.o.guicursor, vim.o.laststatus = saved.cursor, saved.status
    vim.o.ruler, vim.o.showcmd = saved.ruler, saved.showcmd
    saved = nil
  end
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, { group = g, buffer = buf, callback = hide })
  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave", "BufWipeout" }, { group = g, buffer = buf, callback = restore })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = g, callback = restore })
  hide()
end

function M.open(arg)
  set_hl()
  load()
  M.download_all()
  local c, v = 1, nil
  arg = vim.trim(arg or "")
  local word, page = arg:lower():match("^(%a+)%s*(%d*)$")
  if word == "mushaf" then return require("alif.quran_mushaf").open(tonumber(page)) end
  local kind, num = arg:lower():match("^(%a+)%s*(%d+)$")
  if kind == "juz" or kind == "page" then
    c, v = find_by(kind, tonumber(num))
    if not c then return vim.notify("Quran: no " .. kind .. " " .. num, vim.log.levels.WARN) end
  elseif arg ~= "" then
    local a, b = arg:match("^(%d+):?(%d*)$")
    c, v = tonumber(a) or 1, tonumber(b)
  else
    c = nil -- no place given: the home screen
  end
  if not (state.buf and vim.api.nvim_buf_is_valid(state.buf)) then
    state.buf = vim.api.nvim_create_buf(false, true)
    local startup = vim.g.quran_startup_buf
    if startup and startup == vim.api.nvim_get_current_buf() then
      -- `nvim quran`: take over the window instead of splitting, and drop its empty "quran" buffer
      vim.api.nvim_win_set_buf(0, state.buf)
      pcall(vim.api.nvim_buf_delete, startup, { force = true })
    else
      require('alif.windows').open_buffer(state.buf, true)
    end
    local bo = vim.bo[state.buf]
    bo.buftype, bo.bufhidden, bo.swapfile, bo.filetype = "nofile", "wipe", false, "quran"
    setup_buffer(state.buf)
  else
    local win = vim.fn.bufwinid(state.buf)
    if win ~= -1 then vim.api.nvim_set_current_win(win) else require("alif.windows").open_buffer(state.buf, true) end
  end
  local wo = vim.wo[0][0]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, "no", "0"
  wo.wrap, wo.list, wo.cursorline, wo.spell, wo.colorcolumn, wo.statuscolumn = false, false, false, false, "", ""
  wo.winhighlight = "Normal:QuranNormal,NormalNC:QuranNormal,EndOfBuffer:QuranNormal"
  if c then show_chapter(c, v) else Home.show() end
end

-- jump to chapter c, verse v, opening the reader if needed
function M.goto(c, v)
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) and vim.fn.bufwinid(state.buf) ~= -1 then
    vim.api.nvim_set_current_win(vim.fn.bufwinid(state.buf))
    if c == state.chapter and state.mode == "read" then goto_verse(v); refresh_marks() else show_chapter(c, v) end
  else
    M.open(("%d:%d"):format(c, v))
  end
end

-- ── Home screen ──────────────────────────────────────────────────────────────────
-- القرآن الكريم in Thuluth over a column of cards: continue where you left off, your other recent
-- surahs, then browse / search / bookmarks / Al-Fatihah. Every card is typeset twice, plain and
-- selected (lit frame); moving the selection just swaps which picture a card shows.
local HOME_ID = IMG_BASE - 3000

local function ago(t)
  local d = os.time() - (t or os.time())
  if d < 90 then return "Just now" end
  if d < 3600 then return ("%d minutes ago"):format(math.floor(d / 60)) end
  if d < 86400 then local h = math.floor(d / 3600); return h == 1 and "An hour ago" or ("%d hours ago"):format(h) end
  if d < 2 * 86400 then return "Yesterday" end
  if d < 7 * 86400 then return ("%d days ago"):format(math.floor(d / 86400)) end
  return os.date("%B %d", t)
end

local function snippet(text, n)
  text = text:gsub("%s+", " ")
  if #text <= n then return text end
  return text:sub(1, n):gsub("%s+%S*$", "") .. "…"
end

-- what the home screen offers, in order
function Home.items()
  local st, q = sync_store(), load()
  local items = {}
  local recent = st.recent or (st.last and { st.last } or {})
  if recent[1] then
    items[1] = vim.tbl_extend("force", { kind = "continue" }, recent[1])
  else
    items[1] = { kind = "begin", chapter = 1, verse = 1 }
  end
  for i = 2, math.min(#recent, 4) do items[#items + 1] = vim.tbl_extend("force", { kind = "recent" }, recent[i]) end
  local nb = #st.bookmarks
  vim.list_extend(items, {
    { kind = "surahs", title = "Browse the surahs", ar = "فهرس السور", hint = "All 114, by name or number" },
    { kind = "search", title = "Search", ar = "البحث", hint = "Any word, in English or Arabic" },
    { kind = "bookmarks", title = "Bookmarks", ar = "العلامات",
      hint = nb == 0 and "None yet · b marks a verse" or (nb == 1 and "1 verse" or nb .. " verses") },
    { kind = "fatihah", title = "From the beginning", ar = "الفاتحة", hint = "Al-Fatihah · The Opener" },
    { kind = "mushaf", title = "The mushaf", ar = "المصحف", hint = ":mushaf · read page by page" },
  })
  return items
end

-- typesetting jobs for one card, plain and selected
local function card_jobs(it, px, L, dir)
  local st, q = img.style, load()
  local ch = L.ch
  local pad = math.floor(ch * 0.8)
  local inner = px - 2 * pad
  local blocks
  if it.kind == "continue" or it.kind == "begin" or it.kind == "recent" then
    local c = q.chapters[it.chapter]
    local verse = q.verses[it.chapter][it.verse] or q.verses[it.chapter][1]
    local big = it.kind ~= "recent"
    blocks = {
      { text = it.kind == "continue" and "CONTINUE READING" or it.kind == "begin" and "BEGIN READING" or ago(it.time):upper(),
        font = st.en_font, size = ch * 0.6, x = pad, width = inner, color = st.dim, kern = 2.5 },
      { text = c.name, font = st.en_bold, size = ch * (big and 1.45 or 1.05), x = pad, width = inner, color = st.color,
        after = 0, gap = ch * 0.12 },
      { text = big and ("%s  ·  Verse %d of %d  ·  Juz %d  ·  Page %d"):format(c.en, it.verse, c.count, verse.juz or 0, verse.page or 0)
          or ((c.en:lower():gsub("%W", "") == c.name:lower():gsub("%W", "")) and ("%d:%d"):format(it.chapter, it.verse)
            or ("%d:%d  ·  %s"):format(it.chapter, it.verse, c.en)),
        font = st.en_font, size = ch * (big and 0.78 or 0.7), x = pad, width = math.floor(inner * (big and 0.75 or 0.62)),
        color = st.dim, after = 1, gap = ch * 0.08 },
      { text = (big and "سُورَةُ " or "") .. c.ar, font = st.ar_font, size = ch * (big and 2.1 or 1.45), x = pad, width = inner,
        color = st.color, rtl = true, align = "right", dy = -ch * 0.1 },
    }
    if big then
      blocks[#blocks + 1] = { text = snippet(verse.en, 160), font = "Palatino-Italic", size = ch * 0.95,
        x = pad, width = math.floor(inner * 0.8), color = st.color, lineHeight = 1.25, after = 2, gap = ch * 0.45 }
    end
  else
    blocks = {
      { text = it.title, font = st.en_bold, size = ch * 1.05, x = pad, width = inner, color = st.color },
      { text = it.hint, font = st.en_font, size = ch * 0.7, x = pad, width = math.floor(inner * 0.62), color = st.dim,
        after = 0, gap = ch * 0.1 },
      { text = it.ar, font = st.ar_font, size = ch * 1.45, x = pad, width = inner, color = st.color, rtl = true,
        align = "right", dy = -ch * 0.15 },
    }
  end
  local function job(sel)
    local j = { width = px, cellH = ch, padTop = ch * 0.55, padBottom = ch * 0.55, blocks = blocks,
      frame = sel and 0.95 or 0.22, fill = sel and "#160809" or nil, ruleColor = st.color, radius = ch * 0.45 }
    j.out = ("%s/card_%s.png"):format(dir, vim.fn.sha256(vim.json.encode(j)):sub(1, 20))
    return j
  end
  return job(false), job(true)
end

local function header_job(px, L, dir)
  local st = img.style
  local ch = L.ch
  local j = { width = px, cellH = ch, padTop = ch * 0.4, padBottom = ch * 0.2, blocks = {
    { text = "۞", font = st.ar_font, size = ch * 2.4, x = 0, width = px, color = st.color, align = "center" },
    { text = "ٱلْقُرْآنُ ٱلْكَرِيمُ", font = "DiwanThuluth", size = ch * 3.4, x = 0, width = px, color = st.color,
      rtl = true, align = "center", after = 0, gap = ch * 0.1 },
    { text = "THE NOBLE QURAN", font = st.en_font, size = ch * 0.78, x = 0, width = px, color = st.color, kern = 5,
      align = "center", after = 1, gap = ch * 0.35 },
    { text = "Saheeh International  ·  recited by Mahmoud Khalil Al-Husary", font = "Palatino-Italic", size = ch * 0.68, x = 0,
      width = px, color = st.dim, align = "center", after = 2, gap = ch * 0.25 },
    { text = "──────────────              ──────────────", font = st.en_font, size = ch * 0.7, x = 0, width = px,
      color = st.dim, align = "center", after = 3, gap = ch * 0.75 },
    { text = "۞", font = st.ar_font, size = ch * 1.5, x = 0, width = px, color = st.color, align = "center",
      after = 3, gap = ch * 0.75, dy = -ch * 0.72 },
  } }
  j.out = ("%s/head_%s.png"):format(dir, vim.fn.sha256(vim.json.encode(j)):sub(1, 20))
  return j
end

local function line_job(text, px, L, dir, size, kern)
  local j = { width = px, cellH = L.ch, padTop = 0, padBottom = 0, blocks = {
    { text = text, font = img.style.en_font, size = L.ch * (size or 0.62), x = 0, width = px, color = img.style.dim,
      kern = kern or 0, align = "center" } } }
  j.out = ("%s/line_%s.png"):format(dir, vim.fn.sha256(vim.json.encode(j)):sub(1, 20))
  return j
end

-- plain-text home, for terminals without images
local function home_text()
  local buf = state.buf
  local W = vim.api.nvim_win_get_width(vim.fn.bufwinid(buf))
  local q = load()
  local lines, sel = { "", "" }, {}
  local function center(t) return string.rep(" ", math.max(0, math.floor((W - dw(t)) / 2))) .. t end
  lines[#lines + 1] = center(shape.visual("القرآن الكريم"))
  lines[#lines + 1] = center("THE NOBLE QURAN")
  lines[#lines + 1] = center("─────  ۞  ─────")
  lines[#lines + 1] = ""
  for i, it in ipairs(state.home.items) do
    local t
    if it.chapter then
      local c = q.chapters[it.chapter]
      t = ("%s  %s %d:%d  %s"):format(it.kind == "continue" and "Continue reading" or it.kind == "begin" and "Begin reading" or ago(it.time),
        c.name, it.chapter, it.verse, shape.visual(c.ar))
    else
      t = ("%s  ·  %s"):format(it.title, it.hint)
    end
    lines[#lines + 1] = center(t)
    sel[i] = { first = #lines, last = #lines }
    lines[#lines + 1] = ""
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  for _, n in ipairs({ ns, ns_img, ns_cur, ns_bm }) do vim.api.nvim_buf_clear_namespace(buf, n, 0, -1) end
  for i = 3, 5 do vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { line_hl_group = "QuranTitle" }) end
  state.home.places = sel
  state.home.text = true
end

local function home_draw(L, dir, rows, layout_)
  local buf = state.buf
  local win = vim.fn.bufwinid(buf)
  local H = vim.api.nvim_win_get_height(win)
  local lines, overlays = {}, {}
  state.images, state.rows, state.starts = {}, {}, {}
  local total = 0
  for _, rowset in ipairs(layout_) do total = total + rowset.h + (rowset.gap or 1) end
  local top = math.max(0, math.floor((H - total) / 2))
  for _ = 1, top do lines[#lines + 1] = "" end
  local places = {}
  for _, rowset in ipairs(layout_) do
    local first = #lines + 1
    for _ = 1, rowset.h + (rowset.gap or 1) do lines[#lines + 1] = "" end
    for _, cell in ipairs(rowset.cells) do
      local id = HOME_ID + #state.images + 1
      local im = { row = first, id = id, path = cell.job.out, cols = cell.cols, rows = rowset.h, sel_path = cell.sel and cell.sel.out }
      state.images[#state.images + 1] = im
      for r = 1, rowset.h do
        overlays[#overlays + 1] = { first + r - 1, cell.col, img.row(r, cell.cols), img.hl(id) }
      end
      if cell.item then places[cell.item] = { first = first, last = first + rowset.h - 1, image = im } end
    end
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  for _, n in ipairs({ ns, ns_img, ns_cur, ns_bm }) do vim.api.nvim_buf_clear_namespace(buf, n, 0, -1) end
  for _, o in ipairs(overlays) do
    vim.api.nvim_buf_set_extmark(buf, ns_img, o[1] - 1, 0, { virt_text = { { o[3], o[4] } }, virt_text_win_col = o[2], hl_mode = "combine" })
  end
  vim.api.nvim_buf_set_name(buf, "quran://home")
  state.home.places = places
  state.home.text = false
  state.image_mode = true
  img.forget()
end

function Home.select(i)
  local h = state.home
  if not h or not h.places then return end
  i = math.max(1, math.min(#h.items, i))
  h.sel = i
  local win = vim.fn.bufwinid(state.buf)
  vim.api.nvim_buf_clear_namespace(state.buf, ns_cur, 0, -1)
  for k, pl in pairs(h.places) do
    if pl.image then
      pl.image.normal = pl.image.normal or pl.image.path
      pl.image.path = k == i and pl.image.sel_path or pl.image.normal
    elseif k == i then
      vim.api.nvim_buf_set_extmark(state.buf, ns_cur, pl.first - 1, 0, { line_hl_group = "QuranPlaying" })
    end
  end
  local pl = h.places[i]
  if win ~= -1 and pl then
    vim.api.nvim_win_set_cursor(win, { pl.first, 0 })
    vim.api.nvim_win_call(win, function()
      if vim.fn.line("w$") < pl.last then vim.fn.winrestview({ topline = math.max(1, pl.last - vim.api.nvim_win_get_height(0) + 1) }) end
      if vim.fn.line("w0") > pl.first then vim.fn.winrestview({ topline = pl.first }) end
    end)
  end
  show_visible()
end

function Home.move(d) if state.home then Home.select((state.home.sel or 1) + d) end end

function Home.activate()
  local h = state.home
  local it = h and h.items[h.sel or 1]
  if not it then return end
  if it.kind == "continue" or it.kind == "recent" or it.kind == "begin" then show_chapter(it.chapter, it.kind ~= "begin" and it.verse or nil)
  elseif it.kind == "fatihah" then show_chapter(1)
  elseif it.kind == "surahs" then M.pick_chapter()
  elseif it.kind == "search" then M.search()
  elseif it.kind == "bookmarks" then M.pick_bookmark()
  elseif it.kind == "mushaf" then require("alif.quran_mushaf").open() end
end

function Home.show()
  local buf = state.buf
  local win = vim.fn.bufwinid(buf)
  if win == -1 then return end
  M.stop_loading()
  state.mode = "home"
  state.pending = nil
  state.home = { items = Home.items(), sel = 1 }
  local token = {}
  state.token = token
  if not img.supported() then home_text(); return Home.select(1) end
  local W = vim.api.nvim_win_get_width(win)
  local L = layout(W)
  local cols = math.min(W - 8, 124)
  local left = math.floor((W - cols) / 2)
  local px = math.floor(cols * L.cw)
  local dir = img.dir(px, L.ch) .. "-home"
  local jobs, rowsets = {}, {}
  local function add(job) jobs[#jobs + 1] = job; return job end
  local head = add(header_job(px, L, dir))
  rowsets[#rowsets + 1] = { cells = { { job = head, col = left, cols = cols } }, gap = 1 }
  local items = state.home.items
  local i = 1
  -- the main card
  local a, b = card_jobs(items[1], px, L, dir)
  rowsets[#rowsets + 1] = { cells = { { job = add(a), sel = add(b), col = left, cols = cols, item = 1 } }, gap = 1 }
  i = 2
  -- recent surahs, side by side
  local recent = {}
  while items[i] and items[i].kind == "recent" do recent[#recent + 1] = i; i = i + 1 end
  if #recent > 0 then
    rowsets[#rowsets + 1] = { cells = { { job = add(line_job("RECENT", px, L, dir, 0.6, 3)), col = left, cols = cols } }, gap = 0 }
    local n = #recent
    local w = math.floor((cols - 2 * (n - 1)) / n)
    local cells = {}
    for k, idx in ipairs(recent) do
      local ja, jb = card_jobs(items[idx], math.floor(w * L.cw), L, dir)
      cells[#cells + 1] = { job = add(ja), sel = add(jb), col = left + (k - 1) * (w + 2), cols = w, item = idx }
    end
    rowsets[#rowsets + 1] = { cells = cells, gap = 1 }
  end
  -- the four actions, two by two
  local w = math.floor((cols - 2) / 2)
  while items[i] do
    local cells = {}
    for k = 0, 1 do
      if items[i] then
        local ja, jb = card_jobs(items[i], math.floor(w * L.cw), L, dir)
        cells[#cells + 1] = { job = add(ja), sel = add(jb), col = left + k * (w + 2), cols = w, item = i }
        i = i + 1
      end
    end
    rowsets[#rowsets + 1] = { cells = cells, gap = 1 }
  end
  rowsets[#rowsets + 1] = { cells = { { job = add(line_job("j  k  h  l   move        ⏎   open        q   close", px, L, dir, 0.62, 1)),
    col = left, cols = cols } }, gap = 0 }
  local done = false
  vim.defer_fn(function()
    if not done and state.token == token and state.mode == "home" then show_loading("quran://home") end
  end, LOADING_AFTER_MS)
  img.typeset(dir, jobs, function(rows)
    if state.token ~= token or state.mode ~= "home" or not vim.api.nvim_buf_is_valid(buf) then return end
    done = true
    M.stop_loading()
    if not rows then home_text(); return Home.select(1) end
    for _, rs in ipairs(rowsets) do
      rs.h = 1
      for _, cell in ipairs(rs.cells) do
        rs.h = math.max(rs.h, rows[cell.job.out] or 1, cell.sel and rows[cell.sel.out] or 1)
      end
    end
    home_draw(L, dir, rows, rowsets)
    Home.select(1)
    vim.defer_fn(function() if state.token == token and state.mode == "home" then img.forget(); show_visible() end end, 80)
  end)
end

function M.home()
  if not (state.buf and vim.api.nvim_buf_is_valid(state.buf)) then return M.open() end
  if vim.fn.bufwinid(state.buf) == -1 then return M.open() end
  M.stop()
  local win = vim.fn.bufwinid(state.buf)
  if win ~= -1 then vim.api.nvim_set_current_win(win) end
  Home.show()
end

function M.setup()
  require("alif.quran_solid").setup()
  vim.api.nvim_create_user_command("Mushaf", function(o)
    local page = o.args ~= "" and tonumber(o.args) or nil
    if o.args ~= "" and (not page or page % 1 ~= 0 or page < 1 or page > 604) then
      return vim.notify("Mushaf: enter a page number from 1 to 604", vim.log.levels.WARN)
    end
    require("alif.quran_mushaf").open(page)
  end, { nargs = "?", desc = "Open the printed mushaf, optionally at a page" })
  vim.cmd([[cnoreabbrev <expr> mushaf getcmdtype() == ':' && getcmdline() ==# 'mushaf' ? 'Mushaf' : 'mushaf']])
  vim.api.nvim_create_user_command("Quran", function(o) M.open(o.args) end,
    { nargs = "*", desc = "Open the Quran (:Quran, :Quran 2:255, :Quran juz 30, :Quran page 604, :Quran mushaf)" })
  -- lowercase :quran works too (user commands must start uppercase, so expand it on the fly)
  vim.cmd([[cnoreabbrev <expr> quran getcmdtype() == ':' && getcmdline() =~# '^quran' ? 'Quran' : 'quran']])
  vim.api.nvim_create_autocmd("ColorScheme", { callback = set_hl })
  -- `nvim quran` from a shell opens the home screen (unless there's a real file called quran)
  if vim.v.vim_did_enter == 0 and vim.fn.argc() == 1 and vim.fn.argv(0) == "quran"
    and vim.fn.filereadable("quran") == 0 and vim.fn.isdirectory("quran") == 0 then
    vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = function()
      vim.cmd("silent! argdelete *")
      vim.g.quran_startup_buf = vim.api.nvim_get_current_buf()
      M.open()
      vim.g.quran_startup_buf = nil
    end })
  end
end

return M
