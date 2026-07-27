local common = dofile("hacker_net/lib/common.lua")
local display = dofile("hacker_net/lib/display.lua")

local function equal(actual, expected, label)
    if actual ~= expected then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

equal(common.buttonTextRow(4, 6), 5, "three-row button center")
equal(common.buttonTextRow(4, 5), 5, "even-row button avoids high label")

equal(common.terminalUsesGameScreen(0, false, false), true, "terminal fallback without monitor")
equal(common.terminalUsesGameScreen(1, false, true), false, "legacy mirror default with monitor")
equal(common.terminalUsesGameScreen(1, true, false), false, "explicit compact status")
equal(common.terminalUsesGameScreen(1, true, true), true, "explicit terminal mirror")
equal(common.normalizeHostname(nil), "htp", "missing hostname uses HTP")
equal(common.normalizeHostname("hacker-net"), "htp", "legacy default migrates to HTP")
equal(common.normalizeHostname("custom-net"), "custom-net", "custom hostname is preserved")
equal(common.formatDuration(65), "1m 05s", "minute duration")
equal(common.formatDuration(3660), "1h 01m", "hour duration")

equal(display.isDirect("left"), true, "adjacent side is direct")
equal(display.isDirect("monitor_4"), false, "wired name is not direct")
equal(display.choosePrimary({ "monitor_4" }), "monitor_4", "single monitor becomes primary")
equal(
    display.choosePrimary({ "monitor_4", "left" }),
    "left",
    "direct monitor wins automatic primary selection"
)
equal(
    display.choosePrimary({ "monitor_4", "left" }, "monitor_4"),
    "monitor_4",
    "saved manual primary is preserved"
)

local singleAssignments, singlePrimary = display.resolveAssignments({
    monitors = { monitor_4 = "off" },
}, { "monitor_4" }, "main", "status")
equal(singlePrimary, "monitor_4", "single primary name")
equal(singleAssignments.monitor_4, "main", "single connected monitor is always main")

local assignments, primary = display.resolveAssignments({
    monitors = {
        left = "stats",
        monitor_4 = "main",
    },
    primaryMonitor = "monitor_4",
}, { "left", "monitor_4" }, "main", "status")
equal(primary, "monitor_4", "manual wired primary")
equal(assignments.monitor_4, "main", "manual primary role")
equal(assignments.left, "stats", "extra monitor role is preserved")

equal(display.chooseAutoScale(120, 50, "main"), 1.5, "large monitor auto scale")
equal(display.chooseAutoScale(120, 50, "host"), 1, "host control keeps enough rows")
equal(display.chooseAutoScale(29, 12, "main"), 0.5, "small monitor minimum scale")
equal(display.normalizeScale(0.74), 0.5, "manual scale rounds to supported step")
equal(display.normalizeScale(6), 5, "manual scale clamps high")

local mockScale = 1
local monitor = {
    getTextScale = function()
        return mockScale
    end,
    setTextScale = function(value)
        mockScale = value
    end,
    getSize = function()
        return math.floor(120 * 0.5 / mockScale), math.floor(50 * 0.5 / mockScale)
    end,
}
local fittedScale, fittedWidth, fittedHeight = display.applyMonitorScale(monitor, "auto", "main")
equal(fittedScale, 1.5, "applied automatic scale")
equal(fittedWidth, 40, "fitted monitor width")
equal(fittedHeight, 16, "fitted monitor height")

local state, short = display.affordability(34, 350, true, true)
equal(state, "short", "unaffordable state")
equal(short, 316, "unaffordable shortfall")
equal(display.affordability(350, 350, true, true), "affordable", "affordable state")
equal(display.affordability(350, 350, true, false), "offline", "offline state")
equal(display.affordability(350, 350, false, true), "locked", "locked state")

local quote = display.coreQuote({
    unlocked = true,
    cost = 25,
    cost10 = 410,
    cost10Amount = 10,
    maxAmount = 4,
    maxCost = 118,
}, 10, 100, true)
equal(quote.state, "short", "buy ten affordability")
equal(quote.short, 310, "buy ten shortfall")
quote = display.coreQuote({
    unlocked = true,
    cost = 25,
    maxAmount = 4,
    maxCost = 118,
}, "max", 118, true)
equal(quote.state, "affordable", "buy max affordability")
equal(quote.quantity, 4, "buy max quantity")

print("ui_spec.lua: all tests passed")
