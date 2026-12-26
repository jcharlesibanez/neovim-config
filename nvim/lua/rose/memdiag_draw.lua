-- Draws the memory diagram (rose/memdiag.lua) as a picture: boxes for stack frames,
-- objects and heap blocks, arrows for pointers, colored byte strips for class layouts.
--
--   left column: the stack (newest call on top)      right column: the heap
--   p ●──────────╮
--                ╰──▶╭ H1 Dog ─╮       pointers are arrows; a ● is where one starts
--
-- Everything is drawn on a character canvas. Lines are stored as direction bits (N E S W)
-- per cell, so where two lines meet the right junction (├ ┼ ╮ …) comes out by itself.
local M = {}

-- ------------------------------------------------------------------------- canvas
local N, E, S_, W = 1, 2, 4, 8
local LINE = {
  [N + S_] = '│', [E + W] = '─', [E + S_] = '╭', [S_ + W] = '╮', [N + E] = '╰', [N + W] = '╯',
  [N + E + S_] = '├', [N + S_ + W] = '┤', [E + S_ + W] = '┬', [N + E + W] = '┴', [N + E + S_ + W] = '┼',
  [N] = '│', [S_] = '│', [E] = '─', [W] = '─',
}
local DASH = { [N + S_] = '┆', [E + W] = '┄', [N] = '┆', [S_] = '┆', [E] = '┄', [W] = '┄' }

local Canvas = {}
Canvas.__index = Canvas

local function chars(s)
  local out = {}
  for c in s:gmatch('[%z\1-\127\194-\244][\128-\191]*') do out[#out + 1] = c end
  return out
end
M.chars = chars

local function width(s) return #chars(s) end

local function canvas(w)
  return setmetatable({ w = w, h = 0, rows = {}, anchors = {} }, Canvas)
end
M.canvas = canvas -- also draws the Arche view (rose/arche.lua)

function Canvas:row(y)
  local r = self.rows[y]
  if not r then
    for yy = self.h, y do
      if not self.rows[yy] then self.rows[yy] = { ch = {}, hl = {}, mask = {}, dash = {} } end
    end
    self.h = math.max(self.h, y + 1)
    r = self.rows[y]
  end
  return r
end

function Canvas:put(x, y, text, hl)
  if y < 0 then return x end
  local r = self:row(y)
  for _, c in ipairs(chars(text)) do
    if x >= 0 and x < self.w then
      r.ch[x], r.hl[x], r.mask[x] = c, hl, nil
    end
    x = x + 1
  end
  return x
end

function Canvas:line_bits(x, y, bits, hl, dashed)
  if x < 0 or x >= self.w or y < 0 then return end
  local r = self:row(y)
  if r.ch[x] and not r.mask[x] then
    -- crossing a text cell: lines only pass through spaces and other lines
    if r.ch[x] ~= ' ' then return end
  end
  r.mask[x] = bit.bor(r.mask[x] or 0, bits)
  r.ch[x] = nil
  if hl then r.hl[x] = hl end
  if dashed then r.dash[x] = true end
end

function Canvas:hline(x1, x2, y, hl, dashed)
  if x1 > x2 then x1, x2 = x2, x1 end
  for x = x1, x2 do
    self:line_bits(x, y, (x > x1 and W or 0) + (x < x2 and E or 0), hl, dashed)
  end
end

function Canvas:vline(x, y1, y2, hl, dashed)
  if y1 > y2 then y1, y2 = y2, y1 end
  for y = y1, y2 do
    self:line_bits(x, y, (y > y1 and N or 0) + (y < y2 and S_ or 0), hl, dashed)
  end
end

function Canvas:box(x, y, w, h, hl, dashed)
  self:hline(x, x + w - 1, y, hl, dashed)
  self:hline(x, x + w - 1, y + h - 1, hl, dashed)
  self:vline(x, y, y + h - 1, hl, dashed)
  self:vline(x + w - 1, y, y + h - 1, hl, dashed)
end

-- Copy another canvas in at (ox, oy), anchors and all.
function Canvas:blit(c, ox, oy)
  for y = 0, c.h - 1 do
    local src = c.rows[y]
    if src then
      local dst = self:row(oy + y)
      for x = 0, c.w - 1 do
        local tx = ox + x
        if tx >= 0 and tx < self.w then
          if src.mask[x] then
            dst.mask[tx] = bit.bor(dst.mask[tx] or 0, src.mask[x])
            dst.ch[tx] = nil
            dst.hl[tx] = src.hl[x]
            dst.dash[tx] = src.dash[x]
          elseif src.ch[x] then
            dst.ch[tx], dst.hl[tx], dst.mask[tx] = src.ch[x], src.hl[x], nil
          end
        end
      end
    end
  end
  for _, a in ipairs(c.anchors) do
    self.anchors[#self.anchors + 1] = vim.tbl_extend('force', a, { x = a.x + ox, y = a.y + oy })
  end
end

-- Lines of text plus highlight ranges {row, start_byte, end_byte, hl}.
function Canvas:render()
  local lines, marks = {}, {}
  for y = 0, self.h - 1 do
    local r = self.rows[y] or { ch = {}, hl = {}, mask = {}, dash = {} }
    local parts, col, run_hl, run_start = {}, 0, nil, 0
    local last = -1
    for x = 0, self.w - 1 do if r.ch[x] or r.mask[x] then last = x end end
    for x = 0, last do
      local c
      if r.mask[x] then
        c = (r.dash[x] and DASH[r.mask[x]]) or LINE[r.mask[x]] or '┼'
      else
        c = r.ch[x] or ' '
      end
      local hl = (c ~= ' ' or r.hl[x] and r.hl[x]:match('^MemC')) and r.hl[x] or nil
      if hl ~= run_hl then
        if run_hl then marks[#marks + 1] = { y, run_start, col, run_hl } end
        run_hl, run_start = hl, col
      end
      parts[#parts + 1] = c
      col = col + #c
    end
    if run_hl then marks[#marks + 1] = { y, run_start, col, run_hl } end
    lines[#lines + 1] = table.concat(parts)
  end
  return lines, marks
end

-- ------------------------------------------------------------------------- where pointers go
local P -- places, rebuilt per draw

local function inside(list, p)
  for _, b in ipairs(list) do
    if p >= b.addr and p < b.addr + math.max(1, b.size or 1) then return b end
  end
end

local function index(d)
  P = { heap = {}, freed = {}, stack = {}, globals = {}, lib = {} }
  for _, b in ipairs(d.heap or {}) do
    if b.id then P.heap[#P.heap + 1] = b else P.lib[#P.lib + 1] = b end
  end
  for _, f in ipairs(d.freed or {}) do P.freed[#P.freed + 1] = f end
  for _, fr in ipairs(d.frames or {}) do
    for _, v in ipairs(fr.vars) do
      if v.addr and v.name ~= 'this' then P.stack[#P.stack + 1] = { addr = v.addr, size = v.size, name = v.name } end
    end
  end
  for _, g in ipairs(d.globals or {}) do
    if g.addr then P.globals[#P.globals + 1] = { addr = g.addr, size = g.size, name = g.name } end
  end
end

-- What a pointer value points at: {kind = 'heap'|'freed'|'stack'|'global'|'null'|'lib'|'?', ...}
local function resolve(p)
  if not p or p == 0 then return { kind = 'null' } end
  local b = inside(P.heap, p)
  if b then return { kind = 'heap', block = b, off = p - b.addr - (b.cookie or 0) } end
  local f = inside(P.freed, p)
  if f then return { kind = 'freed', block = f } end
  local s = inside(P.stack, p)
  if s then return { kind = 'stack', name = s.name, off = p - s.addr } end
  local g = inside(P.globals, p)
  if g then return { kind = 'global', name = g.name } end
  if inside(P.lib, p) then return { kind = 'lib' } end
  return { kind = '?' }
end

-- ------------------------------------------------------------------------- values
local function short_type(t)
  t = (t or ''):gsub('^class ', ''):gsub('^struct ', ''):gsub(' %*', '*'):gsub(' &', '&')
  return t
end

local function short_fn(f)
  return (f or ''):gsub('%b()', '()'):gsub(' const$', '')
end

local function fit(s, n)
  if n <= 0 then return '' end
  local cs = chars(s)
  if #cs <= n then return s end
  return table.concat(cs, '', 1, math.max(1, n - 1)) .. '…'
end

local function value_hl(v)
  if type(v) ~= 'string' then return 'MemValue' end
  local c = v:sub(1, 1)
  if c == '"' or c == "'" then return 'MemString' end
  if v == 'true' or v == 'false' then return 'MemType' end
  return 'MemValue'
end

local function list_values(v) -- '{1, 2, 3}' or 'std::vector of length 3, capacity 3 = {1, 2, 3}' -> {'1','2','3'}
  if type(v) ~= 'string' then return nil end
  local body = v:match('= (%b{})$') or v:match('^(%b{})$')
  if not body then
    if v:match('length 0') or v:match('with 0 elements') then return {} end
    return nil
  end
  body = body:sub(2, -2)
  if body:match('[{}]') then return nil end -- nested: not a flat list
  local out = {}
  for item in (body .. ','):gmatch('%s*(.-)%s*,') do
    if item ~= '' then out[#out + 1] = item end
  end
  return out
end

local function is_flat_list(kids)
  if not kids or #kids == 0 then return false end
  for _, k in ipairs(kids) do
    if k.children or k.kind == 'ptr' or k.kind == 'obj' or k.kind == 'ref' then return false end
  end
  return true
end

local block -- forward

-- A row of cells:  ╭─┬─┬─╮
--                  │1│2│3│
--                  ╰─┴─┴─╯
local function strip(values, w, hl, more)
  local cw = 1
  for _, v in ipairs(values) do cw = math.max(cw, width(v)) end
  cw = math.min(cw, 8)
  local n = #values
  while n > 0 and n * (cw + 1) + 1 + (more and 2 or 0) > w do n, more = n - 1, true end
  local c = canvas(w)
  if #values == 0 then
    c:put(0, 1, '[ ]', 'MemDim')
    c.h = 3
    return c
  end
  local total = n * (cw + 1) + 1
  c:box(0, 0, total, 3, 'MemBox')
  for i = 1, n do
    local x = (i - 1) * (cw + 1)
    if i > 1 then c:vline(x, 0, 2, 'MemBox') end
    local v = fit(values[i], cw)
    c:put(x + 1 + math.floor((cw - width(v)) / 2), 1, v, hl or value_hl(values[i]))
  end
  if more then c:put(total + 1, 1, '…', 'MemDim') end
  return c
end

-- one-line row: name ...value
local function row(name, nw, w, segs, anchor)
  local c = canvas(w)
  local x = c:put(0, 0, fit(name, nw), name == 'this' and 'MemDim' or 'MemName')
  x = math.max(x, nw) + 1
  for _, s in ipairs(segs) do
    if s.anchor then
      c.anchors[#c.anchors + 1] = vim.tbl_extend('force', s.anchor, { x = x, y = 0 })
    end
    x = c:put(x, 0, fit(s[1], w - x), s[2])
  end
  c.h = 1
  return c
end

local function name_width(kids, cap)
  local nw = 1
  for _, k in ipairs(kids or {}) do
    if k.kind ~= 'base' and not (k.children and k.kind ~= 'ptr') then
      nw = math.max(nw, width(k.name or ''))
    end
  end
  return math.min(nw, cap or 10)
end

-- A box around children. title: list of {text, hl}.
local function boxed(title, kids, w, opts)
  opts = opts or {}
  local inner = w - 4
  local nw = name_width(kids)
  local parts, h = {}, 1
  for _, k in ipairs(kids or {}) do
    local b = block(k, inner, nw)
    parts[#parts + 1] = { b, h }
    h = h + b.h
  end
  if #parts == 0 then h = h + 1 end
  h = h + 1
  local c = canvas(w)
  c:box(0, 0, w, h, opts.border or 'MemBox', opts.dashed)
  local x = 2
  for _, t in ipairs(title) do
    x = c:put(x, 0, fit(t[1], w - x - 2), t[2])
  end
  if opts.right then
    local r = ' ' .. opts.right[1] .. ' '
    if x + width(r) < w - 1 then c:put(w - 1 - width(r) - 1, 0, r, opts.right[2]) end
  end
  if opts.bottom then
    local r = ' ' .. opts.bottom[1] .. ' '
    c:put(math.max(2, w - 2 - width(r)), h - 1, r, opts.bottom[2])
  end
  for _, p in ipairs(parts) do c:blit(p[1], 2, p[2]) end
  if #parts == 0 and opts.empty then c:put(2, 1, opts.empty, 'MemDim') end
  c.h = h
  return c
end

-- Pointer value segments: ● (an arrow will start here), or a short word when an arrow
-- would be silly (null, a variable on the stack).
local function ptr_segs(n)
  local t = resolve(n.ptr)
  if t.kind == 'null' then return { { '∅', 'MemDim' } } end
  if t.kind == 'stack' then return { { '→ ' .. t.name .. (t.off > 0 and ('+' .. t.off) or ''), 'MemPtr' } } end
  if t.kind == 'global' then return { { '→ ' .. t.name, 'MemPtr' } } end
  if t.kind == 'lib' then return { { '● std', 'MemDim' } } end
  if t.kind == '?' then return { { '?', 'MemWarn' } } end
  local segs = { { '●', t.kind == 'freed' and 'MemWarn' or 'MemPtr', anchor = { target = t } } }
  if n.count then segs[#segs + 1] = { ' ×' .. n.count, 'MemDim' } end
  return segs
end

block = function(n, w, nw)
  nw = nw or name_width({ n })
  local kids = n.children
  if n.kind == 'base' then
    return boxed({ { ' ' .. short_type(n.type) .. ' ', 'MemDim' } }, kids, w, { dashed = true, empty = '(nothing)' })
  elseif n.kind == 'vptr' then
    return row('vptr', nw, w, { n.value and { '⚙ ' .. n.value, 'MemType' } or { '⚙ …', 'MemDim' } })
  elseif n.kind == 'more' then
    return row('', 0, w, { { tostring(n.value or '…'), 'MemDim' } })
  elseif n.kind == 'ptr' then
    if n.name == 'this' and kids then
      local t = resolve(n.ptr)
      local title = { { ' this ', 'MemDim' }, { short_type(n.dyn or n.type):gsub('%*.*$', '') .. ' ', 'MemType' } }
      if t.kind == 'stack' then title[#title + 1] = { '= ' .. t.name .. ' ', 'MemPtr' } end
      return boxed(title, kids, w)
    end
    if n.value and n.value:sub(1, 1) == '"' and not n.smart then
      return row(n.name, nw, w, { { n.value, 'MemString' } })
    end
    if n.value and vim.startswith(n.value, '→ ') then
      return row(n.name, nw, w, { { 'ƒ ' .. short_fn(n.value:sub(5)), 'MemFn' } })
    end
    return row(n.name, nw, w, ptr_segs(n))
  elseif n.kind == 'ref' then
    local t = resolve(n.target)
    local where_ = t.kind == 'stack' and t.name or t.kind == 'heap' and t.block.id or nil
    return row(n.name, nw, w, { { '↪ ' .. (where_ or tostring(n.value)), 'MemPtr' } })
  elseif n.kind == 'obj' and kids then
    local title = { { ' ' .. (n.name ~= '' and (n.name .. ' ') or ''), 'MemName' }, { short_type(n.dyn or n.type) .. ' ', 'MemType' } }
    if n.building then title[#title + 1] = { '◌ ', 'MemNote' } end
    return boxed(title, kids, w, { empty = '(no members)' })
  elseif (n.kind == 'array' or n.kind == 'lib') and (kids or list_values(n.value)) then
    local values
    if kids and is_flat_list(kids) then
      values = {}
      for _, k in ipairs(kids) do if k.kind ~= 'more' then values[#values + 1] = tostring(k.value) end end
    elseif not kids then
      values = list_values(n.value)
    end
    if values then
      local c = canvas(w)
      c:put(0, 1, fit(n.name, nw), 'MemName')
      local more = (n.len and n.len > #values) or (kids and kids[#kids].kind == 'more')
      c:blit(strip(values, w - nw - 1, nil, more), nw + 1, 0)
      c.h = 3
      return c
    end
    local title = { { ' ' .. n.name .. ' ', 'MemName' }, { short_type(n.type) .. ' ', 'MemType' } }
    return boxed(title, kids, w)
  elseif n.building then
    return row(n.name, nw, w, { { '◌ being built ↑', 'MemNote' } })
  end
  local v = n.value
  if n.kind == 'lib' then v = tostring(v):gsub('^std::%w+ of length %d+, capacity %d+ = ', '') end
  return row(n.name, nw, w, { { tostring(v == nil and '' or v), value_hl(v) } })
end

-- ------------------------------------------------------------------------- arrows
-- From a ● at (sx, sy): right to a lane, along the lane to the target row, then into the
-- target box with an arrowhead.
local function arrow(c, sx, sy, lane, tx, ty, head, hl)
  c:hline(sx + 1, lane, sy, hl)
  c:vline(lane, sy, ty, hl)
  if head == '▶' then
    c:hline(lane, tx - 1, ty, hl)
    c:put(tx, ty, '▶', hl)
  else
    c:hline(tx + 1, lane, ty, hl)
    c:put(tx, ty, '◀', hl)
  end
end

-- ------------------------------------------------------------------------- classes
local CLASS_COLORS = 6

local function class_section(c, d, y, w)
  local classes = d.classes or {}
  if #classes == 0 then return y end
  local by, color, kids, roots = {}, {}, {}, {}
  for i, k in ipairs(classes) do by[k.name] = k; color[k.name] = (i - 1) % CLASS_COLORS + 1 end
  for _, k in ipairs(classes) do
    local parent = k.bases[1] and by[k.bases[1].name] and k.bases[1].name
    if parent then kids[parent] = kids[parent] or {}; table.insert(kids[parent], k) else roots[#roots + 1] = k end
  end

  -- every byte of a class as segments {name, size, color}: inherited fields keep the
  -- color of the class they come from, gaps are padding
  local function leaves(k, base_off, depth, out)
    if depth > 6 then return out end
    for _, b in ipairs(k.bases) do
      local bk = by[b.name]
      if bk then leaves(bk, base_off + b.off, depth + 1, out)
      else out[#out + 1] = { off = base_off + b.off, size = b.size, name = b.name, color = color[k.name] } end
    end
    for _, f in ipairs(k.fields) do
      if not f.static then
        out[#out + 1] = { off = base_off + f.off, size = f.size, name = f.vptr and 'vptr' or f.name, color = color[k.name] }
      end
    end
    return out
  end
  local function segments(k)
    local ls = leaves(k, 0, 0, {})
    table.sort(ls, function(a, b) return a.off < b.off end)
    local out, pos = {}, 0
    for _, l in ipairs(ls) do
      if l.off >= pos then
        if l.off > pos then out[#out + 1] = { size = l.off - pos, pad = true } end
        out[#out + 1] = l
        pos = l.off + l.size
      end
    end
    if pos < k.size then out[#out + 1] = { size = k.size - pos, pad = true } end
    return out
  end

  local function draw_class(k, x, yy)
    local bw = math.min(w - x, 48)
    local inner = bw - 4
    local segs = segments(k)
    local abstract = false
    for _, e in ipairs(k.vtable or {}) do if e == '= 0 (pure virtual)' then abstract = true end end
    local has_vt = k.vtable and #k.vtable > 0
    local h = has_vt and 5 or 4
    c:box(x, yy, bw, h, 'MemC' .. color[k.name] .. 'fg')
    local tx = c:put(x + 2, yy, ' ' .. k.name .. ' ', 'MemC' .. color[k.name] .. 'fg')
    if abstract then c:put(tx, yy, 'abstract ', 'MemWarn') end
    local sz = ' ' .. k.size .. 'B '
    c:put(x + bw - 1 - width(sz) - 1, yy, sz, 'MemDim')
    -- byte strip: each field gets width by its size, colored by the class it comes from
    local total = math.max(1, k.size)
    local cols, used = {}, 0
    for i, s in ipairs(segs) do
      cols[i] = math.max(1, math.floor(s.size / total * inner + 0.5))
      used = used + cols[i]
    end
    while used > inner do
      local bi = 1
      for i = 2, #cols do if cols[i] > cols[bi] then bi = i end end
      if cols[bi] <= 1 then break end
      cols[bi], used = cols[bi] - 1, used - 1
    end
    if #cols > 0 and used < inner then cols[#cols] = cols[#cols] + inner - used end
    local sx = x + 2
    local shade = {}
    for i, s in ipairs(segs) do
      local hl
      if s.pad then hl = 'MemPad'
      else
        shade[s.color] = not shade[s.color]
        hl = 'MemC' .. s.color .. (shade[s.color] and 'a' or 'b')
      end
      local label = s.pad and '' or s.name
      if width(label) > cols[i] then label = cols[i] >= 3 and fit(label, cols[i]) or '' end
      local pad_left = math.floor((cols[i] - width(label)) / 2)
      local cell = (' '):rep(pad_left) .. label .. (' '):rep(cols[i] - pad_left - width(label))
      if s.pad then cell = ('░'):rep(cols[i]) end
      sx = c:put(sx, yy + 1, cell, hl)
    end
    -- offsets under the strip, where they fit
    local ox, off = x + 2, 0
    local last_end = -1
    for i, s in ipairs(segs) do
      local label = tostring(off)
      if ox > last_end and not s.pad then
        c:put(ox, yy + 2, label, 'MemAddr')
        last_end = ox + width(label)
      end
      ox, off = ox + cols[i], off + s.size
    end
    if has_vt then
      local vx = c:put(x + 2, yy + 3, '⚙ ', 'MemDim')
      for _, e in ipairs(k.vtable) do
        local label, hl
        if e == '= 0 (pure virtual)' then label, hl = '=0', 'MemWarn'
        elseif e == '(abstract destructor)' then label, hl = '~', 'MemDim'
        else
          local owner, rest = e:match('^(.-)::([^:]*%b().*)$')
          rest = rest and short_fn(rest) or short_fn(e)
          label = rest:gsub('%(%)$', '')
          hl = owner and color[owner] and ('MemC' .. color[owner] .. 'fg') or 'MemFn'
        end
        if vx + width(label) + 1 >= x + bw - 1 then c:put(vx, yy + 3, '…', 'MemDim') break end
        vx = c:put(vx, yy + 3, label .. ' ', hl)
      end
    end
    return h
  end

  local function walk(k, x, yy)
    local h = draw_class(k, x, yy)
    local bottom = yy + h
    local ch = kids[k.name] or {}
    for i, kid in ipairs(ch) do
      local ky = bottom + 1
      -- inheritance: a line from the child up to its parent, △ pointing at the parent
      c:put(x + 2, yy + h, '△', 'MemDim')
      c:vline(x + 2, yy + h + 1, ky + 1, 'MemDim')
      c:hline(x + 2, x + 5, ky + 1, 'MemDim')
      bottom = walk(kid, x + 6, ky)
      if i < #ch then c:vline(x + 2, ky + 1, bottom + 2, 'MemDim') end
    end
    return bottom
  end

  c:put(1, y, 'classes', 'MemSection')
  y = y + 1
  for _, r in ipairs(roots) do y = walk(r, 1, y) + 1 end
  return y
end

-- ------------------------------------------------------------------------- the whole picture
local SIGNALS = {
  SIGSEGV = 'bad pointer: null, deleted, or out of bounds',
  SIGABRT = 'abort: failed assert, double delete, or uncaught throw',
  SIGFPE = 'divide by zero?', SIGXCPU = 'ran too long: infinite loop?',
  SIGXFSZ = 'printed too much', SIGBUS = 'bad memory access',
}

function M.draw(d, w, st, opts)
  opts = opts or {}
  index(d)
  local c = canvas(w)
  -- header
  local x = c:put(1, 0, '🌹', 'MemTitle')
  c:row(0).ch[x], x = '', x + 1 -- the emoji is two cells wide
  x = c:put(x + 1, 0, 'memory', 'MemSection')
  local s = d.stop or {}
  local status, shl
  local sp = opts.step -- replaying the run (memdiag.lua timeline)
  if sp then status, shl = ('step %d/%d%s'):format(sp.i, sp.n, (sp.line or 0) > 0 and (' · line ' .. sp.line) or ''), 'MemNote'
  elseif st.nomain then status, shl = 'no main() yet', 'MemNote'
  elseif s.reason == 'signal' then status, shl = (s.signal or 'crash') .. '  line ' .. (s.line or '?'), 'MemWarn'
  elseif s.reason == 'exited' then status, shl = 'ended before line ' .. (st.line or '?'), 'MemNote'
  elseif s.where == 'fnend' then status, shl = 'end of ' .. short_fn(d.frames and d.frames[1] and d.frames[1].fn or ''), 'MemNote'
  elseif s.where == 'line' then
    status, shl = st.after == 1 and ('after line ' .. st.line) or ('start of ' .. short_fn(d.frames and d.frames[1] and d.frames[1].fn or '')), 'MemNote'
  elseif st.line and st.line > 0 then status, shl = 'line ' .. st.line .. " doesn't run · end of main", 'MemNote'
  else status, shl = 'end of main', 'MemNote' end
  c:put(math.max(x + 2, w - width(status) - 1), 0, status, shl)
  local y = 2
  if sp then
    -- progress through the run, then what just happened
    local bw = w - 2
    local pos = sp.n > 1 and math.floor((sp.i - 1) / (sp.n - 1) * (bw - 1) + 0.5) or 0
    for k = 0, bw - 1 do
      c:put(1 + k, 1, k < pos and '━' or (k == pos and '●' or '─'), k <= pos and 'MemTitle' or 'MemDim')
    end
    local cx = c:put(1, 2, sp.playing and '▶ ' or '❚❚', 'MemTitle') + 1
    for _, piece in ipairs(sp.caption or {}) do
      if cx + width(piece[1]) > w - 1 then break end
      cx = c:put(cx, 2, piece[1], piece[2]) + 2
    end
    y = 4
    if sp.truncated then c:put(1, y, fit('(long run: showing the first ' .. sp.n .. ' steps)', w - 2), 'MemDim'); y = y + 1 end
  end
  if s.reason == 'signal' then
    local msg = SIGNALS[s.signal] or s.signal or ''
    local bw = math.min(w - 2, width(msg) + 6)
    c:box(1, y, bw, 3, 'MemWarn')
    c:put(3, y, ' ' .. (s.signal or 'crash') .. ' ', 'MemWarn')
    c:put(3, y + 1, fit(msg, bw - 4), 'MemWarn')
    y = y + 4
  end
  for _, n in ipairs(d.notes or {}) do c:put(1, y, fit(n, w - 2), 'MemDim'); y = y + 1 end

  -- columns
  local two = w >= 62
  local SW = two and math.floor((w - 13) / 2) or (w - 7)
  local HX = two and (SW + 7) or 1
  local HW = two and (w - HX - 6) or (w - 7)
  local LEFT = 1
  local lanes_l = two and { SW + 2, SW + 3, SW + 4, SW + 5 } or {}
  local lanes_r = { w - 3, w - 2, w - 1 }

  -- stack frames
  if not st.nomain then
    c:put(LEFT + 1, y, 'stack', 'MemDim')
    if two and #(d.heap or {}) > 0 then c:put(HX + 1, y, 'heap', 'MemDim') end
    y = y + 1
  end
  local sy = y
  local frames = (not st.nomain) and d.frames or {}
  local this_addrs = {}
  for i, fr in ipairs(frames) do
    for _, v in ipairs(fr.vars) do
      if v.building and this_addrs[v.addr] then v.children = nil end
    end
    for _, v in ipairs(fr.vars) do if v.name == 'this' and v.ptr then this_addrs[v.ptr] = true end end
    local b = boxed({ { ' ' .. short_fn(fr.fn) .. ' ', i == 1 and 'MemFn' or 'MemDim' } }, fr.vars, SW,
      { border = i == 1 and 'MemFrame' or 'MemBox', right = { ':' .. fr.line, 'MemAddr' }, empty = '·' })
    c:blit(b, LEFT, sy)
    sy = sy + b.h
  end
  if #(d.globals or {}) > 0 then
    local b = boxed({ { ' globals ', 'MemDim' } }, d.globals, SW, { dashed = true })
    c:blit(b, LEFT, sy + (#frames > 0 and 1 or 0))
    sy = sy + b.h + 1
  end

  -- heap blocks, in the order arrows reach them, each placed level with its first arrow
  local blocks_by_id, order, seen = {}, {}, {}
  for _, b in ipairs(P.heap) do blocks_by_id[b.id] = b end
  local function visit(b)
    if not seen[b.id] then seen[b.id] = true; order[#order + 1] = b end
  end
  local stack_anchors = vim.deepcopy(c.anchors)
  table.sort(stack_anchors, function(a, b) return a.y < b.y end)
  for _, a in ipairs(stack_anchors) do if a.target.kind == 'heap' then visit(a.target.block) end end
  local placed = {} -- id -> {x, y, w, h}
  local hy = two and y or (sy + 2)
  local heap_canvas = {}
  local qi = 1
  local function build(b)
    local title = { { ' ' .. b.id .. ' ', 'MemHeap' } }
    if b.type then title[#title + 1] = { short_type(b.type) .. (b.count and ('[' .. b.count .. ']') or '') .. ' ', 'MemType' } end
    local leak = not (b.from and #b.from > 0)
    local opts_ = { border = leak and 'MemWarn' or 'MemHeapBox', right = { b.size .. 'B', 'MemDim' },
      bottom = leak and { 'leak', 'MemWarn' } or (b.via and { b.via:gsub(' on line.*', ''), 'MemDim' }) or nil }
    if b.items and is_flat_list(b.items) then
      local vals = {}
      for _, k in ipairs(b.items) do vals[#vals + 1] = tostring(k.value) end
      local inner = strip(vals, HW - 4, nil, (b.count or 0) > #vals)
      local bc = boxed(title, {}, HW, opts_)
      local out = canvas(HW)
      out:blit(bc, 0, 0)
      -- grow the box around the strip
      local h = inner.h + 2
      local fresh = canvas(HW)
      fresh:box(0, 0, HW, h, opts_.border)
      for xx = 0, HW - 1 do
        local r0 = out.rows[0]
        if r0 and r0.ch[xx] and not r0.mask[xx] then fresh:put(xx, 0, r0.ch[xx], r0.hl[xx]) end
      end
      if opts_.bottom then local r = ' ' .. opts_.bottom[1] .. ' '; fresh:put(HW - 2 - width(r), h - 1, r, opts_.bottom[2]) end
      fresh:blit(inner, 2, 1)
      fresh.h = h
      return fresh
    end
    local kids = b.obj and (b.obj.children or { vim.tbl_extend('force', b.obj, { name = '' }) }) or b.items
    return boxed(title, kids, HW, vim.tbl_extend('force', opts_, { empty = b.type and '·' or 'raw bytes' }))
  end
  while qi <= #order or qi == 1 do
    if qi > #order then
      -- nothing pointed at from the stack: start with whatever is left
      for _, b in ipairs(P.heap) do if not seen[b.id] then visit(b) break end end
      if qi > #order then break end
    end
    local b = order[qi]
    qi = qi + 1
    local bc = build(b)
    local want = hy
    if two then
      for _, a in ipairs(stack_anchors) do
        if a.target.kind == 'heap' and a.target.block.id == b.id then want = math.max(hy, a.y - 1) break end
      end
    end
    c:blit(bc, HX, want)
    placed[b.id] = { x = HX, y = want, w = HW, h = bc.h }
    heap_canvas[b.id] = bc
    hy = want + bc.h + (two and 1 or 1)
    -- blocks this one points to come next
    for _, a in ipairs(bc.anchors) do if a.target.kind == 'heap' then visit(a.target.block) end end
    if qi > #order then
      for _, ob in ipairs(P.heap) do if not seen[ob.id] then visit(ob) end end
    end
  end
  -- deleted blocks that something still points at: a ghost box
  for _, a in ipairs(c.anchors) do
    if a.target.kind == 'freed' and not placed[a.target.block.id] then
      local f = a.target.block
      local g = canvas(HW)
      g:box(0, 0, HW, 3, 'MemWarn', true)
      g:put(2, 0, ' ' .. f.id .. ' ', 'MemWarn')
      g:put(2, 1, '✖ deleted :' .. f.line, 'MemWarn')
      g.h = 3
      local want = math.max(hy, two and (a.y - 1) or hy)
      c:blit(g, HX, want)
      placed[f.id] = { x = HX, y = want, w = HW, h = 3 }
      hy = want + 4
    end
  end
  local heap_label_y = hy
  if next(placed) and not two then c:put(HX + 1, sy + 1, 'heap', 'MemDim') end

  -- arrows
  local lane_of, nl, nr = {}, 0, 0
  for _, a in ipairs(c.anchors) do
    local t = a.target
    local id = (t.kind == 'heap' or t.kind == 'freed') and t.block.id
    local p = id and placed[id]
    if p then
      local hl = t.kind == 'freed' and 'MemWarn' or 'MemPtr'
      local ty = p.y + 1
      local from_heap = a.x >= HX and two
      if two and not from_heap then
        local key = 'L' .. id
        if not lane_of[key] then nl = nl + 1; lane_of[key] = lanes_l[(nl - 1) % #lanes_l + 1] end
        if a.y == ty then
          c:hline(a.x + 1, p.x - 2, a.y, hl)
          c:put(p.x - 1, ty, '▶', hl)
        else
          arrow(c, a.x, a.y, lane_of[key], p.x - 1, ty, '▶', hl)
        end
      else
        local key = 'R' .. id
        if not lane_of[key] then nr = nr + 1; lane_of[key] = lanes_r[(nr - 1) % #lanes_r + 1] end
        arrow(c, a.x, a.y, lane_of[key], p.x + p.w, ty, '◀', hl)
      end
    end
  end

  local bottom = math.max(c.h, heap_label_y + 1) + 1
  bottom = class_section(c, d, bottom, w)

  -- program output
  if d.output and d.output ~= '' then
    local lines = vim.split(d.output, '\n', { plain = true })
    if lines[#lines] == '' then lines[#lines] = nil end
    local first = math.max(1, #lines - 5)
    local bh = (#lines - first + 1) + 2
    local by = bottom + 1
    c:box(1, by, w - 3, bh, 'MemBox')
    c:put(3, by, ' output ', 'MemDim')
    for i = first, #lines do c:put(3, by + 1 + i - first, fit(lines[i], w - 7), 'MemString') end
    bottom = by + bh
  end

  -- call trace (t toggles it)
  if opts.trace and #(d.events or {}) > 0 then
    local ty = bottom + 1
    c:put(1, ty, 'trace', 'MemSection')
    ty = ty + 1
    local base = math.huge
    for _, e in ipairs(d.events) do base = math.min(base, e.d or 0) end
    for _, e in ipairs(d.events) do
      local ind = 2 + 2 * math.min(10, (e.d or 0) - base)
      if e.k == 'call' then
        local cls, rest = e.fn:match('^(.-)::(~?[%w_]+)%(')
        local tail = cls and cls:match('([%w_]+)$')
        if tail and rest == tail then c:put(ind, ty, '▸ ' .. short_fn(e.fn), 'MemCtor')
        elseif tail and rest == '~' .. tail then c:put(ind, ty, '◂ ' .. short_fn(e.fn), 'MemDtor')
        else c:put(ind, ty, '· ' .. short_fn(e.fn), 'MemFn') end
      elseif e.k == 'new' then c:put(ind, ty, '◆ ' .. e.id .. '  :' .. e.line, 'MemHeap')
      elseif e.k == 'delete' then c:put(ind, ty, '◇ ' .. e.id .. '  :' .. e.line, 'MemDtor')
      else c:put(ind, ty, '✖ bad delete  :' .. e.line, 'MemWarn') end
      ty = ty + 1
    end
    bottom = ty
  end
  local hint = opts.trace and 't hide trace' or 't trace'
  if sp then hint = '←/→ step · space ' .. (sp.playing and 'pause' or 'play') .. ' · 0/$ ends · esc live · ' .. hint
  elseif opts.replay_hint then hint = hint .. ' · ←/→ replay the run' end
  c:put(1, bottom + 1, fit(hint, w - 2), 'MemAddr')
  return c:render()
end

-- One big framed word, centered (DOES NOT COMPILE).
function M.banner(text, w, h)
  local c = canvas(w)
  local bw = width(text) + 8
  local x = math.max(0, math.floor((w - bw) / 2))
  local y = math.max(1, math.floor(h / 2) - 2)
  c:box(x, y, bw, 3, 'MemBig')
  c:put(x + 4, y + 1, text, 'MemBig')
  return c:render()
end

return M
