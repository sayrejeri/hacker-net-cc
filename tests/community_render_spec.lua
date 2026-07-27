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
            return math.floor(width * 0.5 / target.scale),
                math.floor(height * 0.5 / target.scale)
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
    backspace = 14,
    enter = 28,
    space = 57,
    m = 50,
    u = 22,
    q = 16,
}

local common = realDofile("hacker_net/lib/common.lua")
local requestCounter = 0
local config = {
    role = "community",
    hostname = "htp",
    terminalName = "Spawn Access",
    hostId = 99,
    hostPinned = true,
    monitors = { left = "main" },
    monitorScale = { left = "auto" },
    primaryMonitor = "left",
    displayConfigVersion = 3,
}
common.loadConfig = function()
    return config
end
common.saveConfig = function(updated)
    config = updated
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
            version = "0.6.0",
        }
    end
    return realDofile(path)
end

printError = function() end
sleep = function() end

local public = common.packet("community_public", {
    terminal = {
        computerId = 88,
        name = "Spawn Access",
        status = "active",
    },
    server = {
        name = "htp",
        paused = false,
        accounts = 2,
        communityTerminals = 1,
    },
    leaderboardCategories = { "lifetime" },
    leaderboards = {
        lifetime = {
            {
                rank = 1,
                id = "HN-000002",
                name = "Champion",
                value = 5000000,
            },
        },
    },
    notice = "Community Terminal ready",
}, "req1")

local snapshot = common.packet("community_snapshot", {
    account = {
        id = "HN-000001",
        displayName = "Alice",
        rank = "LOCALHOST",
        data = 250,
        lifetimeData = 5000,
        totalClicks = 12,
        clickValue = 2,
        coreRate = 8,
        prestigeCount = 0,
        prestigeMultiplier = 1,
        prestigeRequirement = 5000000000,
        runDataEarned = 5000,
        runActiveSeconds = 60,
        canPrestige = false,
        achievementPoints = 5,
        taskStreak = 1,
        cores = {},
        upgrades = {},
    },
    server = {
        name = "htp",
        paused = false,
        accounts = 2,
        communityTerminals = 1,
    },
    leaderboardCategories = { "lifetime" },
    leaderboards = {
        lifetime = {
            {
                rank = 1,
                id = "HN-000002",
                name = "Champion",
                value = 5000000,
            },
        },
    },
    placements = {
        lifetime = {
            rank = 2,
            id = "HN-000001",
            name = "Alice",
            value = 5000,
        },
    },
    task = {
        id = "hack_100",
        name = "Packet Storm",
        progress = 12,
        target = 100,
        reward = 2000,
        streak = 1,
    },
    achievements = {
        points = 5,
        selectedTitle = "PACKET PUNCHER",
        titles = { "PACKET PUNCHER" },
        entries = {},
    },
    sessionToken = "community-session",
    expiresAt = 9999999999999,
    confirmedRequestIds = {},
    notice = "Welcome back, Alice",
}, "req2", "community-session")

local events = {
    { "rednet_message", 99, public, common.PROTOCOL },
    { "monitor_touch", "left", 5, 14 },
    { "monitor_touch", "left", 5, 7 },
    { "paste", "123456" },
    { "key", keys.enter },
    { "rednet_message", 99, snapshot, common.PROTOCOL },
    { "key", keys.space },
    { "timer", 2 },
    { "monitor_touch", "left", 45, 19 },
    { "monitor_touch", "left", 10, 14 },
    { "terminate" },
}
local eventIndex = 0
local timerId = 0
local unpackValues = table.unpack or unpack
os.getComputerID = function()
    return 88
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

realDofile("hacker_net/community.lua")

if monitor.scale ~= 1 then
    error("Community Terminal monitor was not automatically fitted")
end
if not sent[1] or sent[1].message.kind ~= "community_hello" then
    error("Community Terminal did not announce itself to the host")
end
if not sent[2] or sent[2].message.kind ~= "community_login"
    or sent[2].message.payload.method ~= "quick"
    or sent[2].message.payload.code ~= "QL-123456" then
    error("Quick Login keypad did not submit the expected one-time code")
end
if not sent[3] or sent[3].message.kind ~= "community_hack_batch"
    or sent[3].message.payload.count ~= 1 then
    error("Community Terminal did not batch the queued hack")
end
if not sent[4] or sent[4].message.kind ~= "community_activity" then
    error("Community Terminal navigation did not extend the active session")
end
if not sent[5] or sent[5].message.kind ~= "community_set_title"
    or sent[5].message.payload.title ~= "PACKET PUNCHER" then
    error("Community Terminal did not submit the selected showcase title")
end
if not sent[6] or sent[6].message.kind ~= "community_logout" then
    error("Community Terminal did not end its temporary session on exit")
end

local rendered = {}
for _, write in ipairs(monitor.writes) do
    rendered[#rendered + 1] = write.text
end
rendered = table.concat(rendered, "\n")
if not rendered:find("HTP NETWORK", 1, true)
    or not rendered:find("Champion", 1, true) then
    error("public HTP Network Board was not rendered")
end
if not rendered:find("QUICK CODE %- 6 DIGITS") then
    error("Community Terminal login choices were not rendered")
end
if not rendered:find("ENTER QUICK LOGIN DIGITS", 1, true) then
    error("Community Terminal secure keypad was not rendered")
end
if not rendered:find("Alice", 1, true)
    or not rendered:find("EXECUTE HACK", 1, true) then
    error("logged-in Community Terminal play screen was not rendered")
end
if not rendered:find("NEXT TITLE", 1, true) then
    error("Community Terminal profile did not provide title selection")
end

local nativeRendered = {}
for _, write in ipairs(native.writes) do
    nativeRendered[#nativeRendered + 1] = write.text
end
nativeRendered = table.concat(nativeRendered, "\n")
if not nativeRendered:find("HTP COMMUNITY TERMINAL", 1, true)
    or not nativeRendered:find("Spawn Access", 1, true) then
    error("Community Terminal companion computer UI was not rendered")
end

print("community_render_spec.lua: all tests passed")
