local render = require("deconflict.render")

---Collect all plugin extmarks.
---@param bufnr integer
---@return table[]
local function marks(bufnr)
  return vim.api.nvim_buf_get_extmarks(bufnr, render.namespace(), 0, -1, { details = true })
end

describe("render.namespace", function()
  it("is stable across calls", function()
    eq(render.namespace(), render.namespace())
    eq(vim.api.nvim_create_namespace("deconflict"), render.namespace())
  end)
end)

describe("render.clear", function()
  it("removes every plugin extmark", function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "a", "b" })
    vim.api.nvim_buf_set_extmark(bufnr, render.namespace(), 0, 0, { line_hl_group = "Comment" })
    vim.api.nvim_buf_set_extmark(bufnr, render.namespace(), 1, 0, { virt_text = { { "x", "Comment" } } })
    ok(#marks(bufnr) > 0)

    render.clear(bufnr)
    eq(0, #marks(bufnr))

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)

local parser = require("deconflict.parser")

---Build a scratch buffer and snapshot from lines.
local function setup(lines, incoming)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  local markers = parser.scan(lines)
  local regions = parser.match(markers)
  for _, r in ipairs(regions) do
    r.incoming = incoming
  end
  return bufnr, { tick = 0, markers = markers, regions = regions, segments = parser.segments(markers) }
end

---Segment extmarks: { start_row, start_col, end_row, end_col, hl_group, hl_eol } (0-indexed), sorted.
local function segs(bufnr)
  local out = {}
  for _, m in ipairs(marks(bufnr)) do
    local d = m[4]
    if d.hl_group and d.hl_eol then
      out[#out + 1] = { m[2], m[3], d.end_row, d.end_col, d.hl_group }
    end
  end
  table.sort(out, function(a, b)
    return a[1] < b[1]
  end)
  return out
end

local OPTS = { highlight_incoming = true, incoming_label = "Incoming" }

local function ranges(bufnr)
  return vim.tbl_filter(function(m)
    return m[4].hl_group ~= nil and not m[4].hl_eol
  end, marks(bufnr))
end

---Map 1-indexed line -> line_hl_group.
local function lines_hl(bufnr)
  local out = {}
  for _, m in ipairs(marks(bufnr)) do
    if m[4].line_hl_group then
      out[m[2] + 1] = m[4].line_hl_group
    end
  end
  return out
end

local function virt(bufnr)
  local out = {}
  for _, m in ipairs(marks(bufnr)) do
    if m[4].virt_text then
      out[#out + 1] = { m[2] + 1, m[4].virt_text[1][1], m[4].virt_text[1][2] }
    end
  end
  return out
end

describe("render.draw", function()
  it("draws range and line marks for stray markers", function()
    local bufnr, snap = setup({ "text", "=======", "more" })
    render.draw(bufnr, snap, OPTS)
    local r = ranges(bufnr)
    eq(1, #r)
    eq({ 1, 0, 1, 7, "DeconflictMarkerSeparator" }, { r[1][2], r[1][3], r[1][4].end_row, r[1][4].end_col, r[1][4].hl_group })
    eq({ [2] = "DeconflictMarkerSeparatorLine" }, lines_hl(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("draws line marks but no segment for an unpairable marker pair", function()
    local bufnr, snap = setup({ "<<<<<<<", "asd", ">>>>>>>" })
    render.draw(bufnr, snap, OPTS)
    eq({ [1] = "DeconflictMarkerOursLine", [3] = "DeconflictMarkerTheirsLine" }, lines_hl(bufnr))
    eq({}, segs(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("draws one extmark per segment from end of open line to start of close line", function()
    local bufnr, snap = setup({ "=======", "foo", ">>>>>>>" })
    render.draw(bufnr, snap, OPTS)
    eq({ { 0, 7, 2, 0, "DeconflictTheirs" } }, segs(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })

    bufnr, snap = setup({ "<<<<<<< a", "o1", "o2", "||||||| b", "=======", "t", ">>>>>>> c" })
    render.draw(bufnr, snap, OPTS)
    eq({
      { 0, 9, 3, 0, "DeconflictOurs" },
      { 3, 9, 4, 0, "DeconflictBase" },
      { 4, 7, 6, 0, "DeconflictTheirs" },
    }, segs(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("grows a segment extmark when lines are inserted inside it", function()
    local bufnr, snap = setup({ "<<<<<<< a", "o", "=======", ">>>>>>> b" })
    render.draw(bufnr, snap, OPTS)
    vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, { "new1", "new2" })
    eq({ { 0, 9, 4, 0, "DeconflictOurs" }, { 4, 7, 5, 0, "DeconflictTheirs" } }, segs(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("covers a line inserted after the last body line of a segment", function()
    local bufnr, snap = setup({ "<<<<<<<", "foo", "=======", "bar", ">>>>>>>" })
    render.draw(bufnr, snap, OPTS)
    vim.api.nvim_buf_set_lines(bufnr, 2, 2, false, { "new" })
    eq({ { 0, 7, 3, 0, "DeconflictOurs" }, { 3, 7, 5, 0, "DeconflictTheirs" } }, segs(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("covers a line inserted above the closing marker", function()
    local bufnr, snap = setup({ "<<<<<<<", "foo", "=======", "bar", ">>>>>>>" })
    render.draw(bufnr, snap, OPTS)
    vim.api.nvim_buf_set_lines(bufnr, 4, 4, false, { "new" })
    eq({ { 0, 7, 2, 0, "DeconflictOurs" }, { 2, 7, 5, 0, "DeconflictTheirs" } }, segs(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("uses per-kind range groups and a label range", function()
    local bufnr, snap = setup({ "<<<<<<< HEAD", "a", "||||||| b", "=======", ">>>>>>> x" })
    render.draw(bufnr, snap, OPTS)
    local got = {}
    for _, m in ipairs(ranges(bufnr)) do
      got[#got + 1] = { m[2] + 1, m[3], m[4].end_col, m[4].hl_group }
    end
    table.sort(got, function(a, b)
      return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2])
    end)
    eq({
      { 1, 0, 7, "DeconflictMarkerOurs" },
      { 1, 8, 12, "DeconflictLabel" },
      { 3, 0, 7, "DeconflictMarkerBase" },
      { 3, 8, 9, "DeconflictLabel" },
      { 4, 0, 7, "DeconflictMarkerSeparator" },
      { 5, 0, 7, "DeconflictMarkerTheirs" },
      { 5, 8, 9, "DeconflictLabel" },
    }, got)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("draws marker line marks for every marker, matched or stray", function()
    local bufnr, snap = setup({ ">>>>>>> stray", "<<<<<<< a", "|||||||", "o", "=======", "t", ">>>>>>> b" })
    render.draw(bufnr, snap, OPTS)
    eq({
      [1] = "DeconflictMarkerTheirsLine",
      [2] = "DeconflictMarkerOursLine",
      [3] = "DeconflictMarkerBaseLine",
      [5] = "DeconflictMarkerSeparatorLine",
      [7] = "DeconflictMarkerTheirsLine",
    }, lines_hl(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("gives range marks a higher priority than line marks", function()
    local bufnr, snap = setup({ "<<<<<<< a", "=======", ">>>>>>> b" })
    render.draw(bufnr, snap, OPTS)
    local lo, hi = math.huge, -math.huge
    for _, m in ipairs(marks(bufnr)) do
      if m[4].hl_group and not m[4].hl_eol then
        lo = math.min(lo, m[4].priority)
      elseif m[4].line_hl_group or m[4].hl_eol then
        hi = math.max(hi, m[4].priority)
      end
    end
    ok(lo > hi)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("annotates the incoming side", function()
    local lines = { "<<<<<<< a", "=======", ">>>>>>> b" }
    local bufnr, snap = setup(lines, "theirs")
    render.draw(bufnr, snap, OPTS)
    eq({ { 3, "Incoming", "DeconflictIncoming" } }, virt(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })

    bufnr, snap = setup(lines, "ours")
    render.draw(bufnr, snap, { highlight_incoming = true, incoming_label = "IN" })
    eq({ { 1, "IN", "DeconflictIncoming" } }, virt(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("combines the annotation with the underlying line highlight", function()
    local bufnr, snap = setup({ "<<<<<<< a", "=======", ">>>>>>> b" }, "theirs")
    render.draw(bufnr, snap, OPTS)
    local found = 0
    for _, m in ipairs(marks(bufnr)) do
      if m[4].virt_text then
        found = found + 1
        eq("combine", m[4].hl_mode)
      end
    end
    eq(1, found)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("suppresses the annotation", function()
    local lines = { "<<<<<<< a", "=======", ">>>>>>> b" }
    for _, case in ipairs({
      { "theirs", { highlight_incoming = false, incoming_label = "Incoming" } },
      { "theirs", { highlight_incoming = true, incoming_label = false } },
      { nil, OPTS },
    }) do
      local bufnr, snap = setup(lines, case[1])
      render.draw(bufnr, snap, case[2])
      eq({}, virt(bufnr))
      vim.api.nvim_buf_delete(bufnr, { force = true })
    end
  end)

  it("does not clear existing marks", function()
    local bufnr, snap = setup({ "=======" })
    render.draw(bufnr, snap, OPTS)
    render.draw(bufnr, snap, OPTS)
    eq(4, #marks(bufnr))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)
