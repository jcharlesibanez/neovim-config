-- :checkhealth rose — the outside programs this config uses, and what stops working without each.
local M = {}

local TOOLS = {
  { 'Core', {
    { 'git', 'plugins, Git signs and :update' },
    { 'rg', 'searching text (<leader>fg)' },
    { 'fd', 'finding files faster' },
    { 'lazygit', '<leader>gg' },
    { 'python3', 'session records and the Quran reader' },
  } },
  { 'Code', {
    { 'g++', ':run and debugging C++' },
    { 'gdb', 'debugging C and C++ (14 or newer)' },
    { 'cmake', ':build' },
    { 'npm', 'installing web language servers' },
    { 'clang-format', 'formatting C and C++ (<leader>cf)' },
    { 'prettier', 'formatting web files (<leader>cf)' },
    { 'stylua', 'formatting Lua (<leader>cf)' },
  } },
  { 'Extras', {
    { 'magick', 'images and the LaTeX preview' },
    { 'mmdc', 'drawing Mermaid diagrams' },
    { 'latexmk', 'building LaTeX' },
    { 'mpv', 'Quran recitation' },
  } },
}

local function debugpy_ok()
  return vim.fn.executable(vim.fn.stdpath('data') .. '/mason/packages/debugpy/venv/bin/python') == 1
end

-- For the home screen: how many things were checked and the names of the missing ones.
-- Looked up once per session, since the screen redraws many times a second.
local cached
function M.summary()
  if cached then return cached end
  local total, missing = 1, {}
  for _, section in ipairs(TOOLS) do
    for _, tool in ipairs(section[2]) do
      total = total + 1
      if vim.fn.executable(tool[1]) == 0 then missing[#missing + 1] = tool[1] end
    end
  end
  if not debugpy_ok() then missing[#missing + 1] = 'debugpy' end
  cached = { total = total, missing = missing }
  return cached
end

function M.check()
  for _, section in ipairs(TOOLS) do
    vim.health.start('Rose: ' .. section[1])
    for _, tool in ipairs(section[2]) do
      if vim.fn.executable(tool[1]) == 1 then vim.health.ok(tool[1])
      else vim.health.warn(('%s not found: %s won\'t work'):format(tool[1], tool[2])) end
    end
  end
  vim.health.start('Rose: debugger')
  if debugpy_ok() then vim.health.ok('debugpy (Python)')
  else vim.health.warn('debugpy not found: run :MasonInstall debugpy') end
end

return M
