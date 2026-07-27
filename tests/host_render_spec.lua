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

rednet = {
    host = function()
        return true
    end,
    unhost = function()
        return true
    end,
    send = function()
        return true
    end,
}

keys = {
    p = 25,
    s = 31,
    u = 22,
    q = 16,
}

local common = realDofile("hacker_net/lib/common.lua")
local economy = realDofile("hacker_net/game/economy.lua")
local progression = realDofile("hacker_net/game/progression.lua")
local config = {
    role = "host",
    hostname = "htp",
    hostSecret = "test-secret",
    backupInterval = 20,
    tickSeconds = 1,
    requireBackupDisk = false,
    requireJoinApproval = true,
    monitors = {},
    monitorScale = {},
    displayConfigVersion = 3,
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
common.findPeripheralNames = function()
    return {}
end

local account = economy.newAccount("HN-000001", "Tester", 0, 42)
account.data = 1234
account.lifetimeData = 4321
account.cores.script = 2
local state = {
    schema = 3,
    saveCounter = 4,
    nextAccountId = 2,
    accounts = {
        ["42"] = account,
    },
    paused = false,
    totalGenerated = 999,
    createdAt = 0,
}

local storage = {
    BACKUP_LABEL = "HACKER_NET_BACKUP",
    STATE_PATH = "/hacker_net/data/state.db",
    ROLE_NAMES = {
        data = "LIVE DATA",
        backup = "BACKUP",
        archive = "HISTORY ARCHIVE",
        recovery = "RECOVERY",
        update = "UPDATE SPACE",
    },
    load = function()
        return state, "render test"
    end,
    backupMounts = function()
        return {
            { drive = "drive_1", mount = "disk", path = "disk/hacker_net_state.db" },
            { drive = "drive_2", mount = "disk2", path = "disk2/hacker_net_state.db" },
            { drive = "drive_3", mount = "disk3", path = "disk3/hacker_net_state.db" },
        }
    end,
    roleMounts = function()
        return {}
    end,
    assignedRoleCount = function()
        return 0
    end,
    backupStatus = function()
        local result = {
            {
                key = "disk:10",
                drive = "drive_1",
                mount = "disk",
                diskId = 10,
                alias = "GREEN",
                role = "backup",
                writable = true,
                free = 750000,
                capacity = 1000000,
                path = "disk/hacker_net/backup.db",
                valid = true,
                saveCounter = state.saveCounter,
            },
        }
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
            mirrored = 3,
            mirrorErrors = {},
        }
    end,
    mirror = function(_, status)
        return true, status
    end,
}

dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    elseif path == "/hacker_net/lib/display.lua" then
        return realDofile("hacker_net/lib/display.lua")
    elseif path == "/hacker_net/lib/security.lua" then
        return realDofile("hacker_net/lib/security.lua")
    elseif path == "/hacker_net/game/economy.lua" then
        return economy
    elseif path == "/hacker_net/game/progression.lua" then
        return progression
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
        77,
        common.packet("hello", {
            displayName = "New Player",
            clientVersion = "0.6.0",
        }, "register-77"),
        common.PROTOCOL,
    },
    { "mouse_click", 1, 19, 18 },
    { "mouse_click", 1, 30, 15 },
    {
        "rednet_message",
        77,
        common.packet("hello", {
            displayName = "New Player",
            clientVersion = "0.6.0",
            authNonce = "approved-nonce",
        }, "connect-77"),
        common.PROTOCOL,
    },
    { "mouse_click", 1, 10, 18 },
    { "mouse_click", 1, 5, 6 },
    { "mouse_click", 1, 35, 7 },
    { "mouse_click", 1, 32, 18 },
    { "mouse_click", 1, 4, 18 },
    { "mouse_click", 1, 5, 15 },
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

local rendered = {}
for _, write in ipairs(native.writes) do
    rendered[#rendered + 1] = write.text
end
rendered = table.concat(rendered, "\n")

if not rendered:find("HTP NETWORK", 1, true) then
    error("host UI did not render the HTP network identity")
end
if not rendered:find("PAUSE HTP NETWORK?", 1, true) then
    error("host UI did not render the pause confirmation")
end
if not rendered:find("PENDING JOIN REQUEST", 1, true)
    or not rendered:find("New Player", 1, true)
    or not rendered:find("COMPUTER #77", 1, true) then
    error("host Security page did not render the pending join approval")
end
if not rendered:find("HN-000001", 1, true)
    or not rendered:find("Tester", 1, true)
    or not rendered:find("#42", 1, true) then
    error("host Players page did not render account identity fields")
end
if not rendered:find("SUMMARY", 1, true)
    or not rendered:find("SET DATA", 1, true)
    or not rendered:find("ACCESS", 1, true)
    or not rendered:find("HISTORY", 1, true)
    or not rendered:find("NEW ACCESS CODE", 1, true)
    or not rendered:find("CLEAR PIN", 1, true) then
    error("host player editor did not render its account controls")
end
if not rendered:find("ROLE BACKUP", 1, true)
    or not rendered:find("GREEN", 1, true)
    or not rendered:find("COMPUTER FREE", 1, true) then
    error("host Storage page did not render assigned media and capacity")
end

local registered = state.accounts["77"]
if not registered then
    error("host did not register the new client")
end
if registered.displayName ~= "New Player" then
    error("new client display name was assigned to the wrong account field")
end
if registered.computerId ~= 77 then
    error("new client computer ID was assigned to the wrong account field")
end
if not tostring(registered.id):match("^HN%-%d%d%d%d%d%d$") then
    error("new client did not receive a permanent Hacker Net account ID")
end
if type(registered.createdAt) ~= "number" then
    error("new client creation timestamp was not stored as a number")
end
if type(registered.clientSecret) ~= "string" or registered.clientSecret == "" then
    error("approved client did not receive a saved terminal credential")
end
if not state.auditLog[1] or state.auditLog[1].action ~= "account_registered" then
    error("approved registration was not written to the permanent audit log")
end

print("host_render_spec.lua: all tests passed")
