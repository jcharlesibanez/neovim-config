-- C/C++: a class, struct, union or enum body gets its closing `;` by itself.
--
--   class Foo {|        → class Foo {|};      (autopairs' `}` gets the `;`)
--   struct Bar { ... }| → struct Bar { ... };|  (typing the `}` yourself)
--
-- Treesitter decides what is a class body, so braces of functions, ifs,
-- lambdas and initialisers are left alone. Skipped on purpose: anonymous
-- structs (`struct { } x;`), typedefs (`typedef struct S { } S;`) and any
-- brace with text already after it. Backspacing the `;` away keeps it gone.
-- vim.g.cpp_auto_semicolon = false turns it off.
local M = {}
local api = vim.api

local SPECIFIERS = {
  class_specifier = true, struct_specifier = true,
  union_specifier = true, enum_specifier = true,
}

local deleting = false -- the last key removed text: don't put the `;` back

local function class_body_at(buf, row, col)
  local ok, node = pcall(vim.treesitter.get_node, { bufnr = buf, pos = { row, col }, ignore_injections = true })
  if not ok or not node then return nil end
  for _ = 1, 4 do
    if SPECIFIERS[node:type()] then
      local body = node:field('body')[1]
      if not body or not node:field('name')[1] then return nil end
      local p = node:parent()
      if p and p:type() == 'type_definition' then return nil end
      local sr, sc = node:range() -- mid-typing the tree may not show the typedef yet
      local head = (api.nvim_buf_get_lines(buf, sr, sr + 1, false)[1] or ''):sub(1, sc)
      if head:match('typedef') then return nil end
      return body
    end
    node = node:parent()
    if not node then return nil end
  end
end

local function check(buf)
  if vim.g.cpp_auto_semicolon == false or deleting then return end
  local row, col = unpack(api.nvim_win_get_cursor(0))
  row = row - 1
  local line = api.nvim_get_current_line()
  local before, at = line:sub(col, col), line:sub(col + 1, col + 1)
  -- Only right after a brace appears: `{|}` (autopairs) or `}|` (typed).
  local brace_col
  if before == '{' and at == '}' then brace_col = col
  elseif before == '}' then brace_col = col - 1
  else return end

  local ok, parser = pcall(vim.treesitter.get_parser, buf)
  if not ok or not parser then return end
  parser:parse({ row, row + 1 })
  local body = class_body_at(buf, row, brace_col)
  if not body then return end
  local _, _, er, ec = body:range() -- exclusive end, just after the `}`
  if er ~= row or ec ~= brace_col + 1 then return end
  if line:sub(ec, ec) ~= '}' then return end
  if not line:sub(ec + 1):match('^%s*$') then return end -- `;`, a name, a comment…

  api.nvim_buf_set_text(buf, row, ec, row, ec, { ';' })
  if col == ec then api.nvim_win_set_cursor(0, { row + 1, ec + 1 }) end -- typed `}`: hop past the `;`
end

function M.setup()
  local ns = api.nvim_create_namespace('cppsemi')
  local bs = { [vim.keycode('<BS>')] = true, [vim.keycode('<C-h>')] = true,
    [vim.keycode('<C-w>')] = true, [vim.keycode('<C-u>')] = true, [vim.keycode('<Del>')] = true }
  vim.on_key(function(key, typed)
    local k = typed ~= nil and typed ~= '' and typed or key
    if api.nvim_get_mode().mode:sub(1, 1) == 'i' then deleting = bs[k] or false end
  end, ns)

  local group = api.nvim_create_augroup('dreamcore_cppsemi', { clear = true })
  api.nvim_create_autocmd('FileType', {
    group = group, pattern = { 'c', 'cpp' },
    callback = function(ev)
      if vim.b[ev.buf].cppsemi then return end
      vim.b[ev.buf].cppsemi = true
      api.nvim_create_autocmd('TextChangedI', {
        group = group, buffer = ev.buf,
        callback = function() check(ev.buf) end,
      })
    end,
  })
end

return M
