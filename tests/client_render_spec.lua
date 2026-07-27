local realDofile = dofile

colors = {
    white = 1,
    orange = 2,
    magenta = 4,
    lightBlue = 8,
    yellow = 16,
    lime = 32,
    pink = 64,
    gray = 128,
    lightGray = 256,
    cyan = 512,
    purple = 1024,
    blue = 2048,
    brown = 4096,
    green = 8192,
    red = 16384,
    black = 32768,
}

local function terminal(width, height, scalable)
    local target = {
        writes = {},
        fills = {},
        x = 1,
        y = 1,
        scale = 0.5,
    }
    function target.getSize()
        if scalable then
            return math.floor(width * 0.5 / target.scale), math.floor(height * 0.5 / target.scale)
        end
        return width, height
    end
    function target.getTextScale()
        return target.scale
    end
    function target.setTextScale(value)
        target.scale = value
    end
    function target.setCursorPos(x, y)
        target.x, target.y = x, y
    end
    function target.setTextColor() end
    function target.setBackgroundColor() end
    function target.clear() end
    function target.write(value)
        target.writes[#target.writes + 1] = {
            x = target.x,
            y = target.y,
            text = tostring(value),
        }
    end
    return target
end

local native = terminal(51, 19, false)
-- At auto scale this resolves to 51x19, matching the large monitor shape
-- used for the in-world Core Market screenshots.
local monitor = terminal(102, 38, true)
local redirected = native

term = {
    current = function()
        return redirected
    end,
    redirect = function(target)
        local previous = redirected
        redirected = target
        return previous
    end,
}

paintutils = {
    drawFilledBox = function(x1, y1, x2, y2, color)
        redirected.fills[#redirected.fills + 1] = {
            x1 = x1,
            y1 = y1,
            x2 = x2,
            y2 = y2,
            color = color,
        }
    end,
}

peripheral = {
    getNames = function()
        return { "left" }
    end,
    getType = function(name)
        return name == "left" and "monitor" or nil
    end,
    wrap = function(name)
        return name == "left" and monitor or nil
    end,
}

local sent = {}
rednet = {
    lookup = function()
        return 99
    end,
    send = function(recipient, message, protocol)
        sent[#sent + 1] = {
            recipient = recipient,
            message = message,
            protocol = protocol,
        }
        return true
    end,
}

keys = {
    one = 1,
    two = 2,
    three = 3,
    four = 4,
    five = 5,
    six = 6,
    seven = 7,
    backspace = 14,
    space = 57,
    enter = 28,
    r = 19,
    m = 50,
    u = 22,
    t = 20,
    q = 16,
}

local common = realDofile("hacker_net/lib/common.lua")
local requestCounter = 0
common.randomToken = function(length)
    return string.rep("a", tonumber(length) or 16)
end
local config = {
    role = "client",
    hostname = "htp",
    playerName = "Tester",
    hostId = 99,
    hostPinned = true,
    accountId = "HN-000001",
    clientSecret = "client-secret",
    monitors = { left = "main" },
    monitorScale = { left = "auto" },
    primaryMonitor = "left",
    displayConfigVersion = 3,
    terminalMirrorConfigured = true,
    useTerminal = false,
}
common.loadConfig = function()
    return config
end
common.saveConfig = function(newConfig)
    config = newConfig
    return true
end
common.openAllModems = function()
    return { "modem_0" }
end
common.nextRequestId = function()
    requestCounter = requestCounter + 1
    return "req" .. tostring(requestCounter)
end

dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    elseif path == "/hacker_net/lib/display.lua" then
        return realDofile("hacker_net/lib/display.lua")
    elseif path == "/hacker_net/lib/security.lua" then
        return realDofile("hacker_net/lib/security.lua")
    elseif path == "/hacker_net/lib/updater.lua" then
        return {
            install = function()
                return true
            end,
        }
    elseif path == "/hacker_net/version.lua" then
        return {
            version = "0.6.0",
        }
    end
    return realDofile(path)
end

printError = function() end
sleep = function() end

local security = dofile("/hacker_net/lib/security.lua")
local fingerprint = security.hostFingerprint("host-secret")
config.hostFingerprint = fingerprint

local snapshot = {
    app = common.APP,
    protocolVersion = 3,
    kind = "snapshot",
    requestId = "req1",
    payload = {
        sessionToken = "session",
        hostFingerprint = fingerprint,
        hostId = 99,
        authNonce = string.rep("a", 16),
        authProof = security.hostProof(
            config.clientSecret,
            string.rep("a", 16),
            99,
            config.accountId,
            fingerprint
        ),
        account = {
            id = "HN-000001",
            displayName = "Tester",
            rank = "LOCALHOST",
            data = 34,
            lifetimeData = 34,
            totalClicks = 34,
            clickLevel = 0,
            clickValue = 1,
            clickUpgradeCost = 350,
            overclockLevel = 0,
            overclockMultiplier = 1,
            overclockCost = 750,
            coreRate = 0,
            cores = {
                {
                    id = "script",
                    name = "Script Core",
                    color = "lime",
                    owned = 40,
                    rate = 1,
                    cost = 99800,
                    cost10 = 1200000,
                    cost10Amount = 10,
                    maxAmount = 0,
                    maxCost = 0,
                    unlocked = true,
                    unlock = 0,
                },
                {
                    id = "copper",
                    name = "Copper Core",
                    color = "orange",
                    owned = 35,
                    rate = 5,
                    cost = 141000,
                    cost10 = 1800000,
                    cost10Amount = 10,
                    maxAmount = 0,
                    maxCost = 0,
                    unlocked = true,
                    unlock = 0,
                },
                {
                    id = "redstone",
                    name = "Redstone Core",
                    color = "red",
                    owned = 6,
                    rate = 65,
                    cost = 224000,
                    cost10 = 2900000,
                    cost10Amount = 10,
                    maxAmount = 0,
                    maxCost = 0,
                    unlocked = true,
                    unlock = 0,
                },
                {
                    id = "diamond",
                    name = "Diamond Core",
                    color = "lightBlue",
                    owned = 0,
                    rate = 600,
                    cost = 2700000,
                    cost10 = 34000000,
                    cost10Amount = 10,
                    maxAmount = 0,
                    maxCost = 0,
                    unlocked = true,
                    unlock = 0,
                },
                {
                    id = "allthemodium",
                    name = "Allthemodium Core",
                    color = "yellow",
                    owned = 0,
                    rate = 7500,
                    cost = 1720000,
                    cost10 = 22000000,
                    cost10Amount = 10,
                    maxAmount = 0,
                    maxCost = 0,
                    unlocked = true,
                    unlock = 0,
                },
                {
                    id = "vibranium",
                    name = "Vibranium Core",
                    color = "cyan",
                    owned = 0,
                    rate = 100000,
                    cost = 91000000,
                    cost10 = 1200000000,
                    cost10Amount = 10,
                    maxAmount = 0,
                    maxCost = 0,
                    unlocked = true,
                    unlock = 0,
                },
                {
                    id = "unobtainium",
                    name = "Unobtainium Core",
                    color = "magenta",
                    owned = 0,
                    rate = 1500000,
                    cost = 1000000000000,
                    cost10 = 13000000000000,
                    cost10Amount = 10,
                    maxAmount = 0,
                    maxCost = 0,
                    unlocked = false,
                    unlock = 1000000000,
                },
            },
            upgrades = {
                {
                    id = "click",
                    category = "active",
                    name = "Click Payload",
                    level = 0,
                    unlocked = true,
                    maxed = false,
                    cost = 350,
                    effect = "+1 DATA / HACK",
                    nextEffect = "+2 DATA / HACK",
                    color = "cyan",
                },
                {
                    id = "critical",
                    category = "active",
                    name = "Critical Exploit",
                    level = 0,
                    maxLevel = 10,
                    unlocked = false,
                    unlock = 250,
                    maxed = false,
                    cost = 500,
                    effect = "DISABLED",
                    nextEffect = "2% CHANCE FOR x4",
                    color = "magenta",
                },
                {
                    id = "chain",
                    category = "active",
                    name = "Exploit Chain",
                    level = 0,
                    maxLevel = 10,
                    unlocked = false,
                    unlock = 4000,
                    maxed = false,
                    cost = 4000,
                    effect = "DISABLED",
                    nextEffect = "EVERY 25 HACKS: +3x",
                    color = "purple",
                },
            },
        },
        leaderboard = {},
        server = {
            name = "htp",
            paused = false,
            accounts = 1,
            activeClients = 1,
            saveCounter = 1,
            backupDisks = 3,
            hostFingerprint = fingerprint,
            joinApproval = true,
        },
        notice = "Secure session established",
    },
}

local rejected = {
    app = common.APP,
    protocolVersion = 3,
    kind = "error",
    requestId = "req2",
    payload = {
        message = "Not enough data",
        details = {
            code = "not_enough_data",
            need = 350,
            balance = 34,
            short = 316,
        },
        server = {
            name = "htp",
            paused = false,
        },
    },
}

local transferReady = {
    app = common.APP,
    protocolVersion = 3,
    kind = "snapshot",
    requestId = "req3",
    payload = {
        sessionToken = "session",
        account = snapshot.payload.account,
        leaderboard = {},
        server = snapshot.payload.server,
        notice = "Transfer code ready",
        details = {
            code = "transfer_code",
            transferCode = "MOVE-12345678",
            expiresAt = 9999999999999,
        },
    },
}

local events = {
    { "rednet_message", 99, snapshot, common.PROTOCOL },
    { "key", keys.three },
    { "monitor_touch", "left", 5, 8 },
    { "rednet_message", 99, rejected, common.PROTOCOL },
    { "key", keys.two },
    { "monitor_touch", "left", 45, 5 },
    { "key", keys.seven },
    { "monitor_touch", "left", 18, 13 },
    { "rednet_message", 99, transferReady, common.PROTOCOL },
    { "terminate" },
}
local eventIndex = 0
local timerId = 0
local unpackValues = table.unpack or unpack
os.getComputerID = function()
    return 12
end
os.startTimer = function()
    timerId = timerId + 1
    return timerId
end
os.pullEventRaw = function()
    eventIndex = eventIndex + 1
    return unpackValues(events[eventIndex])
end
os.reboot = function()
    error("unexpected reboot")
end

realDofile("hacker_net/client.lua")

if monitor.scale ~= 1 then
    error("monitor was not automatically fitted to scale 1.0")
end
if not sent[2] or sent[2].message.kind ~= "buy_upgrade" then
    error("upgrade monitor touch did not send a purchase request")
end
if not sent[3] or sent[3].message.kind ~= "create_transfer" then
    error("Network transfer control did not request a one-time transfer code")
end

local rendered = {}
for _, write in ipairs(monitor.writes) do
    rendered[#rendered + 1] = write.text
end
rendered = table.concat(rendered, "\n")
if not rendered:find("DATA 34", 1, true) then
    error("upgrade screen did not render the current balance")
end
if not rendered:find("HTP NETWORK", 1, true) then
    error("client UI did not render the HTP network identity")
end
if not rendered:find("NOT ENOUGH DATA", 1, true) then
    error("purchase error banner was not rendered")
end
if not rendered:find("SHORT 316", 1, true) then
    error("purchase error banner did not render the shortfall")
end
if not rendered:find("MOVE-12345678", 1, true) then
    error("Network screen did not retain the one-time transfer code")
end

local sawRedPurchase = false
local sawUpgradeFrame = false
for _, fill in ipairs(monitor.fills) do
    if fill.color == colors.red and fill.x1 == 3 and fill.x2 == 24 and fill.y1 == 8 then
        sawRedPurchase = true
    end
    if fill.color == colors.gray
        and fill.x1 == 2 and fill.x2 == 25
        and fill.y1 == 5 and fill.y2 == 9 then
        sawUpgradeFrame = true
    end
end
if not sawRedPurchase then
    error("unaffordable purchase control was not red")
end
if not sawUpgradeFrame then
    error("upgrade purchase control was not contained by a visible card frame")
end

local sawDockedBanner = false
local sawCenteredLastCard = false
local sawBannerOverContent = false
for _, fill in ipairs(monitor.fills) do
    if fill.color == colors.red and fill.x1 == 1 and fill.x2 == 51 and fill.y1 == 15 and fill.y2 == 15 then
        sawDockedBanner = true
    end
    if fill.color == colors.red and fill.x1 == 1 and fill.x2 == 51 and fill.y1 >= 4 and fill.y1 <= 14 then
        sawBannerOverContent = true
    end
    if fill.color == colors.gray and fill.x1 == 14 and fill.x2 == 37 and fill.y1 == 10 and fill.y2 == 13 then
        sawCenteredLastCard = true
    end
end
if not sawDockedBanner then
    error("purchase feedback was not docked above navigation")
end
if sawBannerOverContent then
    error("purchase feedback still covers market content")
end
if not sawCenteredLastCard then
    error("second Core Market page did not center its final framed card")
end
if not rendered:find("Allthemodium Core", 1, true)
    or not rendered:find("Vibranium Core", 1, true)
    or not rendered:find("Unobtainium Core", 1, true) then
    error("second Core Market page did not render all remaining cores")
end

local companionRendered = {}
for _, write in ipairs(native.writes) do
    companionRendered[#companionRendered + 1] = write.text
end
companionRendered = table.concat(companionRendered, "\n")
if not companionRendered:find("QUICK HACK", 1, true)
    or not companionRendered:find("MONITORS", 1, true)
    or not companionRendered:find("RECONNECT", 1, true) then
    error("client companion dashboard controls were not rendered")
end

print("client_render_spec.lua: all tests passed")
