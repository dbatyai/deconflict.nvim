local parser = require("deconflict.parser")

describe("parser.scan", function()
  it("classifies every kind with labels and exact columns", function()
    local m = parser.scan({ "<<<<<<< HEAD", "a", "||||||| base", "=======", ">>>>>>> feature x" })
    eq(4, #m)
    eq({ kind = "ours", lnum = 1, marker_col = { 0, 7 }, label = "HEAD", label_col = { 8, 12 } }, m[1])
    eq({ kind = "base", lnum = 3, marker_col = { 0, 7 }, label = "base", label_col = { 8, 12 } }, m[2])
    eq({ kind = "separator", lnum = 4, marker_col = { 0, 7 } }, m[3])
    eq({ kind = "theirs", lnum = 5, marker_col = { 0, 7 }, label = "feature x", label_col = { 8, 17 } }, m[4])
  end)

  it("accepts markers without labels", function()
    local m = parser.scan({ "<<<<<<<", "|||||||", ">>>>>>>" })
    eq({ "ours", "base", "theirs" }, vim.tbl_map(function(x)
      return x.kind
    end, m))
    for _, x in ipairs(m) do
      is_nil(x.label)
      is_nil(x.label_col)
    end
  end)

  it("treats a single trailing space as no label", function()
    local m = parser.scan({ "<<<<<<< " })
    eq(1, #m)
    is_nil(m[1].label)
    is_nil(m[1].label_col)
  end)

  it("accepts runs longer than 7", function()
    local m = parser.scan({ "<<<<<<<<<< L", "==========" })
    eq({ 0, 10 }, m[1].marker_col)
    eq({ 11, 12 }, m[1].label_col)
    eq({ 0, 10 }, m[2].marker_col)
  end)

  it("rejects short runs, non-column-0 runs and bad trailing characters", function()
    eq({}, parser.scan({ "<<<<<< x", " <<<<<<< x", "<<<<<<<x", "======= text", "=======x", "foo" }))
  end)

  it("accepts a separator with trailing whitespace", function()
    eq(1, #parser.scan({ "=======   " }))
  end)

  it("excludes a trailing CR from labels (CRLF read as unix)", function()
    local m = parser.scan({ "<<<<<<< HEAD\r", ">>>>>>> \r", "=======\r" })
    eq(3, #m)
    eq("HEAD", m[1].label)
    eq({ 8, 12 }, m[1].label_col)
    eq("theirs", m[2].kind)
    is_nil(m[2].label)
    is_nil(m[2].label_col)
    eq("separator", m[3].kind)
  end)
end)

describe("parser.scan_buf", function()
  it("scans buffer lines and returns {} for an invalid buffer", function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "x", "=======" })
    eq(2, parser.scan_buf(bufnr)[1].lnum)
    vim.api.nvim_buf_delete(bufnr, { force = true })
    eq({}, parser.scan_buf(bufnr))
  end)
end)

---@param lines string[]
local function regions(lines)
  local markers = parser.scan(lines)
  return parser.match(markers), markers
end

describe("parser.match", function()
  it("matches a merge-style region", function()
    local r = regions({ "<<<<<<< a", "1", "2", "=======", "3", ">>>>>>> b" })
    eq(1, #r)
    eq("merge", r[1].style)
    eq({ first = 2, last = 3 }, r[1].ours)
    is_nil(r[1].base)
    eq({ first = 5, last = 5 }, r[1].theirs)
    is_nil(r[1].incoming)
  end)

  it("matches diff3 / zdiff3 regions", function()
    local r = regions({ "<<<<<<< a", "1", "||||||| base", "0", "=======", "2", ">>>>>>> b" })
    eq("diff3", r[1].style)
    eq({ first = 2, last = 2 }, r[1].ours)
    eq({ first = 4, last = 4 }, r[1].base)
    eq({ first = 6, last = 6 }, r[1].theirs)
  end)

  it("represents empty sides with last < first", function()
    local r = regions({ "<<<<<<< a", "=======", ">>>>>>> b" })
    eq({ first = 2, last = 1 }, r[1].ours)
    eq({ first = 3, last = 2 }, r[1].theirs)
  end)

  it("restarts on a stray ours marker", function()
    local r, m = regions({ "<<<<<<< stray", "x", "<<<<<<< a", "=======", ">>>>>>> b" })
    eq(1, #r)
    eq(3, r[1].markers.ours.lnum)
    eq(4, #m, "stray marker stays in scan output")
  end)

  it("discards a region on an out-of-order marker", function()
    eq({}, (regions({ "<<<<<<< a", ">>>>>>> b", "=======", ">>>>>>> c" })))
    eq({}, (regions({ "<<<<<<< a", "=======", "|||||||", ">>>>>>> c" })))
    eq({}, (regions({ "<<<<<<< a", "=======", "=======", ">>>>>>> c" })))
  end)

  it("drops an unterminated region", function()
    eq({}, (regions({ "<<<<<<< a", "x", "=======", "y" })))
  end)

  it("matches multiple regions", function()
    local r = regions({ "<<<<<<<", "=======", ">>>>>>>", "", "<<<<<<<", "|||||||", "=======", ">>>>>>>" })
    eq(2, #r)
    eq("merge", r[1].style)
    eq("diff3", r[2].style)
  end)

  it("references the same marker instances", function()
    local r, m = regions({ "<<<<<<< a", "|||||||", "=======", ">>>>>>> b" })
    ok(r[1].markers.ours == m[1])
    ok(r[1].markers.base == m[2])
    ok(r[1].markers.separator == m[3])
    ok(r[1].markers.theirs == m[4])
  end)
end)

---Segments as { kind, first, last, open.lnum, close.lnum }.
local function seg_tuples(segments)
  return vim.tbl_map(function(s)
    return { s.kind, s.first, s.last, s.open.lnum, s.close.lnum }
  end, segments)
end

describe("parser.segments", function()
  it("pairs a merge-style conflict", function()
    local m = parser.scan({ "<<<<<<< a", "o", "=======", "t", ">>>>>>> b" })
    eq({ { "ours", 2, 2, 1, 3 }, { "theirs", 4, 4, 3, 5 } }, seg_tuples(parser.segments(m)))
  end)

  it("pairs a diff3 conflict", function()
    local m = parser.scan({ "<<<<<<< a", "o", "||||||| b", "x", "y", "=======", ">>>>>>> c" })
    eq({ { "ours", 2, 2, 1, 3 }, { "base", 4, 5, 3, 6 }, { "theirs", 7, 6, 6, 7 } }, seg_tuples(parser.segments(m)))
  end)

  it("produces nothing for pairs that do not determine a side", function()
    for _, lines in ipairs({
      { "<<<<<<<", "asd", ">>>>>>>" },
      { "<<<<<<<", "<<<<<<<" },
      { ">>>>>>>", "=======" },
      { "|||||||", ">>>>>>>" },
      { "=======", "=======" },
      { "=======" },
      {},
    }) do
      eq({}, parser.segments(parser.scan(lines)))
    end
  end)

  it("pairs partial and stray markers independently of match", function()
    local m = parser.scan({ "=======", "foo", ">>>>>>>", "<<<<<<< a", "x", "=======" })
    eq({ { "theirs", 2, 2, 1, 3 }, { "ours", 5, 5, 4, 6 } }, seg_tuples(parser.segments(m)))
  end)

  it("only pairs adjacent markers", function()
    local m = parser.scan({ "<<<<<<<", ">>>>>>>", "=======" })
    eq({}, parser.segments(m))
  end)

  it("handles adjacent conflicts", function()
    local m = parser.scan({ "<<<<<<<", "=======", ">>>>>>>", "<<<<<<<", "=======", ">>>>>>>" })
    eq({
      { "ours", 2, 1, 1, 2 },
      { "theirs", 3, 2, 2, 3 },
      { "ours", 5, 4, 4, 5 },
      { "theirs", 6, 5, 5, 6 },
    }, seg_tuples(parser.segments(m)))
  end)

  it("references the same marker instances", function()
    local m = parser.scan({ "<<<<<<<", "=======", ">>>>>>>" })
    local s = parser.segments(m)
    ok(s[1].open == m[1] and s[1].close == m[2])
    ok(s[2].open == m[2] and s[2].close == m[3])
  end)
end)

describe("parser.build", function()
  local LINES = { "=======", "stray", ">>>>>>> s", "<<<<<<< a", "o", "=======", "t", ">>>>>>> b", "|||||||" }

  it("returns everything when not strict", function()
    local b = parser.build(LINES, { strict = false })
    eq({ 1, 3, 4, 6, 8, 9 }, vim.tbl_map(function(m)
      return m.lnum
    end, b.markers))
    eq(1, #b.regions)
    eq({ { "theirs", 2, 2, 1, 3 }, { "ours", 5, 5, 4, 6 }, { "theirs", 7, 7, 6, 8 } }, seg_tuples(b.segments))
  end)

  it("keeps only region markers and segments when strict", function()
    local b = parser.build(LINES, { strict = true })
    eq({ 4, 6, 8 }, vim.tbl_map(function(m)
      return m.lnum
    end, b.markers))
    eq(1, #b.regions)
    eq({ { "ours", 5, 5, 4, 6 }, { "theirs", 7, 7, 6, 8 } }, seg_tuples(b.segments))
    ok(b.regions[1].markers.ours == b.markers[1])
  end)

  it("drops segments with one stray end when strict", function()
    local b = parser.build({ "<<<<<<<", "o", "=======", "t", "=======", "u", ">>>>>>>" }, { strict = true })
    eq({}, b.regions)
    eq({}, b.markers)
    eq({}, b.segments)
  end)

  it("strict diff3 keeps all three segments", function()
    local b = parser.build({ "<<<<<<<", "o", "|||||||", "x", "=======", "t", ">>>>>>>", "=======" }, { strict = true })
    eq({ "ours", "base", "theirs" }, vim.tbl_map(function(s)
      return s.kind
    end, b.segments))
    eq(4, #b.markers)
  end)

  it("handles empty input", function()
    eq({ markers = {}, regions = {}, segments = {} }, parser.build({}, { strict = true }))
  end)
end)
