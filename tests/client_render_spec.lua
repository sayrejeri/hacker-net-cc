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
local monitor = terminal(80, 30, true)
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
    space = 57,
    enter = 28,
    r = 19,
    m = 50,
    u = 22,
    q = 16,
}

local common = realDofile("hacker_net/lib/common.lua")
local requestCounter = 0
local config = {
    role = "client",
    hostname = "hacker-net",
    playerName = "Tester",
    hostId = 99,
    hostPinned = true,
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
    elseif path == "/hacker_net/lib/updater.lua" then
        return {
            install = function()
                return true
            end,
        }
    elseif path == "/hacker_net/version.lua" then
        return {
            version = "0.3.0",
        }
    end
    return realDofile(path)
end

printError = function() end
sleep = function() end

local snapshot = {
    app = common.APP,
    protocolVersion = 2,
    kind = "snapshot",
    requestId = "req1",
    payload = {
        sessionToken = "session",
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
            cores = {},
        },
        leaderboard = {},
        server = {
            name = "hacker-net",
            paused = false,
            accounts = 1,
            activeClients = 1,
            saveCounter = 1,
            backupDisks = 3,
        },
        notice = "Secure session established",
    },
}

local rejected = {
    app = common.APP,
    protocolVersion = 2,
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
            name = "hacker-net",
            paused = false,
        },
    },
}

local events = {
    { "rednet_message", 99, snapshot, common.PROTOCOL },
    { "key", keys.three },
    { "monitor_touch", "left", 5, 7 },
    { "rednet_message", 99, rejected, common.PROTOCOL },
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

local rendered = {}
for _, write in ipairs(monitor.writes) do
    rendered[#rendered + 1] = write.text
end
rendered = table.concat(rendered, "\n")
if not rendered:find("DATA 34", 1, true) then
    error("upgrade screen did not render the current balance")
end
if not rendered:find("NOT ENOUGH DATA", 1, true) then
    error("purchase error banner was not rendered")
end
if not rendered:find("SHORT 316", 1, true) then
    error("purchase error banner did not render the shortfall")
end

local sawRedPurchase = false
for _, fill in ipairs(monitor.fills) do
    if fill.color == colors.red and fill.x1 == 2 and fill.x2 == 39 then
        sawRedPurchase = true
        break
    end
end
if not sawRedPurchase then
    error("unaffordable purchase control was not red")
end

print("client_render_spec.lua: all tests passed")
