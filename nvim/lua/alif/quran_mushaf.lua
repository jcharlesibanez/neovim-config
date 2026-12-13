-- The mushaf view of the :Quran reader: the printed Madinah mushaf as a book in front of you,
-- red on black. Its cover, then every two-page spread (604 pages, 15 lines each, line for line
-- as printed, in quran.com's page fonts), then the back cover. The leaves you've read pile up on
-- the right, the rest on the left. Pictures come from native/mushaf_render.swift.
--
--   h / l  (← / →)           next / previous spread: an Arabic book opens from the right, so
--                            going on moves leftward (counts work; j / k also turn forward / back)
--   ]] / [[                  next / previous surah        gg / G   cover / back cover
--   <CR>                     recite from the top of the right-hand page (turns the pages itself;
--                            the recited verse glows)
--   <Space>  pause           s / <Esc>  stop             m   this place in the reader     q  close
-- :Quran mushaf opens it at the cover, :Quran mushaf 302 at page 302; m in the reader opens it at
-- the verse under the cursor.
local img = require("alif.quran_img")
local function Q() return require("alif.quran") end

local M = {}
local CONFIG, CACHE = vim.fn.stdpath("config"), vim.fn.stdpath("cache") .. "/quran"
local SRC = CONFIG .. "/native/mushaf_render.swift"
local BIN = CACHE .. "/mushaf_render"
local VERSION = "m1" -- bump to throw away cached pictures after changing the drawing
local OUT = CACHE .. "/mushaf-" .. VERSION
local PAGES = CACHE .. "/mushaf/pages" -- quran.com's verses-by-page answers, pNNN.json
local PAGE_URL = "https://api.qurancdn.com/api/qdc/verses/by_page/%d?words=true&word_fields=code_v2,line_number&per_page=all"
local FONTS = CACHE .. "/qcf2" -- the page fonts, shared with the reader
local FONT_URL = "https://verses.quran.foundation/fonts/quran/hafs/v2/woff2/p%d.woff2"
local SURA_FONT = CACHE .. "/mushaf/sura_names.ttf" -- quran.com's calligraphic surah names
local SURA_FONT_URL = "https://quran.com/fonts/quran/surah-names/v1/sura_names.ttf"
local UTHMANI = CONFIG .. "/assets/quran/fonts/UthmanicHafs1Ver18.ttf"
local ID = 0x510000 - 4000 -- the one image this view shows (the reader's ids are above 0x510000)
local LAST = 303 -- views: 0 the cover, 1…302 the spreads (pages 2s-1 on the right, 2s on the left), 303 the back

local V = { view = 0 } -- buf, view, glow ("c:v", "c:0" = a surah's basmala), shown (path)
M._state = V

local function data() return Q().data() end
local function spread_of(page) return math.max(1, math.min(302, math.ceil(page / 2))) end
local function verse_page(c, v) return tonumber(data().verses[c][math.max(1, v)].page) end

-- ── Files: page data, fonts, the renderer ──────────────────────────────────────────
local inflight = {} -- path -> callbacks waiting for its download
-- Download whichever of `files` ({ url, path, check }) aren't on disk yet; cb(ok) once all are.
local function fetch_files(files, cb)
  local start, waiting, ok = {}, 0, true
  local function done(o)
    ok = ok and o
    waiting = waiting - 1
    if waiting == 0 then cb(ok) end
  end
  for _, f in ipairs(files) do
    if not vim.uv.fs_stat(f.path) then
      waiting = waiting + 1
      if inflight[f.path] then table.insert(inflight[f.path], done)
      else inflight[f.path] = { done }; start[#start + 1] = f end
    end
  end
  if waiting == 0 then return cb(true) end
  if #start == 0 then return end
  local cmd = { "curl", "-sfL", "--retry", "2", "--parallel", "--parallel-max", "6" }
  for _, f in ipairs(start) do
    vim.fn.mkdir(vim.fs.dirname(f.path), "p")
    vim.list_extend(cmd, { "-o", f.path .. ".part", f.url })
  end
  vim.system(cmd, {}, function()
    local results = {}
    for _, f in ipairs(start) do
      local st = vim.uv.fs_stat(f.path .. ".part")
      local good = st and st.size > 500 and (not f.check or f.check(f.path .. ".part"))
      if good then vim.uv.fs_rename(f.path .. ".part", f.path) else os.remove(f.path .. ".part") end
      results[f.path] = good and true or false
    end
    vim.schedule(function()
      for path, good in pairs(results) do
        local cbs = inflight[path]
        inflight[path] = nil
        for _, f in ipairs(cbs or {}) do f(good) end
      end
    end)
  end)
end

local function page_json(p) return ("%s/p%03d.json"):format(PAGES, p) end
local function looks_like_page(path)
  local f = io.open(path, "r")
  if not f then return false end
  local head = f:read(64) or ""
  f:close()
  return head:find('"verses":%[{') ~= nil
end

-- Everything spread s needs: both pages' words (and the page before, for its quarter marks),
-- their fonts and page 1's (the basmala is drawn from it).
local function spread_files(s)
  local r, l = 2 * s - 1, 2 * s
  local files = {}
  for _, p in ipairs({ r - 1, r, l }) do
    if p >= 1 then files[#files + 1] = { url = PAGE_URL:format(p), path = page_json(p), check = looks_like_page } end
  end
  for _, p in ipairs({ 1, r, l }) do
    files[#files + 1] = { url = FONT_URL:format(p), path = ("%s/p%d.woff2"):format(FONTS, p) }
  end
  return files
end

local function stale(bin, src)
  local b, s = vim.uv.fs_stat(bin), vim.uv.fs_stat(src)
  return not b or (s and s.mtime.sec > b.mtime.sec)
end
local bin_waiters
local function ensure_bin(cb)
  if not stale(BIN, SRC) then return cb(true) end
  if bin_waiters then table.insert(bin_waiters, cb); return end
  bin_waiters = { cb }
  vim.fn.mkdir(CACHE, "p")
  vim.notify("Quran: building the mushaf renderer (one time)…")
  vim.system({ "swiftc", "-O", "-o", BIN, SRC }, {}, function(r)
    vim.schedule(function()
      if r.code ~= 0 then vim.notify("Quran: couldn't build the mushaf renderer\n" .. (r.stderr or ""), vim.log.levels.ERROR) end
      local cbs = bin_waiters
      bin_waiters = nil
      for _, f in ipairs(cbs) do f(r.code == 0) end
    end)
  end)
end

-- ── Pictures ────────────────────────────────────────────────────────────────────
local function size()
  local win = vim.fn.bufwinid(V.buf or -1)
  if win == -1 then return nil end
  local cw, ch = img.cell()
  local cols, rows = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  return { cols = cols, rows = rows, w = math.floor(cols * cw), h = math.floor(rows * ch) }
end

local function picture(view, glow, sz)
  local dir = ("%s/%dx%d"):format(OUT, sz.w, sz.h)
  if view == 0 then return dir .. "/cover.png" end
  if view == LAST then return dir .. "/back.png" end
  if glow then return ("%s/s%03d_%s.png"):format(dir, view, glow:gsub(":", "_")) end
  return ("%s/s%03d.png"):format(dir, view)
end

local function request(jobs)
  local q = data()
  local names = {}
  for i, c in ipairs(q.chapters) do names[i] = c.ar end
  local g = vim.split(q.verses[1][1].g, " ")
  g[#g] = nil -- 1:1 without its verse number: the basmala
  return vim.json.encode({
    pagesDir = PAGES, fontDir = FONTS, uthmani = UTHMANI, basmala = table.concat(g, " "), names = names,
    suraFont = vim.uv.fs_stat(SURA_FONT) and SURA_FONT or nil, jobs = jobs,
  })
end

local rendering = {} -- picture path -> callbacks
-- Draw view (with `glow` lit) at size sz, unless it's already on disk; cb(path or nil).
local function ensure(view, glow, sz, cb)
  cb = cb or function() end
  local path = picture(view, glow, sz)
  if vim.uv.fs_stat(path) then return cb(path) end
  if rendering[path] then table.insert(rendering[path], cb); return end
  rendering[path] = { cb }
  local function finish(ok)
    local cbs = rendering[path]
    rendering[path] = nil
    for _, f in ipairs(cbs or {}) do f(ok and vim.uv.fs_stat(path) and path or nil) end
  end
  local files = view >= 1 and view < LAST and spread_files(view) or {}
  files[#files + 1] = { url = SURA_FONT_URL, path = SURA_FONT }
  fetch_files(files, function()
    ensure_bin(function(ok)
      if not ok then return finish(false) end
      vim.fn.mkdir(vim.fs.dirname(path), "p")
      local job = { kind = view == 0 and "cover" or view == LAST and "back" or "spread", out = path, w = sz.w, h = sz.h }
      if job.kind == "spread" then job.right, job.left, job.glow = 2 * view - 1, 2 * view, glow end
      vim.system({ BIN }, { stdin = request({ job }) }, function(r)
        vim.schedule(function()
          if r.code ~= 0 then vim.notify("Quran: couldn't draw the mushaf\n" .. (r.stderr or ""), vim.log.levels.ERROR) end
          finish(r.code == 0)
        end)
      end)
    end)
  end)
end

-- Pictures are big (a spread is ~1.7 MB), so the cache is kept small: a verse's glow picture
-- is deleted once the recitation moves on, and on opening, leftover glow pictures, other
-- versions' folders and all but the newest spreads of each window size go.
local KEEP = 80
local function remove_later(path)
  if path then vim.defer_fn(function() os.remove(path) end, 3000) end -- after the terminal has read it
end
local swept = false
local function sweep()
  if swept then return end
  swept = true
  for name, kind in vim.fs.dir(CACHE) do
    if kind == "directory" and name:match("^mushaf%-") and CACHE .. "/" .. name ~= OUT then
      vim.fs.rm(CACHE .. "/" .. name, { recursive = true, force = true })
    end
  end
  if not vim.uv.fs_stat(OUT) then return end
  for size_dir, kind in vim.fs.dir(OUT) do
    if kind == "directory" then
      local dir, plain = OUT .. "/" .. size_dir, {}
      for f in vim.fs.dir(dir) do
        local path = dir .. "/" .. f
        if f:match("^s%d+_") or f:match("%.tmp%.png$") then os.remove(path)
        else
          local st = vim.uv.fs_stat(path)
          plain[#plain + 1] = { path = path, t = st and st.mtime.sec or 0 }
        end
      end
      table.sort(plain, function(a, b) return a.t > b.t end)
      for i = KEEP + 1, #plain do os.remove(plain[i].path) end
    end
  end
end

-- ── The view ──────────────────────────────────────────────────────────────────────
local function ui_ready() return vim.v.vim_did_enter == 1 and #vim.api.nvim_list_uis() > 0 end

-- Fill the window with placeholder cells for the image (once per window size).
local ns = vim.api.nvim_create_namespace("quran_mushaf")
local function layout(sz)
  local key = sz.cols .. "x" .. sz.rows
  if V.layout == key then return end
  V.layout = key
  local buf = V.buf
  local lines = {}
  for r = 1, sz.rows do lines[r] = "" end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local hl = img.hl(ID)
  for r = 1, sz.rows do
    vim.api.nvim_buf_set_extmark(buf, ns, r - 1, 0, { virt_text = { { img.row(r, sz.cols), hl } }, virt_text_win_col = 0 })
  end
  local win = vim.fn.bufwinid(buf)
  if win ~= -1 then vim.api.nvim_win_call(win, function() vim.fn.winrestview({ topline = 1, lnum = 1, col = 0 }) end) end
end

local function put(path, sz)
  V.shown = path
  if ui_ready() then img.show(ID, path, sz.cols, sz.rows) end
end

local function describe(view)
  if view == 0 then return "The cover · h opens the book" end
  if view == LAST then return "The back cover" end
  local r = 2 * view - 1
  local q = data()
  for c = #q.chapters, 1, -1 do
    if verse_page(c, 1) <= r then
      local v1 = q.verses[c][1]
      return ("Pages %d–%d · %s · Juz %s"):format(r, r + 1, q.chapters[c].name, v1 and tonumber(v1.juz) or "")
    end
  end
  return ("Pages %d–%d"):format(r, r + 1)
end

-- Show view (the spread the recitation is on gets its glow), drawing it first if need be. The
-- picture on screen stays until the new one is ready, so turning pages never flashes empty.
local function show(view)
  view = math.max(0, math.min(LAST, view))
  V.view = view
  local sz = size()
  if not sz then return end
  layout(sz)
  local glow = V.glow_view == view and V.glow or nil
  local token = {}
  V.token = token
  local path = picture(view, glow, sz)
  if vim.uv.fs_stat(path) then put(path, sz)
  elseif glow and vim.uv.fs_stat(picture(view, nil, sz)) then put(picture(view, nil, sz), sz) end
  if not Q()._player().session then vim.api.nvim_echo({ { describe(view), "QuranMeta" } }, false, {}) end
  ensure(view, glow, sz, function(p)
    if p and V.token == token and V.shown ~= p then put(p, sz) end
    -- then the neighbours, so the next turn is instant
    for _, n in ipairs({ view + 1, view - 1 }) do
      if n >= 0 and n <= LAST and V.token == token then ensure(n, nil, sz) end
    end
  end)
end

local function turn(d)
  return function()
    local n = vim.v.count1
    show(V.view + d * n)
  end
end

-- the spread where surah c begins, for ]] / [[
local function surah_step(d)
  return function()
    local q = data()
    local r = V.view >= 1 and V.view < LAST and 2 * V.view - 1 or (V.view == 0 and 0 or 605)
    if d > 0 then
      for c = 1, #q.chapters do
        if spread_of(verse_page(c, 1)) > V.view then return show(spread_of(verse_page(c, 1))) end
      end
      show(LAST)
    else
      for c = #q.chapters, 1, -1 do
        if spread_of(verse_page(c, 1)) < V.view and verse_page(c, 1) < r then return show(spread_of(verse_page(c, 1))) end
      end
      show(0)
    end
  end
end

-- The first verse that begins on page p (else the one running onto it).
local function first_verse_on(p)
  local q = data()
  local best_c, best_v = 1, 1
  for c = 1, #q.verses do
    for v = 1, #q.verses[c] do
      local vp = tonumber(q.verses[c][v].page)
      if vp == p then return c, v end
      if vp > p then return best_c, best_v end
      best_c, best_v = c, v
    end
  end
  return best_c, best_v
end

-- ── Recitation ───────────────────────────────────────────────────────────────────
local function key_of(item) return item.basmala and (item.chapter .. ":0") or (item.chapter .. ":" .. item.verse) end
local function view_of(item) return spread_of(verse_page(item.chapter, item.basmala and 1 or item.verse)) end

local hooks = {
  item = function(item)
    if not (V.buf and vim.api.nvim_buf_is_valid(V.buf)) then return end
    local old = V.glow and V.glow_view and size() and picture(V.glow_view, V.glow, size())
    V.glow, V.glow_view = key_of(item), view_of(item)
    show(V.glow_view) -- the pages turn with the recitation
    if old and old ~= picture(V.glow_view, V.glow, size()) then remove_later(old) end
  end,
  ahead = function(item)
    local sz = size()
    if sz then ensure(view_of(item), key_of(item), sz) end
  end,
  stop = function()
    if V.restarting then return end -- a new recitation here takes over the glow
    local sz = size()
    if V.glow and sz then remove_later(picture(V.glow_view, V.glow, sz)) end
    V.glow, V.glow_view = nil, nil
    if V.buf and vim.api.nvim_buf_is_valid(V.buf) and vim.fn.bufwinid(V.buf) ~= -1 then show(V.view) end
  end,
}

local function recite_from(c, v)
  local q = data()
  local items = {}
  for ch = c, #q.chapters do
    local from = ch == c and v or 1
    if from == 1 and ch ~= 1 and ch ~= 9 then items[#items + 1] = { chapter = ch, verse = 0, basmala = true } end
    for vv = from, q.chapters[ch].count do items[#items + 1] = { chapter = ch, verse = vv } end
  end
  V.restarting = true
  Q().recite(items, hooks)
  V.restarting = false
end

local function recite()
  if V.view == LAST then return end
  if V.view == 0 then show(1); return recite_from(1, 1) end
  recite_from(first_verse_on(2 * V.view - 1))
end

-- ── Buffer ───────────────────────────────────────────────────────────────────────
local function close()
  if Q()._player().session and Q()._player().session.hooks == hooks then Q().stop() end
  if V.buf and vim.api.nvim_buf_is_valid(V.buf) then
    if #vim.api.nvim_list_tabpages() > 1 and #vim.api.nvim_tabpage_list_wins(0) == 1 then vim.cmd("tabclose")
    else vim.api.nvim_buf_delete(V.buf, { force = true }) end
  end
end

local function to_reader()
  local c, v = 1, 1
  if V.view >= 1 and V.view < LAST then c, v = first_verse_on(2 * V.view - 1) end
  if V.view == LAST then c, v = 114, 1 end
  close()
  Q().goto(c, v)
end

local function setup_buffer(buf)
  vim.api.nvim_buf_create_user_command(buf, "Home", function()
    close()
    Q().home()
  end, { desc = "Open Quran home" })
  vim.cmd([[cnoreabbrev <buffer> <expr> home getcmdtype() == ':' && getcmdline() ==# 'home' ? 'Home' : 'home']])
  local map = function(lhs, fn, desc) vim.keymap.set("n", lhs, fn, { buffer = buf, desc = desc, nowait = true }) end
  for _, k in ipairs({ "h", "j", "<Left>", "<Down>", "<PageDown>" }) do map(k, turn(1), "Next spread") end
  for _, k in ipairs({ "l", "k", "<Right>", "<Up>", "<PageUp>" }) do map(k, turn(-1), "Previous spread") end
  map("]]", surah_step(1), "Next surah")
  map("[[", surah_step(-1), "Previous surah")
  map("gg", function() show(0) end, "Cover")
  map("G", function() show(LAST) end, "Back cover")
  map("<CR>", recite, "Recite from this spread")
  map("<Space>", function() Q().toggle_pause() end, "Pause / resume reciting")
  map("s", function() Q().stop() end, "Stop reciting")
  map("<Esc>", function() Q().stop() end, "Stop reciting")
  map("m", to_reader, "This place in the reader")
  map("q", close, "Close the mushaf")
  for _, k in ipairs({ "<LeftMouse>", "<ScrollWheelUp>", "<ScrollWheelDown>" }) do map(k, "<Nop>", "") end

  local g = vim.api.nvim_create_augroup("quran_mushaf", { clear = true })
  local function reshow() img.forget(ID); V.shown = nil; vim.schedule(function() show(V.view) end) end
  vim.api.nvim_create_autocmd({ "VimResume", "FocusGained", "VimResized", "WinResized" }, { group = g, callback = function()
    if vim.fn.bufwinid(buf) ~= -1 then V.layout = nil; reshow() end
  end })
  vim.api.nvim_create_autocmd("UIEnter", { group = g, callback = function() vim.defer_fn(reshow, 100) end })
  vim.api.nvim_create_autocmd("BufWinEnter", { group = g, buffer = buf, callback = function() V.layout = nil; reshow() end })
  vim.api.nvim_create_autocmd("BufWipeout", { group = g, buffer = buf, callback = function()
    local p = Q()._player()
    if p.session and p.session.hooks == hooks then Q().stop() end
    V.buf, V.shown, V.layout = nil, nil, nil
  end })
  -- no cursor block or statusline over the book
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

-- Open the mushaf at `page` (nil: the cover).
function M.open(page)
  if not img.supported() then
    return vim.notify("Quran: the mushaf needs a terminal that shows images (Ghostty, Kitty)", vim.log.levels.WARN)
  end
  Q().set_hl()
  sweep()
  if V.buf and vim.api.nvim_buf_is_valid(V.buf) then
    local win = vim.fn.bufwinid(V.buf)
    if win ~= -1 then vim.api.nvim_set_current_win(win) else vim.cmd("tab sbuffer " .. V.buf) end
  else
    local cur = vim.api.nvim_get_current_buf()
    local empty = vim.api.nvim_buf_get_name(cur) == "" and not vim.bo[cur].modified and vim.bo[cur].buftype == ""
      and vim.api.nvim_buf_line_count(cur) == 1 and vim.api.nvim_buf_get_lines(cur, 0, 1, false)[1] == ""
    vim.cmd(empty and "enew" or "tabnew")
    V.buf = vim.api.nvim_get_current_buf()
    local bo = vim.bo[V.buf]
    bo.buftype, bo.bufhidden, bo.swapfile, bo.filetype = "nofile", "wipe", false, "quran"
    vim.api.nvim_buf_set_name(V.buf, "quran://mushaf")
    setup_buffer(V.buf)
  end
  local wo = vim.wo[0][0]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, "no", "0"
  wo.wrap, wo.list, wo.cursorline, wo.spell, wo.colorcolumn, wo.statuscolumn = false, false, false, false, "", ""
  wo.scrolloff = 0
  wo.winhighlight = "Normal:QuranNormal,NormalNC:QuranNormal,EndOfBuffer:QuranNormal"
  V.layout = nil
  show(page and spread_of(page) or 0)
end

M._show, M._recite_from, M._picture, M._size = show, recite_from, picture, size
return M
