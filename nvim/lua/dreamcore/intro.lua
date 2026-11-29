-- v3 Lambda's startup animation, after Apple's liquid-glass "welcome": "λambda" is written
-- across the screen in one stroke of clear glass, catches a glint, and melts away.
-- Any key skips it (mouse movement doesn't). vim.g.lambda_intro = false turns it off;
-- :Lambda plays it again.
--
-- Three versions:
--   * not Ghostty: the config doesn't open; see M.lock below.
--   * Ghostty: the real thing. Your editor text fades out, leaving Ghostty's own
--     frosted background (the desktop behind it, blurred), and a pre-rendered animation
--     (assets/lambda, made by scripts/lambda_intro/render.py) plays over it as images.
--   * Ghostty that can't show images here (e.g. over ssh): the same idea drawn with characters. The screen is treated as
--     pixels, two per cell (the top and bottom half of '▀', each with its own color); the
--     frost is a Gaussian blur of how bright each cell was (read with nvim__inspect_cell);
--     the letters are a distance field around the pen path, shaded like a glass tube and
--     supersampled 3×3. Colors are 64 grays with a hint of blue, dithered against banding.
local M = {}
local api = vim.api
local floor, sqrt, abs, max, min = math.floor, math.sqrt, math.abs, math.max, math.min

local has_ffi, ffi = pcall(require, 'ffi')
local function floats(n, init)
  local a
  if has_ffi then a = ffi.new('float[?]', n) else a = {} end
  if init ~= 0 or not has_ffi then for i = 0, n - 1 do a[i] = init end end
  return a
end

-- ------------------------------------------------------------------------- timing (ms)
local T = {
  frost = { 0, 900 },        -- haze fades in; the blur deepens in three steps
  write = { 800, 3700 },     -- the main stroke
  leg = { 3700, 4000 },      -- λ's short leg
  shine = { 3950, 4750 },    -- a glint runs along the letters
  out = { 4700, 5400 },      -- everything melts away, the blur clearing as it goes
}
local TOTAL = 5400
local TICK = 16

-- ------------------------------------------------------------------------- look
local BLURS = { 1.1, 2.1, 3.3 }  -- Gaussian sigma (pixels) for each frost step
local BASE, GAIN = 0.13, 0.5     -- haze brightness, and how much your text brightens it
local SS = 3                     -- supersampling per pixel side for the glass

local LEVELS = 64
local BAYER = { [0] = { [0] = 0, 8, 2, 10 }, { [0] = 12, 4, 14, 6 }, { [0] = 3, 11, 1, 9 }, { [0] = 15, 7, 13, 5 } }

local function level_hex(l)
  local v = l / (LEVELS - 1)
  local g = floor(v * 255 + 0.5)
  local b = min(255, floor(v * 255 * 1.025 + 4 * v + 0.5)) -- a touch cool, like glass
  return ('#%02x%02x%02x'):format(g, g, b)
end

local defined = {}
local function pair_hl(t, b)
  local name = t == b and ('LambdaPx' .. t) or ('LambdaPx' .. t .. '_' .. b)
  if not defined[name] then
    if t == b then api.nvim_set_hl(0, name, { bg = level_hex(t) })
    else api.nvim_set_hl(0, name, { fg = level_hex(t), bg = level_hex(b) }) end
    defined[name] = true
  end
  return name
end

-- ------------------------------------------------------------------------- the handwriting
-- Pen path in letter units: baseline y = 0, x-height 1, ascenders 2. Each list is one pen
-- stroke through these points (smoothed with a Catmull-Rom spline). Cusps are repeated
-- points, so the pen turns sharply there.
-- the entry rises up the left and over the top to the top right, turns back, and goes round
-- counter-clockwise (retracing the top, as a pen does) to close the bowl
local function bowl(x)
  return {
    { x + 0.02, 0.48 }, { x + 0.13, 0.86 }, { x + 0.33, 0.99 }, { x + 0.52, 0.9 }, { x + 0.52, 0.9 },
    { x + 0.32, 0.98 }, { x + 0.12, 0.86 }, { x + 0.01, 0.52 }, { x + 0.06, 0.12 },
    { x + 0.25, 0.0 }, { x + 0.43, 0.12 }, { x + 0.54, 0.5 },
  }
end

local function a_at(x) -- a cursive "a": the bowl, then the stem
  local p = bowl(x)
  for _, q in ipairs({ { x + 0.58, 0.97 }, { x + 0.58, 0.97 }, { x + 0.56, 0.45 }, { x + 0.58, 0.1 },
    { x + 0.68, 0.0 }, { x + 0.82, 0.12 } }) do p[#p + 1] = q end
  return p
end

local function d_at(x) -- after b's exit tick: no climb from the baseline, straight over the top
  local p = bowl(x)
  table.remove(p, 1)
  for _, q in ipairs({ { x + 0.6, 1.4 }, { x + 0.62, 2.0 }, { x + 0.62, 2.0 }, { x + 0.6, 1.0 },
    { x + 0.58, 0.3 }, { x + 0.66, 0.02 }, { x + 0.8, 0.15 } }) do p[#p + 1] = q end
  return p
end

local SHIFT = 0.3 -- room for λ's wide legs

local function stroke_main()
  local p = {
    -- λ: a little lead-in hook, then the long leg from top-left down to bottom-right
    { -0.06, 1.84 }, { 0.04, 2.0 }, { 0.22, 1.97 }, { 0.42, 1.58 }, { 0.62, 1.05 }, { 0.82, 0.5 },
    { 1.0, 0.12 }, { 1.14, 0.0 }, { 1.28, 0.1 }, { 1.4, 0.28 },
  }
  local rest = a_at(1.45)                                                  -- a
  for _, q in ipairs({                                                     -- m
    { 2.38, 0.6 }, { 2.42, 0.95 }, { 2.42, 0.95 }, { 2.42, 0.0 }, { 2.42, 0.0 },
    { 2.47, 0.6 }, { 2.6, 0.95 }, { 2.73, 0.8 }, { 2.76, 0.0 }, { 2.76, 0.0 },
    { 2.81, 0.6 }, { 2.94, 0.95 }, { 3.07, 0.8 }, { 3.09, 0.25 }, { 3.15, 0.02 }, { 3.28, 0.12 },
  }) do rest[#rest + 1] = q end
  for _, q in ipairs({                                                     -- b
    { 3.42, 0.62 }, { 3.55, 1.4 }, { 3.58, 1.88 }, { 3.5, 2.05 }, { 3.4, 1.85 }, { 3.38, 1.2 },
    { 3.38, 0.45 }, { 3.42, 0.05 }, { 3.62, 0.0 }, { 3.82, 0.25 }, { 3.82, 0.65 }, { 3.66, 0.86 },
    { 3.48, 0.72 }, { 3.66, 0.66 }, { 3.9, 0.74 },
  }) do rest[#rest + 1] = q end
  for _, q in ipairs(d_at(3.92)) do rest[#rest + 1] = q end               -- d
  local tail = a_at(4.78)                                                  -- a, with a flourish
  tail[#tail] = { 5.58, 0.1 }
  tail[#tail + 1] = { 5.76, 0.28 }
  for _, q in ipairs(tail) do rest[#rest + 1] = q end
  for _, q in ipairs(rest) do p[#p + 1] = { q[1] + SHIFT, q[2] } end
  return p
end

local LEG = { { 0.62, 1.05 }, { 0.42, 0.62 }, { 0.2, 0.22 }, { -0.02, 0.0 } }
local UNITS_W, UNITS_H, SLANT = 6.21, 2.15, 0.22

local function catmull(pts, step)
  local out = {}
  local n = #pts
  for i = 1, n - 1 do
    local p0, p1, p2, p3 = pts[max(1, i - 1)], pts[i], pts[i + 1], pts[min(n, i + 2)]
    local dist = sqrt((p2[1] - p1[1]) ^ 2 + (p2[2] - p1[2]) ^ 2)
    local k = max(1, math.ceil(dist / step))
    for j = 0, k - 1 do
      local t = j / k
      local t2, t3 = t * t, t * t * t
      local function f(a, b, c, d)
        return 0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
      end
      out[#out + 1] = { f(p0[1], p1[1], p2[1], p3[1]), f(p0[2], p1[2], p2[2], p3[2]) }
    end
  end
  out[#out + 1] = pts[n]
  return out
end

-- ------------------------------------------------------------------------- easing
local function ease_out(t) return 1 - (1 - t) ^ 3 end
local function ease_in_out(t) return t < 0.5 and 4 * t ^ 3 or 1 - (-2 * t + 2) ^ 3 / 2 end
local function ease_sine(t) return 0.5 - 0.5 * math.cos(math.pi * t) end
local function clamp(t) return t < 0 and 0 or t > 1 and 1 or t end
local function phase(name, t) local p = T[name]; return clamp((t - p[1]) / (p[2] - p[1])) end

-- ------------------------------------------------------------------------- reading the screen
local function luminance(rgb)
  local r, g, b = bit.band(bit.rshift(rgb, 16), 255), bit.band(bit.rshift(rgb, 8), 255), bit.band(rgb, 255)
  return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
end

local function codepoint(s)
  local c1 = s:byte(1) or 32
  if c1 < 0x80 then return c1 end
  if c1 < 0xE0 then return (c1 % 0x20) * 64 + (s:byte(2) or 0) % 64 end
  if c1 < 0xF0 then return ((c1 % 0x10) * 64 + (s:byte(2) or 0) % 64) * 64 + (s:byte(3) or 0) % 64 end
  return 0x10000
end

-- How much of the top / bottom half of a cell a character covers with ink.
local function coverage(s)
  if s == ' ' or s == '' then return 0, 0 end
  local cp = codepoint(s)
  if cp == 0x2580 then return 1, 0 end
  if cp == 0x2584 then return 0, 1 end
  if cp >= 0x2588 and cp <= 0x258F then return 1, 1 end
  if cp >= 0x2591 and cp <= 0x2593 then local k = (cp - 0x2590) * 0.25; return k, k end
  if cp >= 0x2500 and cp <= 0x257F then return 0.14, 0.14 end -- box lines
  if cp >= 0x2800 and cp <= 0x28FF then return 0.18, 0.18 end -- braille
  return 0.24, 0.3                                              -- letters
end

-- ------------------------------------------------------------------------- the cursor
-- During the animation the real cursor is hidden, so it can't jump around (or leave a trail
-- through Ghostty's cursor shader). A copy of it is drawn into the effect instead, so it
-- blurs and fades with everything else, and the real one comes back exactly where it was.
-- (Neovim hides the terminal cursor when its highlight has blend = 100.)
local saved_guicursor = nil
local function hide_cursor()
  if saved_guicursor ~= nil then return end
  saved_guicursor = vim.o.guicursor
  api.nvim_set_hl(0, 'LambdaHiddenCursor', { blend = 100, nocombine = true })
  vim.o.guicursor = 'a:LambdaHiddenCursor'
end
local function show_cursor()
  if saved_guicursor == nil then return end
  vim.o.guicursor = saved_guicursor
  saved_guicursor = nil
end

-- Where the cursor is on screen (0-based), its shape and its color; nil if it isn't showing.
local function cursor_info()
  local win = api.nvim_get_current_win()
  local cur = api.nvim_win_get_cursor(win)
  local ok, pos = pcall(vim.fn.screenpos, win, cur[1], cur[2] + 1)
  if not ok or type(pos) ~= 'table' or (pos.row or 0) == 0 then return nil end
  local mode = api.nvim_get_mode().mode:sub(1, 1)
  local bar = mode == 'i' or mode == 't'
  local function color(name)
    local h = api.nvim_get_hl(0, { name = name, link = false })
    return h.bg or (h.reverse and h.fg) or nil
  end
  local normal = api.nvim_get_hl(0, { name = 'Normal', link = false })
  return {
    row = pos.row - 1, col = pos.col - 1, bar = bar,
    color = color(bar and 'CursorInsert' or 'Cursor') or color('Cursor') or normal.fg or 0xffffff,
  }
end

-- Brightness of every pixel of the screen as it is now (before any blur), cursor included.
local function read_screen(cols, rows, cursor)
  local W, H = cols, rows * 2
  local pix = floats(W * H, 0)
  local normal = api.nvim_get_hl(0, { name = 'Normal', link = false })
  local nfg = normal.fg and luminance(normal.fg) or 0.85
  local nbg = normal.bg and luminance(normal.bg) or 0.0
  local inspect = pcall(api.nvim__inspect_cell, 1, 0, 0)
  for r = 0, rows - 1 do
    for c = 0, cols - 1 do
      local text, fg, bg = ' ', nfg, nbg
      if inspect then
        local ok, cell = pcall(api.nvim__inspect_cell, 1, r, c)
        if ok and cell then
          text = cell[1] or ' '
          local a = cell[2] or {}
          if a.foreground then fg = luminance(a.foreground) end
          if a.background then bg = luminance(a.background) end
          if a.reverse then fg, bg = bg, fg end
        end
      else
        local code = vim.fn.screenchar(r + 1, c + 1)
        text = (code > 32) and vim.fn.nr2char(code) or ' '
      end
      local ct, cb = coverage(text)
      pix[(2 * r) * W + c] = bg + (fg - bg) * ct
      pix[(2 * r + 1) * W + c] = bg + (fg - bg) * cb
    end
  end
  if cursor and cursor.row < rows and cursor.col < cols then
    local L, k = luminance(cursor.color), cursor.bar and 0.3 or 1
    for half = 0, 1 do
      local i = (2 * cursor.row + half) * W + cursor.col
      pix[i] = pix[i] + (L - pix[i]) * k
    end
  end
  return pix
end

local function gaussian(src, W, H, sigma)
  local rad = math.ceil(sigma * 2.6)
  local k, sum = {}, 0
  for i = -rad, rad do k[i] = math.exp(-(i * i) / (2 * sigma * sigma)); sum = sum + k[i] end
  for i = -rad, rad do k[i] = k[i] / sum end
  local tmp, out = floats(W * H, 0), floats(W * H, 0)
  for y = 0, H - 1 do
    local row = y * W
    for x = 0, W - 1 do
      local s = 0
      for i = -rad, rad do
        local xx = x + i
        if xx < 0 then xx = 0 elseif xx >= W then xx = W - 1 end
        s = s + src[row + xx] * k[i]
      end
      tmp[row + x] = s
    end
  end
  for y = 0, H - 1 do
    for x = 0, W - 1 do
      local s = 0
      for i = -rad, rad do
        local yy = y + i
        if yy < 0 then yy = 0 elseif yy >= H then yy = H - 1 end
        s = s + tmp[yy * W + x] * k[i]
      end
      out[y * W + x] = s
    end
  end
  return out
end

-- The haze at one blur step: soft gray, a little brighter where text was, a little darker
-- toward the corners.
local function frost(pix, W, H, sigma)
  local b = gaussian(pix, W, H, sigma)
  for y = 0, H - 1 do
    local vy = (y / H - 0.5) ^ 2
    for x = 0, W - 1 do
      local i = y * W + x
      b[i] = BASE + GAIN * b[i] - 0.09 * ((x / W - 0.5) ^ 2 + vy)
    end
  end
  return b
end

-- ------------------------------------------------------------------------- the scene
local function new_scene(cols, rows, cursor)
  local W, H = cols, rows * 2
  local S = { cols = cols, rows = rows, W = W, H = H }
  local raw = read_screen(cols, rows, cursor)
  S.frosts = {}
  for i, sigma in ipairs(BLURS) do S.frosts[i] = frost(raw, W, H, sigma) end
  S.stage = 0
  S.px = {} -- pixel levels, 0-based flat
  S.dirty = {}

  -- letters: as large as fits, centered a little above the middle
  local scale = min(W * 0.7 / (UNITS_W + SLANT * UNITS_H), H * 0.44 / UNITS_H)
  local R = max(1.35, scale * 0.13) -- tube radius in pixels
  local tw, th = (UNITS_W + SLANT * UNITS_H) * scale, UNITS_H * scale
  local ox, oy = (W - tw) / 2, (H - th) / 2 - H * 0.03
  S.R = R
  local function place(pts)
    local out = {}
    for _, q in ipairs(catmull(pts, 0.4 / (scale * SS))) do
      out[#out + 1] = { ox + (q[1] + 0.1 + q[2] * SLANT) * scale, oy + (UNITS_H - q[2] - 0.05) * scale }
    end
    return out
  end
  S.main, S.leg = place(stroke_main()), place(LEG)
  S.drawn_main, S.drawn_leg = 0, 0

  -- distance field around the pen path, at SS× resolution over the letters' box
  local margin = math.ceil(R * 3) + 2
  S.gx0, S.gy0 = max(0, floor(ox) - margin), max(0, floor(oy) - margin)
  S.gx1, S.gy1 = min(W - 1, math.ceil(ox + tw) + margin), min(H - 1, math.ceil(oy + th) + margin)
  S.GW, S.GH = (S.gx1 - S.gx0 + 1) * SS, (S.gy1 - S.gy0 + 1) * SS
  S.d2 = floats(S.GW * S.GH, 1e9) -- squared distance to the nearest pen point
  S.vx = floats(S.GW * S.GH, 0)   -- and the offset from it (for the tube's surface normal)
  S.vy = floats(S.GW * S.GH, 0)
  S.touched = {}                  -- pixels near ink: the only ones that need shading
  return S
end

-- Press the pen down at pixel (px, py). Returns the pixel box it affected.
local function stamp(S, px, py)
  local RS = S.R * SS
  local reach = RS * 2.4
  local gxf, gyf = (px - S.gx0) * SS - 0.5, (py - S.gy0) * SS - 0.5
  local i0, i1 = max(0, floor(gxf - reach)), min(S.GW - 1, math.ceil(gxf + reach))
  local j0, j1 = max(0, floor(gyf - reach)), min(S.GH - 1, math.ceil(gyf + reach))
  local r2 = reach * reach
  local d2, vx, vy, GW = S.d2, S.vx, S.vy, S.GW
  for j = j0, j1 do
    local dy = j - gyf
    local row = j * GW
    for i = i0, i1 do
      local dx = i - gxf
      local dd = dx * dx + dy * dy
      if dd < r2 and dd < d2[row + i] then
        d2[row + i], vx[row + i], vy[row + i] = dd, dx, dy
      end
    end
  end
  local x0, x1 = S.gx0 + floor(i0 / SS), S.gx0 + floor(i1 / SS)
  local y0, y1 = S.gy0 + floor(j0 / SS), S.gy0 + floor(j1 / SS)
  for y = y0, y1 do
    local tr = S.touched[y]
    if not tr then tr = {}; S.touched[y] = tr end
    for x = x0, x1 do tr[x] = true end
  end
  return x0, y0, x1, y1
end

-- lights, as half vectors (light + view): key light from the top left, soft fill from the
-- bottom right (glass picks up light on both rims)
local function norm(x, y, z) local l = sqrt(x * x + y * y + z * z); return x / l, y / l, z / l end
local H1X, H1Y, H1Z = norm(-0.45, -0.8, 1.55)
local H2X, H2Y, H2Z = norm(0.5, 0.75, 1.4)

local function bg_at(S, x, y)
  if x < 0 then x = 0 elseif x >= S.W then x = S.W - 1 end
  if y < 0 then y = 0 elseif y >= S.H then y = S.H - 1 end
  return S.frosts[S.stage][y * S.W + x]
end

-- Brightness of one pixel of the letters (or of the haze around them, with its shadow).
local function shade(S, x, y, glint)
  local RS = S.R * SS
  local RS2 = RS * RS
  local shadow_off = floor(S.R * 0.9 * SS + 0.5)
  local shadow_r = RS * 1.9
  local acc, inked = 0, 0
  local bgv = bg_at(S, x, y)
  for sj = 0, SS - 1 do
    local gj = (y - S.gy0) * SS + sj
    for si = 0, SS - 1 do
      local gi = (x - S.gx0) * SS + si
      local idx = gj * S.GW + gi
      local dd = S.d2[idx]
      local L
      if dd <= RS2 then
        local d = sqrt(dd)
        local t = d / RS
        local ux, uy = 0, 0
        if d > 1e-6 then ux, uy = S.vx[idx] / d * t, S.vy[idx] / d * t end
        local uz = sqrt(max(0, 1 - t * t))
        -- the haze seen through the tube: pulled across it, like a lens
        local b = bg_at(S, floor(x - ux * S.R * 1.8 + 0.5), floor(y - uy * S.R * 1.8 + 0.5))
        L = 0.04 + 0.92 * b                                -- clear: mostly the haze behind
        local rim = (t - 0.5) / 0.5
        if rim > 0 then L = L + 0.42 * rim * rim end        -- bright edges, like light caught in glass
        local s1 = ux * H1X + uy * H1Y + uz * H1Z
        if s1 > 0 then L = L + 0.85 * s1 ^ 9 end            -- highlight along the top
        local s2 = ux * H2X + uy * H2Y + uz * H2Z
        if s2 > 0 then L = L + 0.2 * s2 ^ 8 end             -- soft light on the lower rim
        if glint then
          local g = abs(x - glint.x + (y - glint.y) * 0.35) / glint.w
          if g < 1 then L = L + 0.35 * (1 - g) ^ 2 end
        end
      else
        L = bgv
        local sg = gj - shadow_off                         -- ink above this point casts a shadow
        if sg >= 0 then
          local ds = S.d2[sg * S.GW + gi]
          if ds < shadow_r * shadow_r then
            local k = 1 - sqrt(ds) / shadow_r
            L = L * (1 - 0.55 * k * k)
          end
        end
      end
      acc = acc + L
      if dd <= RS2 then inked = inked + 1 end
    end
  end
  -- glass isn't dithered (it would stripe the shading); the haze is
  return acc / (SS * SS), inked > 0
end

local function quant(L, x, y, smooth)
  local l = floor(L * (LEVELS - 1) + (smooth and 0.5 or BAYER[y % 4][x % 4] / 16))
  return l < 0 and 0 or l >= LEVELS and LEVELS - 1 or l
end

local function mark_row(S, y) S.dirty[floor(y / 2)] = true end

-- Recompute pixels in a box: haze, or shaded glass where there's ink nearby.
local function compose(S, x0, y0, x1, y1, glint)
  x0, y0, x1, y1 = max(0, x0), max(0, y0), min(S.W - 1, x1), min(S.H - 1, y1)
  for y = y0, y1 do
    local tr = S.touched[y]
    for x = x0, x1 do
      local L, smooth
      if tr and tr[x] and x >= S.gx0 and x <= S.gx1 and y >= S.gy0 and y <= S.gy1 then
        L, smooth = shade(S, x, y, glint)
      else
        L = S.frosts[S.stage][y * S.W + x]
      end
      S.px[y * S.W + x] = quant(L, x, y, smooth)
    end
    mark_row(S, y)
  end
end

local function set_stage(S, stage)
  if S.stage == stage then return end
  S.stage = stage
  compose(S, 0, 0, S.W - 1, S.H - 1)
end

-- ------------------------------------------------------------------------- play
local playing = nil

-- ------------------------------------------------------------------------- the real thing
-- In Ghostty and kitty the glass lettering is a pre-rendered animation (transparent PNGs in
-- assets/lambda, made by scripts/lambda_intro/render.py), drawn with the kitty graphics
-- protocol's Unicode placeholders. Your editor text fades away so what's left is Ghostty's
-- own frosted background (the desktop, blurred), the glass word is written over it, then
-- the editor fades back. Only a few frames are in the terminal at a time: each is uploaded
-- just before it's needed into one of SLOTS image numbers, and shown by changing the
-- placeholders' color (the image number) — the same trick as the Codex badge.
local ASSETS = vim.fn.stdpath('config') .. '/assets/lambda/'
local IMG_BASE = 0x1A0000
local SLOTS = 4
local FADE_OUT, IMG_START, FADE_IN = 550, 500, 450 -- ms
local PLACEHOLDER = vim.fn.nr2char(0x10EEEE)
-- Row/column diacritics for placeholders (the kitty spec's table).
local DIACRITICS = vim.split('0305,030D,030E,0310,0312,033D,033E,033F,0346,034A,034B,034C,0350,0351,0352,0357,035B,0363,0364,0365,0366,0367,0368,0369,036A,036B,036C,036D,036E,036F,0483,0484,0485,0486,0487,0592,0593,0594,0595,0597,0598,0599,059C,059D,059E,059F,05A0,05A1,05A8,05A9,05AB,05AC,05AF,05C4,0610,0611,0612,0613,0614,0615,0616,0617,0657,0658,0659,065A,065B,065D,065E,06D6,06D7,06D8,06D9,06DA,06DB,06DC,06DF,06E0,06E1,06E2,06E4,06E7,06E8,06EB,06EC,0730,0732,0733,0735,0736,073A,073D,073F,0740,0741,0743,0745,0747,0749,074A,07EB,07EC,07ED,07EE,07EF,07F0,07F1,07F3,0816,0817,0818,0819,081B,081C,081D,081E,081F,0820,0821,0822,0823,0825,0826,0827,0829,082A,082B,082C,082D,0951,0953,0954,0F82,0F83,0F86,0F87,135D,135E,135F,17DD,193A,1A17,1A75,1A76,1A77,1A78,1A79,1A7A,1A7B,1A7C,1B6B,1B6D,1B6E,1B6F,1B70,1B71,1B72,1B73,1CD0,1CD1,1CD2,1CDA,1CDB,1CE0,1DC0,1DC1,1DC3,1DC4,1DC5,1DC6,1DC7,1DC8,1DC9,1DCB,1DCC,1DD1,1DD2,1DD3,1DD4,1DD5,1DD6,1DD7,1DD8,1DD9,1DDA,1DDB,1DDC,1DDD,1DDE,1DDF,1DE0,1DE1,1DE2,1DE3,1DE4,1DE5,1DE6,1DFE,20D0,20D1,20D4,20D5,20D6,20D7,20DB,20DC,20E1,20E7,20E9,20F0,2CEF,2CF0,2CF1,2DE0,2DE1,2DE2,2DE3,2DE4,2DE5,2DE6,2DE7,2DE8,2DE9,2DEA,2DEB,2DEC,2DED,2DEE,2DEF,2DF0,2DF1,2DF2,2DF3,2DF4,2DF5,2DF6,2DF7,2DF8,2DF9,2DFA,2DFB,2DFC,2DFD,2DFE,2DFF,A66F,A67C,A67D,A6F0,A6F1,A8E0,A8E1,A8E2,A8E3,A8E4,A8E5,A8E6,A8E7,A8E8,A8E9,A8EA,A8EB,A8EC,A8ED,A8EE,A8EF,A8F0,A8F1,AAB0,AAB2,AAB3,AAB7,AAB8,AABE,AABF,AAC1,FE20,FE21,FE22,FE23,FE24,FE25,FE26,10A0F,10A38,1D185,1D186,1D187,1D188,1D189,1D1AA,1D1AB,1D1AC,1D1AD,1D242,1D243,1D244', ',')
for i, d in ipairs(DIACRITICS) do DIACRITICS[i] = vim.fn.nr2char(tonumber(d, 16)) end

local function hexcolor(rgb) return ('#%06x'):format(rgb) end
local function mix_rgb(a, b, t)
  local out = 0
  for shift = 16, 0, -8 do
    local ca, cb = bit.band(bit.rshift(a, shift), 255), bit.band(bit.rshift(b, shift), 255)
    out = out + bit.lshift(floor(ca + (cb - ca) * t + 0.5), shift)
  end
  return out
end

-- Can this terminal draw the images? Calls back with true/false (asks the terminal once).
local function images_supported(cb)
  if vim.fn.filereadable(ASSETS .. 'meta.lua') == 0 or not require('dreamcore.latex').inline_supported() then
    return cb(false)
  end
  local ok, term = pcall(require, 'snacks.image.terminal')
  if not ok then return cb(false) end
  local answered = false
  local function answer(v) if not answered then answered = true; cb(v) end end
  term.detect(function()
    vim.schedule(function()
      local env = term.env()
      answer(env.placeholders and not env.remote or false)
    end)
  end)
  vim.defer_fn(function() answer(false) end, 400) -- no reply: play the terminal-only version
end

-- Keys you typed skip the intro; mouse movement and keys from plugins don't.
local function is_skip_key(typed)
  if not typed or typed == '' then return false end
  local k = vim.fn.keytrans(typed)
  return not (k:find('Mouse') or k:find('Scroll') or k:find('Drag') or k:find('Release'))
end

local function play_glass()
  local meta = dofile(ASSETS .. 'meta.lua')
  local term = require('snacks.image.terminal')
  local cols, rows = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local size = term.size()
  local cw, ch = size.cell_width, size.cell_height
  -- the image: 80% of the width (less if the window is short), its aspect kept in cells
  local aspect = meta.width / meta.height
  local ic = min(cols - 4, floor(cols * 0.8))
  local ir = floor(ic * cw / aspect / ch + 0.5)
  if ir > rows - 2 then ir = rows - 2; ic = floor(ir * ch * aspect / cw + 0.5) end
  local row0, col0 = floor((rows - ir) / 2), floor((cols - ic) / 2)

  -- what's on screen now, to fade out (text and its color only: backgrounds go clear)
  local normal = api.nvim_get_hl(0, { name = 'Normal', link = false })
  local nfg = normal.fg or 0xd0d0d0
  local target = normal.bg or (vim.o.background == 'light' and 0xffffff or 0x000000)
  local cells = {}
  for r = 0, rows - 1 do
    local line = {}
    local skip = false
    for c = 0, cols - 1 do
      local text, fg = ' ', nfg
      local ok, cell = pcall(api.nvim__inspect_cell, 1, r, c)
      if ok and cell then
        text = cell[1] or ' '
        local a = cell[2] or {}
        fg = (a.reverse and a.background) or a.foreground or nfg
      else
        text = vim.fn.screenstring(r + 1, c + 1)
      end
      if skip then text, skip = ' ', false
      elseif text == '' or vim.fn.strdisplaywidth(text) ~= 1 then
        skip = text ~= '' and vim.fn.strdisplaywidth(text) > 1
        text = ' '
      end
      line[c] = { text, fg, 0.5 + 0.5 * math.random() } -- dissolves at a random point of the fade
    end
    cells[r] = line
  end
  local cursor = cursor_info()
  if cursor and cells[cursor.row] and cells[cursor.row][cursor.col] then
    local cell = cells[cursor.row][cursor.col]
    cell.cursor, cell[3] = true, 0.85 -- one of the last things to go
  end

  api.nvim_set_hl(0, 'LambdaClear', {})
  local made = {}
  local function fade_hl(fg, step)
    local name = ('LambdaFade%d_%06x'):format(step, fg)
    if not made[name] then
      api.nvim_set_hl(0, name, { fg = hexcolor(mix_rgb(fg, target, step / 10)) })
      made[name] = true
    end
    return name
  end
  local function cursor_hl(step) -- the block cursor, fading: its color behind, the letter in the dark
    local name = 'LambdaCursorBlock' .. step
    if not made[name] then
      api.nvim_set_hl(0, name, { fg = hexcolor(target), bg = hexcolor(mix_rgb(cursor.color, target, step / 10)) })
      made[name] = true
    end
    return name
  end

  local ns = api.nvim_create_namespace('lambda_intro')
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  local blank = {}
  for r = 1, rows do blank[r] = '' end
  api.nvim_buf_set_lines(buf, 0, -1, false, blank)

  -- k: how far the editor has faded (0 = as it was, 1 = gone); image: draw the placeholders
  local function paint(k, image)
    local step = floor(k * 10 + 0.5)
    for r = 0, rows - 1 do
      local parts, marks, byte = {}, {}, 0
      local in_image = image and r >= row0 and r < row0 + ir
      local c = 0
      while c < cols do
        if in_image and c == col0 then
          local s = {}
          for i = 0, ic - 1 do s[#s + 1] = PLACEHOLDER .. DIACRITICS[r - row0 + 1] .. DIACRITICS[i + 1] end
          s = table.concat(s)
          parts[#parts + 1] = s
          marks[#marks + 1] = { byte, byte + #s, 'LambdaImage' }
          byte = byte + #s
          c = c + ic
        else
          local cell = cells[r][c]
          local visible = k < cell[3]
          local text = visible and cell[1] or ' '
          local hl
          if cell.cursor and visible then
            if cursor.bar then text, hl = '▏', fade_hl(cursor.color, step) else hl = cursor_hl(step) end
          elseif text ~= ' ' then
            hl = fade_hl(cell[2], step)
          end
          parts[#parts + 1] = text
          if hl then marks[#marks + 1] = { byte, byte + #text, hl } end
          byte = byte + #text
          c = c + 1
        end
      end
      api.nvim_buf_set_lines(buf, r, r + 1, false, { table.concat(parts) })
      api.nvim_buf_clear_namespace(buf, ns, r, r + 1)
      for _, m in ipairs(marks) do
        api.nvim_buf_set_extmark(buf, ns, r, m[1], { end_col = m[2], hl_group = m[3] })
      end
    end
  end
  paint(0, false)

  local ok, win = pcall(api.nvim_open_win, buf, false, {
    relative = 'editor', row = 0, col = 0, width = cols, height = rows,
    style = 'minimal', focusable = false, zindex = 300, noautocmd = true, border = 'none',
  })
  if not ok then return end
  vim.wo[win].winhighlight = 'Normal:LambdaClear,NormalFloat:LambdaClear,EndOfBuffer:LambdaClear'
  vim.wo[win].wrap = false
  playing = win

  local uploaded = {}
  local function upload(f)
    if f >= meta.frames or uploaded[f] then return end
    uploaded[f] = true
    local id = IMG_BASE + f % SLOTS
    term.request({ a = 't', t = 'f', f = 100, i = id, data = Snacks.util.base64(ASSETS .. ('frame-%03d.png'):format(f)) })
    term.request({ a = 'p', U = 1, i = id, p = 1, c = ic, r = ir, C = 1 })
  end
  local function show(f)
    api.nvim_set_hl(0, 'LambdaImage', { fg = IMG_BASE + f % SLOTS, sp = 1, bg = 'NONE', nocombine = true })
  end
  for f = 0, SLOTS - 1 do upload(f) end
  show(0)

  local img_end = IMG_START + meta.frames * 1000 / meta.fps
  local total = img_end + FADE_IN
  local start = vim.uv.now()
  local timer = vim.uv.new_timer()
  local key_ns
  local done = false
  local last_k, last_image, last_frame = 0, false, -1
  local function stop()
    if done then return end
    done = true
    playing = nil
    timer:stop()
    timer:close()
    if key_ns then vim.on_key(nil, key_ns) end
    pcall(api.nvim_win_close, win, true)
    pcall(api.nvim_buf_delete, buf, { force = true })
    for s = 0, SLOTS - 1 do pcall(term.request, { a = 'd', d = 'I', i = IMG_BASE + s }) end
    show_cursor()
    vim.schedule(function() pcall(vim.cmd, 'redraw!') end) -- repaint everything the overlay touched
  end
  key_ns = vim.on_key(function(_, typed) if is_skip_key(typed) then vim.schedule(stop) end end)

  timer:start(0, TICK, vim.schedule_wrap(function()
    if done or not api.nvim_win_is_valid(win) then return stop() end
    local t = vim.uv.now() - start
    if t >= total then return stop() end
    local k
    if t < img_end then k = ease_out(clamp(t / FADE_OUT)) else k = 1 - ease_in_out(clamp((t - img_end) / FADE_IN)) end
    local image = t >= IMG_START and t < img_end
    if image then
      local f = min(meta.frames - 1, floor((t - IMG_START) * meta.fps / 1000))
      if f ~= last_frame then
        for g = f, f + SLOTS - 2 do upload(g) end -- the next few, ahead of time
        upload(f)
        show(f)
        last_frame = f
      end
    end
    local kq = floor(k * 10 + 0.5)
    if kq ~= last_k or image ~= last_image then
      paint(k, image)
      last_k, last_image = kq, image
    end
  end))
  return true
end

-- ------------------------------------------------------------------------- terminal-only version
-- For terminals that can't draw images: the same idea in half-block pixels.
local function play_pixels()
  if not vim.o.termguicolors then return end
  local cols = vim.o.columns
  local rows = vim.o.lines - vim.o.cmdheight
  if cols < 30 or rows < 10 then return end
  pcall(vim.cmd.redraw)

  local t_setup = vim.uv.hrtime()
  defined = {}
  pair_hl(0, 0)
  local S = new_scene(cols, rows, cursor_info())
  set_stage(S, 1)
  M.stats = { setup_ms = 0, frames = 0, worst_ms = 0, total_ms = 0 }

  local ns = api.nvim_create_namespace('lambda_intro')
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  local blank = {}
  for r = 1, rows do blank[r] = '' end
  api.nvim_buf_set_lines(buf, 0, -1, false, blank)

  local function paint()
    for r in pairs(S.dirty) do
      local top, bot = (2 * r) * S.W, (2 * r + 1) * S.W
      local parts, byte, run_hl, run_start = {}, 0, nil, 0
      local marks = {}
      for c = 0, cols - 1 do
        local t, b = S.px[top + c], S.px[bot + c]
        local g = t == b and ' ' or '▀'
        parts[c + 1] = g
        local name = pair_hl(t, b)
        if name ~= run_hl then
          if run_hl then marks[#marks + 1] = { run_start, byte, run_hl } end
          run_hl, run_start = name, byte
        end
        byte = byte + #g
      end
      marks[#marks + 1] = { run_start, byte, run_hl }
      api.nvim_buf_set_lines(buf, r, r + 1, false, { table.concat(parts) })
      api.nvim_buf_clear_namespace(buf, ns, r, r + 1)
      for _, m in ipairs(marks) do
        api.nvim_buf_set_extmark(buf, ns, r, m[1], { end_col = m[2], hl_group = m[3] })
      end
    end
    S.dirty = {}
  end
  paint()
  M.stats.setup_ms = (vim.uv.hrtime() - t_setup) / 1e6

  local ok, win = pcall(api.nvim_open_win, buf, false, {
    relative = 'editor', row = 0, col = 0, width = cols, height = rows,
    style = 'minimal', focusable = false, zindex = 300, noautocmd = true, border = 'none',
  })
  if not ok then return end
  vim.wo[win].winhighlight = 'Normal:LambdaPx0,EndOfBuffer:LambdaPx0'
  vim.wo[win].winblend = 100
  vim.wo[win].wrap = false
  playing = win

  -- pen down for every new point since the last frame; shade only what it touched
  local function write_to(list, field, upto)
    if upto <= S[field] then return end
    local bx0, by0, bx1, by1 = math.huge, math.huge, -1, -1
    for i = S[field] + 1, upto do
      local x0, y0, x1, y1 = stamp(S, list[i][1], list[i][2])
      bx0, by0, bx1, by1 = min(bx0, x0), min(by0, y0), max(bx1, x1), max(by1, y1)
    end
    S[field] = upto
    compose(S, bx0, by0, bx1, by1 + math.ceil(S.R * 2))
  end

  local glint_last = nil
  local function step(t)
    -- frost in (and back out at the end), one blur step at a time
    local fp, op = phase('frost', t), phase('out', t)
    local stage = fp < 0.3 and 1 or fp < 0.6 and 2 or 3
    if op > 0 then stage = op < 0.35 and 3 or op < 0.7 and 2 or 1 end
    set_stage(S, stage)

    -- handwriting
    write_to(S.main, 'drawn_main', floor(#S.main * ease_sine(phase('write', t))))
    write_to(S.leg, 'drawn_leg', floor(#S.leg * ease_out(phase('leg', t))))

    -- the glint, sweeping left to right across the letters
    local sp = phase('shine', t)
    if sp > 0 and (sp < 1 or glint_last) then
      local w = (S.gx1 - S.gx0) * 0.07
      local gx = S.gx0 - w + (S.gx1 - S.gx0 + 2 * w) * ease_in_out(sp)
      local glint = sp < 1 and { x = gx, y = S.gy0, w = w } or nil
      local lo = min(gx, glint_last or gx) - w - (S.gy1 - S.gy0) * 0.35 - 2
      local hi = max(gx, glint_last or gx) + w + 2
      compose(S, floor(lo), S.gy0, math.ceil(hi), S.gy1, glint)
      glint_last = glint and gx or nil
    end
    paint()

    local blend = 100 * (1 - ease_out(fp))
    if op > 0 then blend = 100 * ease_in_out(op) end
    vim.wo[win].winblend = floor(max(0, min(100, blend)))
  end

  local start = vim.uv.now()
  local timer = vim.uv.new_timer()
  local key_ns
  local done = false
  local function stop()
    if done then return end
    done = true
    playing = nil
    timer:stop()
    timer:close()
    if key_ns then vim.on_key(nil, key_ns) end
    pcall(api.nvim_win_close, win, true)
    pcall(api.nvim_buf_delete, buf, { force = true })
    show_cursor()
    vim.schedule(function() pcall(vim.cmd, 'redraw!') end) -- repaint everything the overlay touched
  end
  key_ns = vim.on_key(function(_, typed) if is_skip_key(typed) then vim.schedule(stop) end end)

  timer:start(0, TICK, vim.schedule_wrap(function()
    if done or not api.nvim_win_is_valid(win) then return stop() end
    local t = vim.uv.now() - start
    if t >= TOTAL then return stop() end
    local t0 = vim.uv.hrtime()
    local ok_, err = pcall(step, t)
    local ms = (vim.uv.hrtime() - t0) / 1e6
    M.stats.frames, M.stats.total_ms = M.stats.frames + 1, M.stats.total_ms + ms
    M.stats.worst_ms = max(M.stats.worst_ms, ms)
    if not ok_ then
      stop()
      vim.notify('λ intro: ' .. tostring(err), vim.log.levels.DEBUG)
    end
  end))
  return true
end

-- ------------------------------------------------------------------------- not Ghostty
-- Any other terminal gets one line, centered, in the neon red of the window borders, on
-- black (only Ghostty here is see-through, so elsewhere the backdrop is plain black).
local MSG = 'get ghostty brother.'
local MSG_RED = '#ff1a3a'
local MSG_IN, MSG_HOLD, MSG_OUT = 400, 2000, 500 -- ms

local function in_ghostty()
  return vim.env.TERM_PROGRAM == 'ghostty' or vim.env.TERM == 'xterm-ghostty'
    or vim.env.GHOSTTY_RESOURCES_DIR ~= nil or vim.env.SNACKS_GHOSTTY == 'true'
end

local function play_message()
  local cols, rows = vim.o.columns, vim.o.lines - vim.o.cmdheight
  if cols < #MSG + 2 or rows < 3 then return end
  api.nvim_set_hl(0, 'LambdaMsgBg', { bg = '#000000', ctermbg = 0 })
  local lines = {}
  for r = 1, rows do lines[r] = '' end
  local row = floor((rows - 1) / 2)
  local col = floor((cols - #MSG) / 2)
  lines[row + 1] = (' '):rep(col) .. MSG
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ns = api.nvim_create_namespace('lambda_intro')
  api.nvim_buf_set_extmark(buf, ns, row, col, { end_col = col + #MSG, hl_group = 'LambdaMsg' })
  local function text(t) -- fade the red up from the black and back down
    api.nvim_set_hl(0, 'LambdaMsg', { fg = hexcolor(mix_rgb(0x000000, tonumber(MSG_RED:sub(2), 16), t)),
      bg = '#000000', bold = true, ctermfg = t > 0.5 and 196 or 0, ctermbg = 0 })
  end
  text(0)
  local ok, win = pcall(api.nvim_open_win, buf, false, {
    relative = 'editor', row = 0, col = 0, width = cols, height = rows,
    style = 'minimal', focusable = false, zindex = 300, noautocmd = true, border = 'none',
  })
  if not ok then return end
  vim.wo[win].winhighlight = 'Normal:LambdaMsgBg,NormalFloat:LambdaMsgBg,EndOfBuffer:LambdaMsgBg'
  playing = win
  local total = MSG_IN + MSG_HOLD + MSG_OUT
  local start = vim.uv.now()
  local timer = vim.uv.new_timer()
  local key_ns
  local done = false
  local function stop()
    if done then return end
    done = true
    playing = nil
    timer:stop()
    timer:close()
    if key_ns then vim.on_key(nil, key_ns) end
    pcall(api.nvim_win_close, win, true)
    show_cursor()
    vim.schedule(function() pcall(vim.cmd, 'redraw!') end)
  end
  key_ns = vim.on_key(function(_, typed) if is_skip_key(typed) then vim.schedule(stop) end end)
  timer:start(0, TICK, vim.schedule_wrap(function()
    if done or not api.nvim_win_is_valid(win) then return stop() end
    local t = vim.uv.now() - start
    if t >= total then return stop() end
    if t < MSG_IN then text(ease_out(t / MSG_IN))
    elseif t < MSG_IN + MSG_HOLD then text(1)
    else text(1 - ease_in_out((t - MSG_IN - MSG_HOLD) / MSG_OUT)) end
  end))
  return true
end

local pending = false
function M.play()
  if playing or pending or #api.nvim_list_uis() == 0 then return end
  hide_cursor() -- right away, before anything can move it
  if not in_ghostty() then
    if not play_message() then show_cursor() end
    return
  end
  pending = true
  images_supported(function(yes)
    pending = false
    if playing then return end
    local ok, started = pcall(function() return (yes and play_glass()) or play_pixels() end)
    if not (ok and started) then show_cursor() end
  end)
end

-- ------------------------------------------------------------------------- Ghostty only
-- Outside Ghostty the config doesn't open at all: the screen stays black with "get ghostty
-- brother." in the middle until you quit (q, Esc or Ctrl+C); every other key is ignored. It's a wall, not security:
-- `nvim --clean` skips the whole config, and LAMBDA_ANY_TERMINAL=1 lets this one through.
-- Runs without a screen (scripts, `nvim --headless`) aren't affected.
function M.lock()
  if #api.nvim_list_uis() == 0 then return end
  local cols, rows = vim.o.columns, vim.o.lines - vim.o.cmdheight
  api.nvim_set_hl(0, 'LambdaMsgBg', { bg = '#000000', ctermbg = 0 })
  api.nvim_set_hl(0, 'LambdaMsg', { fg = MSG_RED, bg = '#000000', bold = true, ctermfg = 196, ctermbg = 0 })
  api.nvim_set_hl(0, 'LambdaMsgLink', { fg = '#8b949e', bg = '#000000', underline = true, ctermfg = 245, ctermbg = 0 })
  api.nvim_set_hl(0, 'LambdaMsgHint', { fg = '#3a3a3a', bg = '#000000', ctermfg = 237, ctermbg = 0 })
  local link = 'https://ghostty.org/download'
  local hint = 'q to quit'
  local row = floor((rows - 3) / 2) -- the message, the link two lines below, the hint two below that
  local lines = {}
  for r = 1, rows do lines[r] = '' end
  local ns = api.nvim_create_namespace('lambda_lock')
  local marks = {}
  local function center(r, text, hl)
    if r + 1 > rows then return end
    local c = max(0, floor((cols - #text) / 2))
    lines[r + 1] = (' '):rep(c) .. text
    marks[#marks + 1] = { r, c, c + #text, hl }
  end
  center(row, MSG, 'LambdaMsg')
  center(row + 2, link, 'LambdaMsgLink')
  center(row + 4, hint, 'LambdaMsgHint')
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  for _, m in ipairs(marks) do
    -- the link is a real terminal hyperlink too (OSC 8), for terminals that open those on click
    api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4], url = m[4] == 'LambdaMsgLink' and link or nil })
  end
  local link_mark = marks[2] -- {row, start col, end col}: where a click opens the page
  local win
  local function open()
    win = api.nvim_open_win(buf, true, {
      relative = 'editor', row = 0, col = 0, width = vim.o.columns, height = vim.o.lines - vim.o.cmdheight,
      style = 'minimal', zindex = 1000, border = 'none',
    })
    vim.wo[win].winhighlight = 'Normal:LambdaMsgBg,NormalFloat:LambdaMsgBg,EndOfBuffer:LambdaMsgBg'
  end
  vim.bo[buf].bufhidden = 'hide'
  open()
  hide_cursor()
  -- Every key and click is swallowed before Neovim sees it (an on_key handler that returns
  -- ""), except q, Esc and Ctrl+C, which quit.
  -- A click on the link opens the download page in your browser.
  vim.on_key(function(_, typed)
    if typed == 'q' or typed == '\27' or typed == '\3' then vim.schedule(function() vim.cmd('qa!') end) end
    if typed and typed ~= '' and vim.fn.keytrans(typed) == '<LeftMouse>' then
      local m = vim.fn.getmousepos()
      local r, c = m.screenrow - 1, m.screencol - 1
      if link_mark and r == link_mark[1] and c >= link_mark[2] and c < link_mark[3] then
        vim.schedule(function() pcall(vim.ui.open, link) end)
      end
    end
    return ''
  end, api.nvim_create_namespace('lambda_lock_keys'))
  -- if anything closes the wall or takes focus anyway, it comes straight back
  local group = api.nvim_create_augroup('lambda_lock', { clear = true })
  api.nvim_create_autocmd({ 'WinEnter', 'WinClosed', 'BufEnter' }, { group = group, callback = function()
    vim.schedule(function()
      if not api.nvim_win_is_valid(win) then open() end
      if api.nvim_get_current_win() ~= win then api.nvim_set_current_win(win) end
    end)
  end })
  api.nvim_create_autocmd('VimResized', { group = group, callback = function()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_set_config(win, { relative = 'editor', row = 0, col = 0, width = vim.o.columns, height = vim.o.lines - vim.o.cmdheight })
    end
  end })
end

function M.setup()
  if not in_ghostty() and vim.env.LAMBDA_ANY_TERMINAL ~= '1' then
    if vim.v.vim_did_enter == 1 then vim.schedule(M.lock)
    else api.nvim_create_autocmd('UIEnter', { once = true, callback = function() vim.defer_fn(M.lock, 30) end }) end
    return
  end
  api.nvim_create_user_command('Lambda', M.play, { desc = 'Play the λambda intro' })
  -- Off by choice, or this start is a :refresh (no intro when you're just reloading).
  if vim.g.lambda_intro == false or vim.env.NVIM_REFRESHED == '1' then return end
  if vim.v.vim_did_enter == 1 then
    vim.schedule(M.play)
  else
    api.nvim_create_autocmd('UIEnter', { once = true, callback = function()
      -- after the first screen is drawn (and plugins have put their windows up)
      vim.defer_fn(M.play, 30)
    end })
  end
end

return M
