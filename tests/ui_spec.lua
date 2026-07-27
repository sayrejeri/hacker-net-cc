local common = dofile("hacker_net/lib/common.lua")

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

print("ui_spec.lua: all tests passed")
