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

local native = {
    writes = {},
    fills = {},
    x = 1,
    y = 1,
}
function native.getSize()
    return 51, 19
end
function native.setCursorPos(x, y)
    native.x, native.y = x, y
end
function native.setTextColor() end
function native.setBackgroundColor() end
function native.clear() end
function native.write(value)
    native.writes[#native.writes + 1] = {
        x = native.x,
        y = native.y,
        text = tostring(value),
    }
end

local redirected = native
term = {
    current = function()
        return native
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
        return {}
    end,
    getType = function()
        return nil
    end,
    wrap = function()
        return nil
    end,
}

local sent = {}
rednet = {
    host = function()
        return true
    end,
    unhost = function()
        return true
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
    p = 25,
    s = 31,
    u = 22,
    q = 16,
}

local common = realDofile("hacker_net/lib/common.lua")
local economy = realDofile("hacker_net/game/economy.lua")
local progression = realDofile("hacker_net/game/progression.lua")
local originalDofile = dofile
dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    end
    return realDofile(path)
end
local security = realDofile("hacker_net/lib/security.lua")
dofile = originalDofile
local nowValue = 1000000
common.now = function()
    nowValue = nowValue + 1
    return nowValue
end
common.randomToken = function(length)
    return string.rep("1", tonumber(length) or 16)
end

local config = {
    role = "host",
    hostname = "htp",
    hostSecret = "test-secret",
    backupInterval = 20,
    tickSeconds = 1,
    requireBackupDisk = false,
    requireJoinApproval = false,
    monitors = {},
    monitorScale = {},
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
common.findPeripheralNames = function()
    return {}
end

local account = economy.newAccount("HN-000001", "Community Player", nowValue, 42)
account.data = progression.PRESTIGE_BASE
account.lifetimeData = progression.PRESTIGE_BASE
account.runDataEarned = progression.PRESTIGE_BASE
local state = {
    schema = 4,
    saveCounter = 1,
    nextAccountId = 2,
    accounts = {
        ["42"] = account,
    },
    paused = false,
    totalGenerated = 0,
    createdAt = nowValue,
    hostSecret = "test-secret",
}
security.normalizeState(state)
progression.normalizeState(state)
progression.normalizeAccount(account, state)
local accessCode = assert(security.issueCommunityCode(
    state,
    account,
    state.hostSecret,
    nowValue
))

local storage = {
    BACKUP_LABEL = "HACKER_NET_BACKUP",
    STATE_PATH = "/hacker_net/data/state.db",
    ROLE_NAMES = {},
    load = function()
        return state, "community test"
    end,
    backupMounts = function()
        return {}
    end,
    backupStatus = function()
        local result = {}
        result.internal = {
            free = 500000,
            capacity = 1000000,
            selectedPrimary = true,
        }
        return result
    end,
    save = function(target)
        target.saveCounter = (target.saveCounter or 0) + 1
        return true, {
            primary = "ok",
            primaryPath = "/hacker_net/data/state.db",
            mirrored = 0,
            mirrorErrors = {},
        }
    end,
    mirror = function(_, status)
        return true, status
    end,
}

security.issueSession = function()
    return "community-session"
end

dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    elseif path == "/hacker_net/lib/display.lua" then
        return realDofile("hacker_net/lib/display.lua")
    elseif path == "/hacker_net/game/economy.lua" then
        return economy
    elseif path == "/hacker_net/game/progression.lua" then
        return progression
    elseif path == "/hacker_net/lib/security.lua" then
        return security
    elseif path == "/hacker_net/lib/storage.lua" then
        return storage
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

local events = {
    {
        "rednet_message",
        88,
        common.packet("community_hello", {
            terminalName = "Spawn Kiosk",
            clientVersion = "0.6.0",
        }, "hello-88"),
        common.PROTOCOL,
    },
    {
        "rednet_message",
        88,
        common.packet("community_login", {
            method = "access",
            code = accessCode,
        }, "login-88"),
        common.PROTOCOL,
    },
    {
        "rednet_message",
        88,
        common.packet("community_hack_batch", {
            count = 25,
        }, "hack-25", "community-session"),
        common.PROTOCOL,
    },
    {
        "rednet_message",
        88,
        common.packet("community_hack_batch", {
            count = 75,
        }, "hack-75", "community-session"),
        common.PROTOCOL,
    },
    { "timer", 1 },
    {
        "rednet_message",
        88,
        common.packet("community_prestige", {}, "prestige-88", "community-session"),
        common.PROTOCOL,
    },
    {
        "rednet_message",
        88,
        common.packet("community_logout", {}, "logout-88", "community-session"),
        common.PROTOCOL,
    },
    { "terminate" },
}
local eventIndex = 0
local timerId = 0
local unpackValues = table.unpack or unpack
os.getComputerID = function()
    return 99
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

realDofile("hacker_net/host.lua")

local function equal(actual, expected, label)
    if actual ~= expected then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

local terminal = state.communityTerminals["88"]
if not terminal then
    error("open-registration Community Terminal was not authorized")
end
equal(terminal.status, "active", "Community Terminal status")
equal(terminal.name, "Spawn Kiosk", "Community Terminal name")
equal(terminal.sessionAccountId, nil, "Community Terminal session cleared on logout")
equal(account.totalClicks, 100, "unlimited click batches were fully processed")
equal(account.prestigeCount, 1, "Community Terminal prestige")
equal(account.data, 0, "prestige reset after Community Terminal play")
equal(account.dailyTask.completed, true, "batched hacks completed the daily task")
if not account.achievements.first_hack or not account.achievements.prestige_1 then
    error("Community Terminal progress did not unlock expected achievements")
end

local sawPublic = false
local sawLogin = false
local sawHackConfirmation = false
local sawPrestige = false
local sawLogout = false
for _, outgoing in ipairs(sent) do
    local message = outgoing.message
    if outgoing.recipient == 88 and message.kind == "community_public" then
        sawPublic = true
    elseif outgoing.recipient == 88 and message.kind == "community_snapshot"
        and message.requestId == "login-88" then
        sawLogin = message.payload.sessionToken == "community-session"
    elseif outgoing.recipient == 88 and message.kind == "community_snapshot"
        and message.requestId == "hack-75" then
        local confirmed = message.payload.confirmedRequestIds or {}
        sawHackConfirmation = #confirmed == 2
            and confirmed[1] == "hack-25"
            and confirmed[2] == "hack-75"
            and message.payload.details.count == 100
    elseif outgoing.recipient == 88 and message.kind == "community_snapshot"
        and message.requestId == "prestige-88" then
        sawPrestige = message.payload.details
            and message.payload.details.code == "prestige_complete"
    elseif outgoing.recipient == 88 and message.kind == "community_logout" then
        sawLogout = true
    end
end
equal(sawPublic, true, "public Community Terminal response")
equal(sawLogin, true, "temporary Community Terminal session")
equal(sawHackConfirmation, true, "batched hack confirmation")
equal(sawPrestige, true, "prestige confirmation")
equal(sawLogout, true, "Community Terminal logout response")

local sawTerminalAudit = false
for _, entry in ipairs(state.auditLog or {}) do
    if entry.action == "community_terminal_approved" then
        sawTerminalAudit = true
        break
    end
end
equal(sawTerminalAudit, true, "Community Terminal approval audit")

print("host_community_spec.lua: all tests passed")
