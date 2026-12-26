-- Makes a picker see-through (files, grep, the explorer sidebar): other pickers get a solid backdrop
-- (plugins/ui.lua), these point their windows at the PickerClear* groups instead.
-- Snacks sets its own highlights again just after showing, so it is applied a few times.
local M = {}

local MAP = { NormalFloat = 'PickerClear', FloatBorder = 'PickerClearBorder', FloatTitle = 'PickerClearTitle' }

local function clear(picker)
  if picker.closed or not picker.layout then return end
  local wins = {}
  for _, w in pairs(picker.layout.wins or {}) do wins[#wins + 1] = w.win end
  for _, w in pairs(picker.layout.box_wins or {}) do wins[#wins + 1] = w.win end
  if picker.layout.root then wins[#wins + 1] = picker.layout.root.win end
  for _, win in ipairs(wins) do
    if win and vim.api.nvim_win_is_valid(win) then
      local wh = vim.wo[win].winhighlight
      for k, v in pairs(MAP) do
        if wh:find('%f[%w]' .. k .. ':') then wh = wh:gsub('%f[%w]' .. k .. ':[^,]*', k .. ':' .. v)
        else wh = (wh == '' and '' or wh .. ',') .. k .. ':' .. v end
      end
      vim.wo[win].winhighlight = wh
    end
  end
end

function M.apply(picker)
  clear(picker)
  vim.defer_fn(function() clear(picker) end, 50)
  vim.defer_fn(function() clear(picker) end, 400)
end

return M
