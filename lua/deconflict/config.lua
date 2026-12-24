---@mod deconflict.config Behavioural options

local M = {}

---Default options.
---@type table
M.defaults = {
  ---Enable the incoming annotation.
  highlight_incoming = true,

  ---Annotation text. A falsy value disables it.
  incoming_label = "Incoming",

  ---Redraw debounce, in milliseconds.
  debounce = 100,
}

---Currently active options.
---@type table
local options = vim.deepcopy(M.defaults)

---Deep-merge user options over the defaults and store them.
---@param opts table|nil
---@return table options merged options
function M.setup(opts)
  vim.validate("opts", opts, "table", true)

  options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), vim.deepcopy(opts or {}))

  vim.validate("highlight_incoming", options.highlight_incoming, "boolean")
  vim.validate("debounce", options.debounce, "number")

  return options
end

---Get the currently active options.
---@return table
function M.get()
  return options
end

return M
