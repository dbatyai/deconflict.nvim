---@mod deconflict.attach Per-buffer lifecycle: gate, snapshot, autocmds

local config = require("deconflict.config")
local git = require("deconflict.git")
local highlight = require("deconflict.highlight")
local parser = require("deconflict.parser")
local render = require("deconflict.render")

local M = {}

---Augroup used for all plugin autocmds.
local AUGROUP = "Deconflict"

---Per-buffer plugin state.
---@class BufState
---@field attached boolean
---@field snapshot Snapshot|nil last built snapshot
---@field timer uv.uv_timer_t|nil debounce timer

---@type table<integer, BufState>
local states = {}

---Get (and lazily create) the state entry for a buffer.
---@param bufnr integer
---@return BufState
local function get_state(bufnr)
  local state = states[bufnr]
  if not state then
    state = { attached = false }
    states[bufnr] = state
  end
  return state
end

---Stop and dispose of a buffer's debounce timer.
---@param state BufState
---@return nil
local function stop_timer(state)
  if state.timer then
    state.timer:stop()
    if not state.timer:is_closing() then
      state.timer:close()
    end
    state.timer = nil
  end
  return nil
end

---Build a fresh snapshot via `parser.build`, then stamp incoming side and tick.
---@param bufnr integer
---@return Snapshot
local function build_snapshot(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return { tick = 0, markers = {}, regions = {}, segments = {} }
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local built = parser.build(lines)

  local incoming = git.incoming_side(bufnr)
  for _, region in ipairs(built.regions) do
    region.incoming = incoming
  end

  return {
    tick = vim.api.nvim_buf_get_changedtick(bufnr),
    markers = built.markers,
    regions = built.regions,
    segments = built.segments,
  }
end

local do_refresh

---Evaluate the attach gate: normal buffer and git reports the file as unmerged.
---Returns `nil` while the unmerged check is pending; the callback re-runs the gate with the answer.
---@param bufnr integer
---@return boolean|nil
local function eligible(bufnr)
  if vim.bo[bufnr].buftype ~= "" then
    return false
  end
  return git.unmerged(bufnr, function()
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    if M.is_attached(bufnr) then
      do_refresh(bufnr)
    else
      M.attach(bufnr)
    end
  end)
end

---Rescan, re-gate and redraw a buffer immediately.
---@param bufnr integer
---@return nil
function do_refresh(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
    return nil
  end

  local snapshot = build_snapshot(bufnr)

  if eligible(bufnr) == false then
    M.detach(bufnr)
    return nil
  end

  get_state(bufnr).snapshot = snapshot

  render.clear(bufnr)
  render.draw(bufnr, snapshot, config.get())
  return nil
end

---Attach to a buffer if it passes the gate.
---@param bufnr integer
---@return nil
function M.attach(bufnr)
  if M.is_attached(bufnr) then
    return nil
  end

  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end

  local snapshot = build_snapshot(bufnr)
  if eligible(bufnr) ~= true then
    return nil
  end

  local state = get_state(bufnr)
  state.attached = true
  state.snapshot = snapshot
  M.refresh(bufnr)
  return nil
end

---Detach from a buffer: clear decorations, drop git cache.
---@param bufnr integer
---@return nil
function M.detach(bufnr)
  local state = states[bufnr]
  if state then
    stop_timer(state)
  end
  states[bufnr] = nil

  render.clear(bufnr)
  git.invalidate(bufnr)
  return nil
end

---Whether the plugin is currently attached to a buffer.
---@param bufnr integer
---@return boolean
function M.is_attached(bufnr)
  local state = states[bufnr]
  return state ~= nil and state.attached
end

---Debounced: rescan, re-gate, redraw.
---@param bufnr integer
---@return nil
function M.refresh(bufnr)
  if not M.is_attached(bufnr) then
    return nil
  end
  local state = states[bufnr]

  if not state.timer then
    state.timer = vim.uv.new_timer()
  end

  state.timer:stop()
  state.timer:start(config.get().debounce, 0, function()
    vim.schedule(function()
      do_refresh(bufnr)
    end)
  end)

  return nil
end

---Get a fresh snapshot of a buffer.
---@param bufnr integer
---@return Snapshot
function M.snapshot(bufnr)
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  if not M.is_attached(bufnr) then
    return { tick = tick, markers = {}, regions = {}, segments = {} }
  end

  local state = states[bufnr]
  if not state.snapshot or state.snapshot.tick ~= tick then
    state.snapshot = build_snapshot(bufnr)
  end
  return state.snapshot
end

---Drop cached git info and re-evaluate the gate immediately (no debounce).
---@param bufnr integer|nil nil = all attached buffers + current buffer
---@return nil
function M.recheck(bufnr)
  git.invalidate(bufnr)

  local targets = { bufnr }
  if bufnr == nil then
    targets = vim.tbl_filter(M.is_attached, vim.tbl_keys(states))
    local current = vim.api.nvim_get_current_buf()
    if not vim.list_contains(targets, current) then
      targets[#targets + 1] = current
    end
  end

  for _, target in ipairs(targets) do
    if vim.api.nvim_buf_is_valid(target) then
      if M.is_attached(target) then
        do_refresh(target)
      else
        M.attach(target)
      end
    end
  end
  return nil
end

---Create the plugin's autocmds. Idempotent (augroup cleared).
---@return nil
function M.setup_autocmds()
  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })

  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost", "BufEnter", "TextChanged", "InsertLeave" }, {
    group = group,
    callback = function(args)
      if M.is_attached(args.buf) then
        M.refresh(args.buf)
      else
        M.attach(args.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      highlight.apply()
    end,
  })

  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = group,
    callback = function(args)
      M.detach(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd({ "FocusGained", "ShellCmdPost", "TermLeave" }, {
    group = group,
    callback = function()
      M.recheck(nil)
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(args)
      M.recheck(args.buf)
    end,
  })

  return nil
end

return M
