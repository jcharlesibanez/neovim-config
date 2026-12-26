-- Typeset verse images for :Quran (rose/quran.lua).
--
-- Terminal cells can't do justice to Arabic, so in Ghostty/kitty each verse is typeset by
-- CoreText (native/quran_render.swift: Charter for the English, Geeza Pro for the Arabic), or on
-- Linux by Pango (native/quran_render.py, same jobs in, same output), into
-- a PNG exactly N terminal cells tall, and drawn with the kitty graphics protocol's Unicode
-- placeholders: the buffer row holds placeholder cells whose text colour is the image number.
-- Scrolling, cursor movement and highlights all keep working because it's still just text.
local M = {}

local CONFIG = vim.fn.stdpath("config")
local SRC = CONFIG .. "/native/quran_render.swift"
local CACHE = vim.fn.stdpath("cache") .. "/quran"
local BIN = CACHE .. "/quran_render"
local PY = CONFIG .. "/native/quran_render.py"
local MAC = vim.fn.has("mac") == 1
local VERSION = "v21" -- bump to throw away cached images after changing the typesetting

M.style = {
  color = "#ff0000", dim = "#b30000",
  glow = 0.45, glow_alpha = 0.85, -- the recited verse's glow: blur radius in cells, strength
  en_font = "Palatino-Roman", en_bold = "Palatino-Bold", ar_font = "KFGQPCHAFSUthmanicScript-Regula", bism_font = "Damascus",
  en_scale = 1.4, ar_scale = 2.0, -- font size as a multiple of the terminal's cell height
  glyph_scale = 1.15, glyph_line = 1.12, -- quran.com's page fonts (QCF V2), relative to ar_scale
}
-- quran.com's Arabic font (King Fahd Complex, Uthmanic Hafs v18), loaded per run by the renderer.
local FONTS = { CONFIG .. "/assets/quran/fonts/UthmanicHafs1Ver18.ttf" }

local PLACEHOLDER = vim.fn.nr2char(0x10EEEE)
-- stylua: ignore
local DIACRITICS = vim.split("0305,030D,030E,0310,0312,033D,033E,033F,0346,034A,034B,034C,0350,0351,0352,0357,035B,0363,0364,0365,0366,0367,0368,0369,036A,036B,036C,036D,036E,036F,0483,0484,0485,0486,0487,0592,0593,0594,0595,0597,0598,0599,059C,059D,059E,059F,05A0,05A1,05A8,05A9,05AB,05AC,05AF,05C4,0610,0611,0612,0613,0614,0615,0616,0617,0657,0658,0659,065A,065B,065D,065E,06D6,06D7,06D8,06D9,06DA,06DB,06DC,06DF,06E0,06E1,06E2,06E4,06E7,06E8,06EB,06EC,0730,0732,0733,0735,0736,073A,073D,073F,0740,0741,0743,0745,0747,0749,074A,07EB,07EC,07ED,07EE,07EF,07F0,07F1,07F3,0816,0817,0818,0819,081B,081C,081D,081E,081F,0820,0821,0822,0823,0825,0826,0827,0829,082A,082B,082C,082D,0951,0953,0954,0F82,0F83,0F86,0F87,135D,135E,135F,17DD,193A,1A17,1A75,1A76,1A77,1A78,1A79,1A7A,1A7B,1A7C,1B6B,1B6D,1B6E,1B6F,1B70,1B71,1B72,1B73,1CD0,1CD1,1CD2,1CDA,1CDB,1CE0,1DC0,1DC1,1DC3,1DC4,1DC5,1DC6,1DC7,1DC8,1DC9,1DCB,1DCC,1DD1,1DD2,1DD3,1DD4,1DD5,1DD6,1DD7,1DD8,1DD9,1DDA,1DDB,1DDC,1DDD,1DDE,1DDF,1DE0,1DE1,1DE2,1DE3,1DE4,1DE5,1DE6,1DFE,20D0,20D1,20D4,20D5,20D6,20D7,20DB,20DC,20E1,20E7,20E9,20F0,2CEF,2CF0,2CF1,2DE0,2DE1,2DE2,2DE3,2DE4,2DE5,2DE6,2DE7,2DE8,2DE9,2DEA,2DEB,2DEC,2DED,2DEE,2DEF,2DF0,2DF1,2DF2,2DF3,2DF4,2DF5,2DF6,2DF7,2DF8,2DF9,2DFA,2DFB,2DFC,2DFD,2DFE,2DFF,A66F,A67C,A67D,A6F0,A6F1,A8E0,A8E1,A8E2,A8E3,A8E4,A8E5,A8E6,A8E7,A8E8,A8E9,A8EA,A8EB,A8EC,A8ED,A8EE,A8EF,A8F0,A8F1,AAB0,AAB2,AAB3,AAB7,AAB8,AABE,AABF,AAC1,FE20,FE21,FE22,FE23,FE24,FE25,FE26,10A0F,10A38,1D185,1D186,1D187,1D188,1D189,1D1AA,1D1AB,1D1AC,1D1AD,1D242,1D243,1D244", ",")
local mark = setmetatable({}, { __index = function(t, i)
  t[i] = vim.fn.nr2char(tonumber(DIACRITICS[i], 16)); return t[i]
end })

-- Can this machine typeset? macOS compiles the Swift renderer; Linux runs the Python one.
local typesetter
local function has_typesetter()
  if typesetter == nil then
    if MAC then
      typesetter = vim.fn.executable("swiftc") == 1
    else
      local check = 'import cairo, gi, PIL; gi.require_version("PangoCairo", "1.0")'
      typesetter = vim.fn.executable("python3") == 1 and vim.system({ "python3", "-I", "-c", check }):wait().code == 0
    end
  end
  return typesetter
end

-- Can this terminal draw placeholder images?
function M.supported()
  if vim.env.QURAN_TEXT then return false end
  if not (Snacks and Snacks.image) then return false end
  local ok, env = pcall(function() return Snacks.image.terminal.env() end)
  return ok and env and env.placeholders == true and has_typesetter()
end

function M.cell()
  local s = Snacks.image.terminal.size()
  return s.cell_width, s.cell_height
end

local function stale(bin, src)
  local b, s = vim.uv.fs_stat(bin), vim.uv.fs_stat(src)
  return not b or (s and s.mtime.sec > b.mtime.sec)
end

-- Compile the renderer if it's missing or older than its source.
local function ensure_bin(cb)
  if not MAC then return cb(true) end
  if not stale(BIN, SRC) then return cb(true) end
  vim.fn.mkdir(CACHE, "p")
  vim.notify("Quran: building the verse typesetter (one time)…")
  vim.system({ "swiftc", "-O", "-o", BIN, SRC }, {}, function(r)
    vim.schedule(function()
      if r.code ~= 0 then vim.notify("Quran: couldn't build renderer\n" .. (r.stderr or ""), vim.log.levels.ERROR) end
      cb(r.code == 0)
    end)
  end)
end

-- Typeset `jobs` (those whose PNG isn't cached yet), then cb(rows_by_out).
local manifests = {}
local function manifest_path(dir) return dir .. "/rows.json" end
local function read_manifest(dir)
  if manifests[dir] then return manifests[dir] end
  local f = io.open(manifest_path(dir), "r")
  local m = f and vim.json.decode(f:read("*a")) or {}
  if f then f:close() end
  manifests[dir] = m
  return m
end

-- Images from older typesetting versions are never used again: remove them once per session.
local swept = false
local function sweep()
  if swept then return end
  swept = true
  for name, kind in vim.fs.dir(CACHE) do
    if kind == "directory" and name:match("^img%-") and name ~= "img-" .. VERSION then
      vim.fs.rm(CACHE .. "/" .. name, { recursive = true, force = true })
    end
  end
end

function M.typeset(dir, jobs, cb)
  sweep()
  vim.fn.mkdir(dir, "p")
  local m = read_manifest(dir)
  local todo = vim.tbl_filter(function(j) return not (m[j.out] and vim.uv.fs_stat(j.out)) end, jobs)
  if #todo == 0 then return cb(m) end
  ensure_bin(function(ok)
    if not ok then return cb(nil) end
    vim.system(vim.list_extend(MAC and { BIN } or { "python3", "-I", PY }, FONTS), { stdin = vim.json.encode(todo) }, function(r)
      vim.schedule(function()
        if r.code ~= 0 then
          vim.notify("Quran: typesetting failed\n" .. (r.stderr or ""), vim.log.levels.ERROR)
          return cb(nil)
        end
        for line in (r.stdout or ""):gmatch("[^\n]+") do
          local rows, out = line:match("^(%d+)\t(.+)$")
          if rows then m[out] = tonumber(rows) end
        end
        local f = io.open(manifest_path(dir), "w")
        if f then f:write(vim.json.encode(m)); f:close() end
        cb(m)
      end)
    end)
  end)
end

function M.dir(width_px, cell_h)
  return ("%s/img-%s/%dx%d"):format(CACHE, VERSION, width_px, math.floor(cell_h * 100))
end

-- ── Showing images ───────────────────────────────────────────────────────────
local sent = {} -- image id -> "path cols rows" last sent to the terminal

-- Upload an image (by file path: nothing big goes through the pty) and give it a virtual
-- placement of cols×rows cells, which the placeholder cells then show.
function M.show(id, path, cols, rows)
  local key = ("%s %d %d"):format(path, cols, rows)
  if sent[id] == key then return end
  sent[id] = key
  local term = Snacks.image.terminal
  term.request({ a = "t", t = "f", f = 100, i = id, data = Snacks.util.base64(path) })
  term.request({ a = "p", U = 1, i = id, p = 1, c = cols, r = rows, C = 1 })
end

function M.forget(id)
  if id then sent[id] = nil else sent = {} end
end

-- Highlight group whose colour names image `id`.
function M.hl(id)
  local name = "QuranImg" .. id
  vim.api.nvim_set_hl(0, name, { fg = id, sp = 1, nocombine = true })
  return name
end

-- Placeholder text for row r (1-based) of an image `cols` wide.
function M.row(r, cols)
  local t = {}
  local rm = mark[r]
  -- There are only so many column marks (297). A cell without one takes the column after its left
  -- neighbour's, which covers wider images.
  for c = 1, cols do t[c] = PLACEHOLDER .. rm .. (c <= #DIACRITICS and mark[c] or "") end
  return table.concat(t)
end

return M
