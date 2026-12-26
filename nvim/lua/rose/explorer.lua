-- File explorer: a see-through float in the middle of the screen.
--
-- Only the path you walked is open. Each folder on it is drawn in bold red, and one red
-- line runs down through the turns you took; every other folder stays closed and shows how
-- many items it holds. The right side previews the file (or folder) under the cursor.
--
--   j / k   move between items in the same folder     h   up a level (past the top too)
--   l / ⏎   go into a folder, or open a file           H   back to the top folder
--   /       filter this folder                         f   fuzzy-find anywhere, then jump to it
--   a       new file or folder (name/ for a folder)    r   rename     d   move to the trash
--   .       show / hide dotfiles                       q / Esc   close
--
-- Files open in the window it was opened from.
local M = {}
local api, uv = vim.api, vim.uv or vim.loop

local RED, NAME, DIM, PIPE = '#ff1a3a', '#ff7a8c', '#6b7280', '#623540'

local function set_highlights()
  local hl = function(name, spec) api.nvim_set_hl(0, name, spec) end
  hl('ExplorerBorder',   { fg = RED })
  hl('ExplorerPipe',     { fg = RED })                    -- the red line along your path
  hl('ExplorerPipeDim',  { fg = PIPE })                   -- every other tree line
  hl('ExplorerPath',     { fg = RED, bold = true })       -- folders on your path
  hl('ExplorerDir',      { fg = NAME })
  hl('ExplorerFile',     { link = 'Normal' })
  hl('ExplorerHidden',   { fg = '#c25a6c' })              -- dotfiles, as in the old sidebar
  hl('ExplorerCursor',   { fg = '#ffffff', bold = true }) -- no bar behind it: the desktop shows through
  hl('ExplorerCount',    { fg = DIM })
  hl('ExplorerLevel',    { fg = PIPE })
  hl('ExplorerTitle',    { fg = RED, bold = true })
  hl('ExplorerTitleSep', { fg = '#8a6168' })
  hl('ExplorerTitleNum', { fg = '#ffffff', bold = true })
  hl('ExplorerKey',      { fg = '#ff7a8c' })
  hl('ExplorerHint',     { fg = RED })
  hl('ExplorerMeta',     { fg = DIM })
  hl('ExplorerGitMod',   { fg = '#5fd4c4' })              -- the theme's teal
  hl('ExplorerGitNew',   { fg = '#9ccc7a' })              -- the theme's green
  hl('ExplorerGitDel',   { fg = '#ff3d5c' })
end

-- ── File system ─────────────────────────────────────────────────────────────────────
local SKIP = { ['.git'] = true, ['.DS_Store'] = true }
local S -- state of the open explorer, nil when closed
local cache = {}

local function is_dir(path)
  local st = uv.fs_stat(path)
  return st and st.type == 'directory'
end

local function list(dir)
  local key = dir .. (S and S.hidden and '\0h' or '')
  if cache[key] then return cache[key] end
  local items = {}
  local handle = uv.fs_scandir(dir)
  while handle do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then break end
    if not SKIP[name] and (S.hidden or name:sub(1, 1) ~= '.') then
      local path = dir == '/' and '/' .. name or dir .. '/' .. name
      if kind == 'link' then kind = is_dir(path) and 'directory' or 'file' end
      items[#items + 1] = { name = name, path = path, dir = kind == 'directory' }
    end
  end
  table.sort(items, function(a, b)
    if a.dir ~= b.dir then return a.dir end
    return a.name:lower() < b.name:lower()
  end)
  cache[key] = items
  return items
end

local function parent(dir) return dir == '/' and '/' or vim.fs.dirname(dir) end
local function basename(path) return path == '/' and '/' or vim.fs.basename(path) end

-- Git marks for changed files: M changed, + new, D deleted. Read in the background.
local function load_git(root)
  vim.system({ 'git', '-C', root, 'rev-parse', '--show-toplevel' }, { text = true }, function(top)
    local toplevel = vim.trim(top.stdout or '')
    if top.code ~= 0 or toplevel == '' then return end
    vim.system({ 'git', '-C', toplevel, 'status', '--porcelain', '-z', '--untracked-files=all' }, { text = true }, function(res)
      if res.code ~= 0 then return end
      local marks = {}
      local parts = vim.split(res.stdout or '', '\0', { plain = true })
      local i = 1
      while i <= #parts do
        local entry = parts[i]
        if #entry > 3 then
          local xy, rel = entry:sub(1, 2), entry:sub(4)
          local mark = (xy == '??' or xy:find('A')) and '+' or xy:find('D') and 'D' or 'M'
          marks[toplevel .. '/' .. rel] = mark
          if xy:find('[RC]') then i = i + 1 end -- a rename is followed by its old name
        end
        i = i + 1
      end
      vim.schedule(function()
        if S and S.root then S.git = marks; M.render() end
      end)
    end)
  end)
end

-- ── Drawing helpers ─────────────────────────────────────────────────────────────────
-- A line is built from chunks { text, highlight }; extmarks are placed by byte offset.
local function put(buf, ns, row, chunks)
  local text, marks = '', {}
  for _, c in ipairs(chunks) do
    if c[2] then marks[#marks + 1] = { #text, #text + #c[1], c[2] } end
    text = text .. c[1]
  end
  return text, marks
end

local function write(buf, ns, rows)
  local lines, all = {}, {}
  for i, chunks in ipairs(rows) do
    local text, marks = put(buf, ns, i - 1, chunks)
    lines[i] = text
    all[i] = marks
  end
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for i, marks in ipairs(all) do
    for _, m in ipairs(marks) do
      api.nvim_buf_set_extmark(buf, ns, i - 1, m[1], { end_col = m[2], hl_group = m[3] })
    end
  end
end

local function width(chunks)
  local w = 0
  for _, c in ipairs(chunks) do w = w + vim.fn.strdisplaywidth(c[1]) end
  return w
end

-- Centre a run of chunks in a horizontal border of `w` cells, e.g. ┌── title ──┐.
local function border_row(w, left, right, label)
  local lw = label and width(label) or 0
  if lw > w - 4 then label, lw = nil, 0 end
  local before = math.floor((w - 2 - lw) / 2)
  local row = { { left .. string.rep('─', before), 'ExplorerBorder' } }
  if label then vim.list_extend(row, label) end
  row[#row + 1] = { string.rep('─', w - 2 - lw - before) .. right, 'ExplorerBorder' }
  return row
end

-- ── Tree ────────────────────────────────────────────────────────────────────────────
local function current_dir() return S.trunk[#S.trunk] end

local function children()
  local items = list(current_dir())
  if S.filter == '' then return items end
  local names = vim.tbl_map(function(it) return it.name end, items)
  local matched = vim.fn.matchfuzzy(names, S.filter)
  local by_name = {}
  for _, it in ipairs(items) do by_name[it.name] = it end
  return vim.tbl_map(function(n) return by_name[n] end, matched)
end

local function selected()
  local items = children()
  S.sel = math.max(1, math.min(S.sel, #items))
  return items[S.sel], items
end

local function count_label(dir)
  local ok, items = pcall(list, dir)
  return ok and tostring(#items) or ''
end

local GIT_HL = { M = 'ExplorerGitMod', ['+'] = 'ExplorerGitNew', D = 'ExplorerGitDel' }

local function tree_rows()
  local rows, cursor_row, cursor_col = {}, 1, 0
  local sel = selected()
  local depth = #S.trunk - 1
  -- Root row.
  rows[1] = { chunks = { { '0 ', 'ExplorerLevel' }, { basename(S.trunk[1]) .. '/', 'ExplorerPath' } } }
  if depth == 0 and not sel then cursor_row = 1 end
  -- `rails[c]` is true when level c still has items below the path, so a dim │ keeps going.
  local rails = {}
  local function emit(level)
    local dir = S.trunk[level]
    local items = level == #S.trunk and children() or list(dir)
    local next_path = level < #S.trunk and S.trunk[level + 1] or (sel and sel.path)
    local path_index = 0
    for j, it in ipairs(items) do if it.path == next_path then path_index = j end end
    if #items == 0 then
      local prefix = {}
      for c = 1, level - 1 do prefix[#prefix + 1] = { rails[c] and '│   ' or '    ', 'ExplorerPipeDim' } end
      rows[#rows + 1] = { chunks = vim.list_extend({ { '  ', nil } }, vim.list_extend(prefix, {
        { '└── ', 'ExplorerPipeDim' }, { S.filter ~= '' and 'no match' or 'empty', 'ExplorerCount' } })) }
      return
    end
    for j, it in ipairs(items) do
      local last, on_path = j == #items, it.path == next_path
      local chunks = { { on_path and (tostring(level) .. ' ') or '  ', 'ExplorerLevel' } }
      if on_path and #tostring(level) > 1 then chunks[1][1] = tostring(level) end
      for c = 1, level - 1 do
        chunks[#chunks + 1] = { rails[c] and '│   ' or '    ', 'ExplorerPipeDim' }
      end
      if on_path then
        -- The red line turns here and stops: no red stub hangs below the corner.
        chunks[#chunks + 1] = { '└── ', 'ExplorerPipe' }
      elseif j < path_index then
        -- The red line passes this item on its way down; the item's own branch is dim.
        chunks[#chunks + 1] = { '│', 'ExplorerPipe' }
        chunks[#chunks + 1] = { '── ', 'ExplorerPipeDim' }
      else
        chunks[#chunks + 1] = { last and '└── ' or '├── ', 'ExplorerPipeDim' }
      end
      local hl = it.dir and 'ExplorerDir' or 'ExplorerFile'
      if it.name:sub(1, 1) == '.' then hl = 'ExplorerHidden' end
      local is_cursor = on_path and level == #S.trunk
      if is_cursor then hl = 'ExplorerCursor' elseif on_path then hl = 'ExplorerPath' end
      if is_cursor then
        cursor_col = 1 -- the space every row starts with (added below)
        for _, c in ipairs(chunks) do cursor_col = cursor_col + #c[1] end
      end
      chunks[#chunks + 1] = { it.name .. (it.dir and '/' or ''), hl }
      local meta
      if it.dir and not (on_path and level < #S.trunk) then meta = { count_label(it.path), 'ExplorerCount' } end
      local mark = S.git and S.git[it.path]
      if mark then meta = { mark, GIT_HL[mark] } end
      rows[#rows + 1] = { chunks = chunks, meta = meta, item = level == #S.trunk and j or nil }
      if is_cursor then cursor_row = #rows end
      if on_path and level < #S.trunk then
        rails[level] = not last
        emit(level + 1)
      end
    end
  end
  emit(1)
  -- Line the counts and git marks up in one column.
  local col = 0
  for _, r in ipairs(rows) do if r.meta then col = math.max(col, width(r.chunks)) end end
  col = math.min(col + 2, math.max(S.tree_w - 4, 1))
  local out = {}
  for i, r in ipairs(rows) do
    local chunks = r.chunks
    if r.meta and r.meta[1] ~= '' then
      chunks = vim.list_extend(vim.list_extend({}, chunks), { { string.rep(' ', math.max(2, col - width(chunks))) }, r.meta })
    end
    -- Relative numbers for the items j and k move through, so you can aim 5j; the selected one
    -- shows its own position.
    local number, group = '', 'ExplorerCount'
    if r.item == S.sel then number, group = tostring(r.item), 'ExplorerTitleNum'
    elseif r.item then number = tostring(math.abs(r.item - S.sel)) end
    local gutter = (' %3s '):format(number)
    if i == cursor_row then cursor_col = cursor_col - 1 + #gutter end
    out[i] = vim.list_extend({ { gutter, group } }, chunks)
  end
  return out, cursor_row, cursor_col
end

-- ── Preview ─────────────────────────────────────────────────────────────────────────
local function ago(sec)
  local d = os.time() - sec
  if d < 60 then return 'just now' end
  if d < 3600 then return math.floor(d / 60) .. 'm ago' end
  if d < 86400 then return math.floor(d / 3600) .. 'h ago' end
  if d < 86400 * 30 then return math.floor(d / 86400) .. 'd ago' end
  return os.date('%Y-%m-%d', sec)
end

local function set_preview(lines, header, path)
  local buf = S.bufs.preview
  pcall(vim.treesitter.stop, buf)
  vim.bo[buf].syntax = ''
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, S.ns, 0, -1)
  if api.nvim_win_is_valid(S.wins.preview) then
    vim.wo[S.wins.preview].winbar = '%#ExplorerMeta# ' .. header:gsub('%%', '%%%%')
    api.nvim_win_set_cursor(S.wins.preview, { 1, 0 })
  end
  if not path then return end
  -- Colour the code without setting 'filetype', so no LSP or ftplugin starts for a preview.
  local ft = vim.filetype.match({ filename = path, contents = lines })
  if not ft then return end
  local lang = vim.treesitter.language.get_lang(ft)
  if not (lang and pcall(vim.treesitter.start, buf, lang)) then vim.bo[buf].syntax = ft end
end

local function preview()
  local item = selected()
  require('rose.notes').focus(item and item.path or current_dir())
  if not item then return set_preview({}, basename(current_dir()) .. '/  ·  empty', nil) end
  local st = uv.fs_stat(item.path)
  if item.dir then
    local ok, items = pcall(list, item.path)
    items = ok and items or {}
    local lines = {}
    for i, it in ipairs(items) do
      lines[i] = (i == #items and '└── ' or '├── ') .. it.name .. (it.dir and '/' or '')
    end
    set_preview(lines, ('%s/  ·  %d items'):format(item.name, #items), nil)
    local buf = S.bufs.preview
    for i, it in ipairs(items) do
      api.nvim_buf_set_extmark(buf, S.ns, i - 1, 0, { end_col = #'├── ', hl_group = 'ExplorerPipeDim' })
      api.nvim_buf_set_extmark(buf, S.ns, i - 1, #'├── ', { end_row = i - 1, end_col = #lines[i],
        hl_group = it.dir and 'ExplorerDir' or 'ExplorerFile' })
    end
    return
  end
  local when = st and ('  ·  modified ' .. ago(st.mtime.sec)) or ''
  if st and st.size > 2 * 1024 * 1024 then
    return set_preview({ '', '  too big to preview' }, item.name .. ('  ·  %.1f MB'):format(st.size / 1048576) .. when, nil)
  end
  local ok, lines = pcall(vim.fn.readfile, item.path)
  if not ok then return set_preview({ '', "  can't read this file" }, item.name, nil) end
  local head = table.concat(lines, '\n', 1, math.min(#lines, 50))
  if head:find('\0') or head:find('\n', 1, true) and head:find('[\1-\8\14-\31]') then
    return set_preview({ '', '  binary file' }, item.name .. when, nil)
  end
  local total = #lines
  if total > 1000 then lines = vim.list_slice(lines, 1, 1000) end
  set_preview(lines, ('%s  ·  %d lines%s'):format(item.name, total, when), item.path)
end

-- ── Frame, prompt, footer ───────────────────────────────────────────────────────────
local HINTS = { { 'h', 'up' }, { 'l', 'into' }, { 'j/k', 'move' }, { '⏎', 'open' }, { '/', 'filter' },
  { 'f', 'find' }, { 'a', 'new' }, { 'r', 'rename' }, { 'd', 'delete' }, { 'H', 'top' }, { 'q', 'close' } }

local function frame_rows()
  local w, h, tw = S.w, S.h, S.tree_w
  local title = { { ' explorer ', 'ExplorerTitle' } }
  -- Key hints in the bottom border; on a narrow screen the last ones are left out.
  local footer
  for n = #HINTS, 1, -1 do
    footer = { { ' ' } }
    for i = 1, n do
      if i > 1 then footer[#footer + 1] = { ' · ', 'ExplorerTitleSep' } end
      footer[#footer + 1] = { HINTS[i][1] .. ' ', 'ExplorerKey' }
      footer[#footer + 1] = { HINTS[i][2], 'ExplorerHint' }
    end
    footer[#footer + 1] = { ' ' }
    if width(footer) <= w - 4 then break end
  end
  local rows = { border_row(w, '┌', '┐', title) }
  rows[2] = { { '│', 'ExplorerBorder' }, { string.rep(' ', w - 2) }, { '│', 'ExplorerBorder' } }
  rows[3] = { { '├' .. string.rep('─', tw) .. '┬' .. string.rep('─', w - tw - 3) .. '┤', 'ExplorerBorder' } }
  for r = 4, h - 1 do
    rows[r] = { { '│', 'ExplorerBorder' }, { string.rep(' ', tw) }, { '│', 'ExplorerBorder' },
      { string.rep(' ', w - tw - 3) }, { '│', 'ExplorerBorder' } }
  end
  rows[h] = border_row(w, '└', '┘', width(footer) <= w - 4 and footer or nil)
  return rows
end

local function prompt_text()
  local home = vim.fn.fnamemodify(current_dir(), ':~')
  return home == '/' and '/' or home .. '/'
end

local function draw_prompt()
  local buf = S.bufs.prompt
  api.nvim_buf_clear_namespace(buf, S.ns, 0, -1)
  api.nvim_buf_set_extmark(buf, S.ns, 0, 0, { virt_text_pos = 'inline', right_gravity = false,
    virt_text = { { '❯ ', 'ExplorerPipe' }, { prompt_text() .. ' ', 'ExplorerMeta' } } })
  if S.filter == '' then
    api.nvim_buf_set_extmark(buf, S.ns, 0, 0, { virt_text_pos = 'eol', virt_text = { { 'type / to filter…', 'ExplorerPipeDim' } } })
  end
end

function M.render()
  if not S then return end
  local rows, cursor, col = tree_rows()
  write(S.bufs.tree, S.ns, rows)
  if api.nvim_win_is_valid(S.wins.tree) then
    pcall(api.nvim_win_set_cursor, S.wins.tree, { cursor, col })
  end
  draw_prompt()
  preview()
end

-- ── Moving around ───────────────────────────────────────────────────────────────────
local function index_of(items, path)
  for i, it in ipairs(items) do if it.path == path then return i end end
  return 1
end

local function clear_filter()
  S.filter = ''
  vim.bo[S.bufs.prompt].modifiable = true
  api.nvim_buf_set_lines(S.bufs.prompt, 0, -1, false, { '' })
end

-- Show `path` in the tree: walk the path down to it from the top folder.
local function reveal(path)
  local root = S.trunk[1]
  local inside = root == '/' and path:sub(1, 1) == '/' or path:sub(1, #root + 1) == root .. '/'
  if path ~= root and not inside then
    S.trunk = { is_dir(path) and path or parent(path) }
    S.sel = 1
    return
  end
  local trunk, dir = {}, parent(path)
  while dir ~= root and #dir > #root do table.insert(trunk, 1, dir); dir = parent(dir) end
  table.insert(trunk, 1, root)
  S.trunk = trunk
  S.sel = index_of(children(), path)
end

local function move(delta)
  local _, items = selected()
  if #items == 0 then return end
  S.sel = (S.sel - 1 + delta) % #items + 1
  M.render()
end

local function go_up()
  local from = current_dir()
  clear_filter()
  if #S.trunk > 1 then
    table.remove(S.trunk)
  elseif from ~= '/' then
    S.trunk = { parent(from) } -- climb past the folder you started in
  else
    return
  end
  S.sel = index_of(children(), from)
  M.render()
end

local function open_file(path)
  local origin = S.origin
  M.close()
  if origin and api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
  vim.cmd.edit(vim.fn.fnameescape(path))
end

local function go_in()
  local item = selected()
  if not item then return end
  if not item.dir then return open_file(item.path) end
  clear_filter()
  table.insert(S.trunk, item.path)
  S.sel = 1
  M.render()
end

local function refresh()
  cache = {}
  M.render()
end

local function new_item()
  local dir = current_dir()
  local after = function(path)
    if not path then return end
    refresh()
    -- Select what was made (or the first folder of it, for nested names).
    local rel = path:sub(#dir + 2)
    S.sel = index_of(children(), dir .. '/' .. rel:match('^[^/]+'))
    M.render()
  end
  vim.ui.input({ prompt = 'New: folder/ or file.ext ' }, function(name)
    if not name or vim.trim(name) == '' then return end
    local path, result = require('rose.files').create(dir, name)
    if not path then return vim.notify(result, vim.log.levels.WARN, { title = 'New item' }) end
    vim.schedule(function() after(path) end)
  end)
end

local function rename_item()
  local item = selected()
  if not item then return end
  vim.ui.input({ prompt = 'Rename to ', default = item.name }, function(name)
    name = name and vim.trim(name) or ''
    if name == '' or name == item.name then return end
    if name:find('/') then return vim.notify('Use a name without /', vim.log.levels.WARN) end
    local to = parent(item.path) .. '/' .. name
    if uv.fs_lstat(to) then return vim.notify(name .. ' already exists', vim.log.levels.WARN) end
    local ok, err = uv.fs_rename(item.path, to)
    if not ok then return vim.notify(err, vim.log.levels.ERROR) end
    -- Buffers showing the old file follow it to the new name.
    for _, b in ipairs(api.nvim_list_bufs()) do
      local n = api.nvim_buf_get_name(b)
      if n == item.path or n:sub(1, #item.path + 1) == item.path .. '/' then
        api.nvim_buf_set_name(b, to .. n:sub(#item.path + 1))
      end
    end
    vim.schedule(function() refresh(); S.sel = index_of(children(), to); M.render() end)
  end)
end

local function delete_item()
  local item = selected()
  if not item then return end
  local what = item.name .. (item.dir and '/' or '')
  if vim.fn.confirm('Move ' .. what .. ' to the Trash?', '&Yes\n&No', 2) ~= 1 then return end
  local done = function(ok, err)
    if not ok then return vim.notify('Could not delete ' .. what .. ': ' .. (err or ''), vim.log.levels.ERROR) end
    refresh()
  end
  if vim.fn.executable('trash') == 1 then
    local res = vim.system({ 'trash', item.path }, { text = true }):wait()
    done(res.code == 0, res.stderr)
  else
    done(vim.fn.delete(item.path, item.dir and 'rf' or '') == 0)
  end
end

local function find_anywhere()
  local root, origin = S.trunk[1], S.origin
  M.close()
  Snacks.picker.files({ cwd = root, hidden = true, confirm = function(picker, item)
    picker:close()
    if not item then return end
    local path = vim.fs.normalize(Snacks.picker.util.path(item))
    vim.schedule(function() M.open({ root = root, reveal = path, origin = origin }) end)
  end })
end

-- ── Windows ─────────────────────────────────────────────────────────────────────────
local function scratch(ft)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = ft
  return buf
end

local CLEAR = 'Normal:PickerClear,NormalFloat:PickerClear,FloatBorder:PickerClearBorder,EndOfBuffer:PickerClear,'
  .. 'WinBar:PickerClear,WinBarNC:PickerClear,CursorLine:PickerClear'

local function float(buf, row, col, w, h, z, focusable)
  local win = api.nvim_open_win(buf, false, { relative = 'editor', row = row, col = col, width = math.max(w, 1),
    height = math.max(h, 1), style = 'minimal', border = 'none', zindex = z, focusable = focusable })
  vim.wo[win].winhighlight = CLEAR
  vim.wo[win].winblend = 0
  vim.wo[win].wrap = false
  vim.wo[win].fillchars = 'eob: '
  return win
end

local function geometry()
  local cols, lines = vim.o.columns, vim.o.lines - vim.o.cmdheight - 1
  local w = math.min(math.max(math.floor(cols * 0.8), 50), cols - 2)
  local h = math.min(math.max(math.floor(lines * 0.8), 12), lines - 1)
  local tree_w = math.max(math.floor((w - 3) * 0.45), 20)
  return w, h, tree_w, math.floor((lines - h) / 2), math.floor((cols - w) / 2)
end

local function layout()
  local w, h, tw, row, col = geometry()
  S.w, S.h, S.tree_w = w, h, tw
  local specs = {
    frame = { row, col, w, h, 60, false },
    prompt = { row + 1, col + 2, w - 4, 1, 61, true },
    tree = { row + 3, col + 1, tw, h - 4, 61, true },
    -- The preview's header line is its winbar, which takes the window's first row.
    preview = { row + 3, col + tw + 3, w - tw - 5, h - 4, 61, false },
  }
  for name, s in pairs(specs) do
    local win = S.wins[name]
    if win and api.nvim_win_is_valid(win) then
      api.nvim_win_set_config(win, { relative = 'editor', row = s[1], col = s[2], width = math.max(s[3], 1), height = math.max(s[4], 1) })
    else
      S.wins[name] = float(S.bufs[name], unpack(s))
    end
  end
  write(S.bufs.frame, S.ns, frame_rows())
  vim.wo[S.wins.tree].cursorline = false
  vim.wo[S.wins.preview].number = false
end

function M.close()
  if not S then return end
  local s = S
  S = nil
  require('rose.notes').focus(nil)
  pcall(api.nvim_del_augroup_by_id, s.group)
  if api.nvim_get_mode().mode:match('^i') then vim.cmd.stopinsert() end
  for _, win in pairs(s.wins) do
    if api.nvim_win_is_valid(win) then pcall(api.nvim_win_close, win, true) end
  end
  if s.origin and api.nvim_win_is_valid(s.origin) then pcall(api.nvim_set_current_win, s.origin) end
end

function M.is_open() return S ~= nil end

local function keymaps()
  local tree, prompt = S.bufs.tree, S.bufs.prompt
  local map = function(buf, lhs, fn, desc, mode)
    vim.keymap.set(mode or 'n', lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end
  -- A single step wraps around the ends; with a count (5j) it stops at the first or last item.
  local function step(direction)
    local n, count = #select(2, selected()), vim.v.count
    if count == 0 then return move(direction) end
    if n > 0 then move(math.max(1, math.min(n, S.sel + direction * count)) - S.sel) end
  end
  for _, k in ipairs({ 'j', '<Down>', '<C-n>' }) do map(tree, k, function() step(1) end, 'Next item') end
  for _, k in ipairs({ 'k', '<Up>', '<C-p>' }) do map(tree, k, function() step(-1) end, 'Previous item') end
  for _, k in ipairs({ 'h', '<Left>', '-', '<BS>' }) do map(tree, k, go_up, 'Up a level') end
  for _, k in ipairs({ 'l', '<Right>', '<CR>', 'o' }) do map(tree, k, go_in, 'Into folder / open file') end
  map(tree, 'gg', function() S.sel = 1; M.render() end, 'First item')
  map(tree, 'G', function() S.sel = #children(); M.render() end, 'Last item')
  map(tree, 'H', function()
    local below = S.trunk[2]
    clear_filter()
    S.trunk = { S.trunk[1] }
    S.sel = below and index_of(children(), below) or 1
    M.render()
  end, 'Top folder')
  map(tree, '/', function()
    api.nvim_set_current_win(S.wins.prompt)
    vim.cmd.startinsert({ bang = true })
  end, 'Filter this folder')
  map(tree, 'f', find_anywhere, 'Find anywhere')
  map(tree, 'a', new_item, 'New file / folder')
  map(tree, 'n', new_item, 'New file / folder')
  map(tree, 'r', rename_item, 'Rename')
  map(tree, 'd', delete_item, 'Move to Trash')
  map(tree, '.', function()
    S.hidden = not S.hidden
    local item = selected()
    S.sel = item and index_of(children(), item.path) or 1
    M.render()
  end, 'Show / hide dotfiles')
  map(tree, 'R', refresh, 'Reload')
  map(tree, 'y', function()
    local item = selected()
    if item then vim.fn.setreg('+', item.path); vim.notify('Copied ' .. vim.fn.fnamemodify(item.path, ':~')) end
  end, 'Copy path')
  for _, k in ipairs({ 'q', '<Esc>' }) do map(tree, k, M.close, 'Close') end
  -- Preview scrolling from the tree.
  map(tree, '<C-d>', function() api.nvim_win_call(S.wins.preview, function() vim.cmd('normal! \4') end) end, 'Scroll preview')
  map(tree, '<C-u>', function() api.nvim_win_call(S.wins.preview, function() vim.cmd('normal! \21') end) end, 'Scroll preview')

  -- Filter box: typing narrows this folder; Enter opens, Esc goes back to the tree.
  local back = function()
    vim.cmd.stopinsert()
    if S then api.nvim_set_current_win(S.wins.tree) end
  end
  map(prompt, '<Esc>', back, 'Back to the tree', { 'i', 'n' })
  map(prompt, '<CR>', function() back(); vim.schedule(go_in) end, 'Open', { 'i', 'n' })
  map(prompt, '<Down>', function() move(1) end, 'Next item', 'i')
  map(prompt, '<C-n>', function() move(1) end, 'Next item', 'i')
  map(prompt, '<Up>', function() move(-1) end, 'Previous item', 'i')
  map(prompt, '<C-p>', function() move(-1) end, 'Previous item', 'i')
end

-- opts: root (top folder, default cwd), reveal (path to start on), origin (window files open in).
function M.open(opts)
  opts = opts or {}
  if S then M.close() end
  set_highlights()
  local origin = opts.origin or api.nvim_get_current_win()
  if api.nvim_win_get_config(origin).relative ~= '' then
    for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
      if api.nvim_win_get_config(w).relative == '' then origin = w break end
    end
  end
  local root = vim.fs.normalize(opts.root or vim.fn.getcwd())
  S = {
    root = root, trunk = { root }, sel = 1, filter = '', hidden = true,
    origin = origin,
    ns = api.nvim_create_namespace('rose.explorer'),
    bufs = { frame = scratch('rose_explorer_frame'), prompt = scratch('rose_explorer_prompt'),
      tree = scratch('rose_explorer'), preview = scratch('rose_explorer_preview') },
    wins = {},
  }
  cache = {}
  vim.bo[S.bufs.prompt].buftype = 'nofile'
  local reveal_path = opts.reveal
  if not reveal_path then
    local name = api.nvim_buf_get_name(api.nvim_win_get_buf(origin))
    if name ~= '' and vim.bo[api.nvim_win_get_buf(origin)].buftype == '' then reveal_path = vim.fs.normalize(name) end
  end
  if reveal_path and uv.fs_stat(reveal_path) then reveal(reveal_path) end

  layout()
  keymaps()
  M.render()
  api.nvim_set_current_win(S.wins.tree)
  load_git(S.trunk[1])

  S.group = api.nvim_create_augroup('rose.explorer', { clear = true })
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, { group = S.group, buffer = S.bufs.prompt, callback = function()
    if not S then return end
    local filter = vim.trim(api.nvim_buf_get_lines(S.bufs.prompt, 0, 1, false)[1] or '')
    if filter == S.filter then return end -- e.g. clear_filter() emptied it already
    S.filter = filter
    S.sel = 1
    M.render()
  end })
  api.nvim_create_autocmd('VimResized', { group = S.group, callback = function()
    if S then layout(); M.render() end
  end })
  -- Leaving for another window (a click) closes the explorer.
  api.nvim_create_autocmd('WinEnter', { group = S.group, callback = function()
    vim.schedule(function()
      if not S then return end
      local cur = api.nvim_get_current_win()
      for _, w in pairs(S.wins) do if w == cur then return end end
      if api.nvim_win_get_config(cur).relative ~= '' then return end -- an input box over it
      S.origin = nil
      M.close()
    end)
  end })
  api.nvim_create_autocmd('WinClosed', { group = S.group, callback = function(ev)
    if not S then return end
    for _, w in pairs(S.wins) do
      if tostring(w) == ev.match then return vim.schedule(M.close) end
    end
  end })
end

function M.toggle(opts)
  if S then M.close() else M.open(opts) end
end

return M
