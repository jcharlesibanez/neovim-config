-- Arabic shaping for a terminal grid.
--
-- Terminals draw one glyph per cell, left to right, with no right-to-left reordering and
-- no contextual letter joining. So we do both ourselves:
--   1. pick each letter's joined form (isolated / final / initial / medial) from Unicode's
--      Arabic Presentation Forms, plus the lam-alef ligatures;
--   2. reverse the line into visual order, cluster by cluster, so every harakah / Quranic
--      mark stays right after the letter it sits on (the terminal stacks it onto that cell).
local M = {}

local function char(c) return vim.fn.nr2char(c) end
local function codes(s) return ipairs(vim.fn.str2list(s)) end

-- letter -> { isolated, final, initial, medial }. Two forms = joins to the right only.
local FORMS = {
  [0x0621] = { 0xFE80 },
  [0x0622] = { 0xFE81, 0xFE82 }, [0x0623] = { 0xFE83, 0xFE84 }, [0x0624] = { 0xFE85, 0xFE86 },
  [0x0625] = { 0xFE87, 0xFE88 }, [0x0626] = { 0xFE89, 0xFE8A, 0xFE8B, 0xFE8C },
  [0x0627] = { 0xFE8D, 0xFE8E }, [0x0628] = { 0xFE8F, 0xFE90, 0xFE91, 0xFE92 },
  [0x0629] = { 0xFE93, 0xFE94 }, [0x062A] = { 0xFE95, 0xFE96, 0xFE97, 0xFE98 },
  [0x062B] = { 0xFE99, 0xFE9A, 0xFE9B, 0xFE9C }, [0x062C] = { 0xFE9D, 0xFE9E, 0xFE9F, 0xFEA0 },
  [0x062D] = { 0xFEA1, 0xFEA2, 0xFEA3, 0xFEA4 }, [0x062E] = { 0xFEA5, 0xFEA6, 0xFEA7, 0xFEA8 },
  [0x062F] = { 0xFEA9, 0xFEAA }, [0x0630] = { 0xFEAB, 0xFEAC }, [0x0631] = { 0xFEAD, 0xFEAE },
  [0x0632] = { 0xFEAF, 0xFEB0 }, [0x0633] = { 0xFEB1, 0xFEB2, 0xFEB3, 0xFEB4 },
  [0x0634] = { 0xFEB5, 0xFEB6, 0xFEB7, 0xFEB8 }, [0x0635] = { 0xFEB9, 0xFEBA, 0xFEBB, 0xFEBC },
  [0x0636] = { 0xFEBD, 0xFEBE, 0xFEBF, 0xFEC0 }, [0x0637] = { 0xFEC1, 0xFEC2, 0xFEC3, 0xFEC4 },
  [0x0638] = { 0xFEC5, 0xFEC6, 0xFEC7, 0xFEC8 }, [0x0639] = { 0xFEC9, 0xFECA, 0xFECB, 0xFECC },
  [0x063A] = { 0xFECD, 0xFECE, 0xFECF, 0xFED0 }, [0x0641] = { 0xFED1, 0xFED2, 0xFED3, 0xFED4 },
  [0x0642] = { 0xFED5, 0xFED6, 0xFED7, 0xFED8 }, [0x0643] = { 0xFED9, 0xFEDA, 0xFEDB, 0xFEDC },
  [0x0644] = { 0xFEDD, 0xFEDE, 0xFEDF, 0xFEE0 }, [0x0645] = { 0xFEE1, 0xFEE2, 0xFEE3, 0xFEE4 },
  [0x0646] = { 0xFEE5, 0xFEE6, 0xFEE7, 0xFEE8 }, [0x0647] = { 0xFEE9, 0xFEEA, 0xFEEB, 0xFEEC },
  [0x0648] = { 0xFEED, 0xFEEE }, [0x0649] = { 0xFEEF, 0xFEF0, 0xFBE8, 0xFBE9 },
  [0x064A] = { 0xFEF1, 0xFEF2, 0xFEF3, 0xFEF4 }, [0x0671] = { 0xFB50, 0xFB51 },
  [0x06CC] = { 0xFBFC, 0xFBFD, 0xFBFE, 0xFBFF }, [0x06A9] = { 0xFB8E, 0xFB8F, 0xFB90, 0xFB91 },
}
-- lam + alef -> { isolated, final }
local LAM_ALEF = {
  [0x0622] = { 0xFEF5, 0xFEF6 }, [0x0623] = { 0xFEF7, 0xFEF8 },
  [0x0625] = { 0xFEF9, 0xFEFA }, [0x0627] = { 0xFEFB, 0xFEFC },
}
local TATWEEL = 0x0640

local function is_mark(c)
  return (c >= 0x0610 and c <= 0x061A) or (c >= 0x064B and c <= 0x065F) or c == 0x0670
    or (c >= 0x06D6 and c <= 0x06DC) or (c >= 0x06DF and c <= 0x06E4)
    or c == 0x06E7 or c == 0x06E8 or (c >= 0x06EA and c <= 0x06ED)
    or (c >= 0x08D3 and c <= 0x08FF) or c == 0x200C or c == 0x200D
end
M.is_mark = is_mark

local function joins_left(c) -- can connect to the following letter
  if c == TATWEEL then return true end
  local f = FORMS[c]
  return f ~= nil and #f == 4
end
local function joins_right(c) -- can connect to the preceding letter
  return c == TATWEEL or (FORMS[c] ~= nil and #FORMS[c] >= 2)
end

-- Split logical text into clusters: { base = codepoint, marks = { ... } }.
local function clusters(s)
  local out = {}
  for _, c in codes(s) do
    if is_mark(c) and #out > 0 then
      table.insert(out[#out].marks, c)
    else
      out[#out + 1] = { base = c, marks = {} }
    end
  end
  return out
end

-- Shape one logical-order line and return it in visual (left-to-right) order.
function M.visual(s)
  local cl = clusters(s)
  -- lam-alef ligatures: fold the alef (and its marks) into the lam's cluster.
  local i = 1
  while i < #cl do
    if cl[i].base == 0x0644 and LAM_ALEF[cl[i + 1].base] then
      cl[i].ligature = cl[i + 1].base
      vim.list_extend(cl[i].marks, cl[i + 1].marks)
      table.remove(cl, i + 1)
    end
    i = i + 1
  end
  -- The name Allah (lam, lam with shadda, ha): Arabic fonts swap lam-lam-ha for one ligature
  -- glyph, which is narrower than the three cells the terminal gives it and leaves the
  -- harakat floating in an empty cell. A zero-width non-joiner on each letter stops the font
  -- from ligating; the joined letter forms are already chosen below, so nothing else changes.
  for k = 1, #cl - 2 do
    if cl[k].base == 0x0644 and cl[k + 1].base == 0x0644 and cl[k + 2].base == 0x0647
      and vim.tbl_contains(cl[k + 1].marks, 0x0651) then
      for j = k, k + 2 do cl[j].nolig = true end
    end
  end
  for k, c in ipairs(cl) do
    local prev, nxt = cl[k - 1], cl[k + 1]
    local from_prev = prev and joins_left(prev.base) and not prev.ligature
    if c.ligature then
      local f = LAM_ALEF[c.ligature]
      c.out = from_prev and f[2] or f[1]
    elseif FORMS[c.base] then
      local f = FORMS[c.base]
      local r = from_prev and joins_right(c.base)
      local l = nxt and joins_left(c.base) and joins_right(nxt.base)
      if r and l then c.out = f[4]
      elseif l then c.out = f[3]
      elseif r then c.out = f[2]
      else c.out = f[1] end
    else
      c.out = c.base
    end
  end
  local parts = {}
  for k = #cl, 1, -1 do
    local c = cl[k]
    local o = { char(c.out) }
    for _, m in ipairs(c.marks) do o[#o + 1] = char(m) end
    if c.nolig then o[#o + 1] = char(0x200C) end
    parts[#parts + 1] = table.concat(o)
  end
  return table.concat(parts)
end

-- Word-wrap logical text to `width` cells; returns logical-order lines, first line first.
function M.wrap(s, width)
  local lines, cur, curw = {}, {}, 0
  for word in s:gmatch("%S+") do
    local w = vim.fn.strdisplaywidth(M.visual(word))
    if curw > 0 and curw + 1 + w > width then
      lines[#lines + 1] = table.concat(cur, " ")
      cur, curw = {}, 0
    end
    cur[#cur + 1] = word
    curw = curw + (curw > 0 and 1 or 0) + w
  end
  if #cur > 0 then lines[#lines + 1] = table.concat(cur, " ") end
  return lines
end

-- Strip harakat and Quranic marks, normalise alef forms: for searching.
function M.plain(s)
  local o = {}
  for _, c in codes(s) do
    if not is_mark(c) and c ~= TATWEEL and not (c >= 0x06D6 and c <= 0x06ED) then
      if c == 0x0671 or c == 0x0622 or c == 0x0623 or c == 0x0625 then c = 0x0627 end
      o[#o + 1] = char(c)
    end
  end
  return table.concat(o)
end

return M
