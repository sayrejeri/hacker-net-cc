local realDofile = dofile

local function deepCopy(value, seen)
    if type(value) ~= "table" then
        return value
    end
    seen = seen or {}
    if seen[value] then
        return seen[value]
    end
    local output = {}
    seen[value] = output
    for key, child in pairs(value) do
        output[deepCopy(key, seen)] = deepCopy(child, seen)
    end
    return output
end

local serialized = {}
local serialCounter = 0
textutils = {
    serialize = function(value)
        serialCounter = serialCounter + 1
        local token = "SERIAL:" .. tostring(serialCounter)
        serialized[token] = deepCopy(value)
        return token
    end,
}

local files = {}
local directories = {
    ["/"] = true,
    disk1 = true,
    disk2 = true,
    disk3 = true,
    disk4 = true,
    disk5 = true,
    disk6 = true,
    disk7 = true,
    disk8 = true,
    disk9 = true,
}
local capacities = {
    ["/"] = 1000000,
    disk1 = 2000000,
    disk2 = 2000000,
    disk3 = 2000000,
    disk4 = 2000000,
    disk5 = 2000000,
    disk6 = 5000000,
    disk7 = 100,
    disk8 = 2000000,
    disk9 = 2000000,
}

local function combine(left, right)
    if left == "/" then
        return "/" .. tostring(right):gsub("^/+", "")
    end
    return (tostring(left):gsub("/+$", "")
        .. "/" .. tostring(right):gsub("^/+", "")):gsub("//+", "/")
end

local function getDir(path)
    path = tostring(path)
    if path == "/" or not path:find("/", 1, true) then
        return ""
    end
    local directory = path:match("^(.*)/[^/]+$") or ""
    return directory == "" and "/" or directory
end

local function mountFor(path)
    if capacities[tostring(path)] then
        return tostring(path)
    end
    local first = tostring(path):match("^([^/]+)/")
    if first and capacities[first] then
        return first
    end
    return "/"
end

local function usedOn(mount)
    local used = 0
    for path, contents in pairs(files) do
        if mountFor(path) == mount then
            used = used + #contents
        end
    end
    return used
end

fs = {
    combine = combine,
    getDir = getDir,
    exists = function(path)
        return files[path] ~= nil or directories[path] == true
    end,
    isDir = function(path)
        return directories[path] == true
    end,
    makeDir = function(path)
        local current = tostring(path)
        while current ~= "" and current ~= "/" do
            directories[current] = true
            current = getDir(current)
        end
        directories["/"] = true
    end,
    isReadOnly = function()
        return false
    end,
    getFreeSpace = function(path)
        local mount = mountFor(path)
        return capacities[mount] - usedOn(mount)
    end,
    getCapacity = function(path)
        return capacities[mountFor(path)]
    end,
    getSize = function(path)
        return #(files[path] or "")
    end,
    open = function(path, mode)
        if mode ~= "w" then
            return nil
        end
        local buffer = ""
        return {
            write = function(value)
                buffer = buffer .. tostring(value)
            end,
            flush = function() end,
            close = function()
                files[path] = buffer
            end,
        }
    end,
    delete = function(path)
        files[path] = nil
        if directories[path] then
            local prefix = tostring(path):gsub("/+$", "") .. "/"
            for child in pairs(files) do
                if child:sub(1, #prefix) == prefix then
                    files[child] = nil
                end
            end
            directories[path] = nil
        end
    end,
    move = function(source, destination)
        if files[source] == nil then
            error("missing source " .. tostring(source))
        end
        files[destination] = files[source]
        files[source] = nil
    end,
}

local driveDefinitions = {
    drive_data = { mount = "disk1", id = 1, label = "HN_DATA" },
    drive_backup_legacy = { mount = "disk2", id = 2, label = "HACKER_NET_BACKUP" },
    drive_backup_green = { mount = "disk3", id = 3 },
    drive_archive = { mount = "disk4", id = 4 },
    drive_recovery = { mount = "disk5", id = 5 },
    drive_update = { mount = "disk6", id = 6 },
    drive_tiny = { mount = "disk7", id = 7 },
    drive_recovery_red = { mount = "disk8", id = 8 },
    drive_archive_blue = { mount = "disk9", id = 9 },
}

peripheral = {
    wrap = function(name)
        local definition = driveDefinitions[name]
        if not definition then
            return nil
        end
        return {
            getMountPath = function()
                return definition.mount
            end,
            getDiskID = function()
                return definition.id
            end,
            getDiskLabel = function()
                return definition.label
            end,
            setDiskLabel = function(label)
                definition.label = label
            end,
        }
    end,
}

local nowValue = 1000
local common = {
    findPeripheralNames = function(kind)
        if kind ~= "drive" then
            return {}
        end
        return {
            "drive_archive",
            "drive_archive_blue",
            "drive_backup_green",
            "drive_backup_legacy",
            "drive_data",
            "drive_recovery",
            "drive_recovery_red",
            "drive_tiny",
            "drive_update",
        }
    end,
    readTable = function(path)
        local value = files[path] and serialized[files[path]]
        if not value then
            return nil, "missing"
        end
        return deepCopy(value)
    end,
    deepCopy = deepCopy,
    now = function()
        nowValue = nowValue + 1
        return nowValue
    end,
    sanitizeName = function(value, fallback)
        value = tostring(value or ""):gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if value == "" then
            value = fallback or ""
        end
        return value:sub(1, 20)
    end,
}

dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    end
    return realDofile(path)
end

local function putState(path, state)
    local directory = getDir(path)
    if directory ~= "" then
        fs.makeDir(directory)
    end
    files[path] = textutils.serialize(state)
end

local function equal(actual, expected, label)
    if actual ~= expected then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

local storage = realDofile("hacker_net/lib/storage.lua")
local config = {
    storageAssignments = {
        ["disk:1"] = { role = "data", alias = "LIVE" },
        ["disk:3"] = { role = "backup", alias = "GREEN" },
        ["disk:4"] = { role = "archive", alias = "HISTORY" },
        ["disk:5"] = { role = "recovery", alias = "SAFE" },
        ["disk:6"] = { role = "update", alias = "UPDATES" },
        ["disk:8"] = { role = "recovery", alias = "RED SAFE" },
        ["disk:9"] = { role = "archive", alias = "BLUE HISTORY" },
    },
}

putState("/hacker_net/data/state.db", {
    schema = 3,
    accounts = {},
    saveCounter = 3,
})
putState("disk1/hacker_net/state.db", {
    schema = 4,
    accounts = {},
    saveCounter = 4,
})
putState("disk2/hacker_net_state.db", {
    schema = 3,
    accounts = {},
    saveCounter = 5,
})

local loaded, source = storage.load(config)
equal(loaded.saveCounter, 5, "newest valid copy selected")
if not source:find("legacy backup", 1, true) then
    error("legacy backup source was not identified")
end

local media = storage.media(config)
equal(#media, 9, "all connected media discovered")
local roleCounts = {}
for _, entry in ipairs(media) do
    roleCounts[entry.role] = (roleCounts[entry.role] or 0) + 1
end
equal(roleCounts.data, 1, "one live DATA disk")
equal(roleCounts.backup, 2, "multiple BACKUP disks")
equal(roleCounts.archive, 2, "multiple ARCHIVE disks")
equal(roleCounts.recovery, 2, "multiple RECOVERY disks")
equal(roleCounts.update, 1, "one UPDATE disk")
equal(storage.assignedRoleCount(config, "backup"), 1, "explicit BACKUP assignment count")

local account = {
    id = "HN-000001",
    data = 100,
    lifetimeData = 200,
    purchaseHistory = {},
    transferHistory = {},
    prestigeHistory = {},
    recentRequests = {},
    recentRequestOrder = {},
}
for index = 1, 52 do
    account.purchaseHistory[index] = { at = index, item = "script" }
    account.transferHistory[index] = { at = index, method = "test" }
    account.prestigeHistory[index] = { at = index, prestige = index }
end
local state = {
    schema = 4,
    accounts = { ["42"] = account },
    auditLog = {},
    saveCounter = 5,
}
for index = 1, 452 do
    state.auditLog[index] = { id = index, action = "test" }
end

local saved, saveStatus = storage.save(state, true, config)
equal(saved, true, "multi-drive save")
equal(saveStatus.primaryPath, "disk1/hacker_net/state.db", "DATA disk primary path")
equal(saveStatus.mirrored, 2, "both BACKUP disks mirrored")
equal(saveStatus.recovery, "ok", "RECOVERY disk written")
equal(saveStatus.recoveries, 2, "both RECOVERY disks written")
equal(state.saveCounter, 6, "save counter advanced")
equal(#state.auditLog, 250, "old audit history archived")
equal(#account.purchaseHistory, 50, "old purchase history archived")
equal(#account.transferHistory, 50, "old transfer history archived")
equal(#account.prestigeHistory, 50, "old prestige history archived")
equal(saveStatus.archive.parts, 3, "large history split across archive parts")
if not files["disk4/hacker_net/archive/6-1001-part01.db"]
    or not files["disk9/hacker_net/archive/6-1001-part02.db"]
    or not files["disk4/hacker_net/archive/6-1001-part03.db"] then
    error("ARCHIVE disks did not receive the distributed history parts")
end
if not files["disk2/hacker_net/backup.db"]
    or not files["disk3/hacker_net/backup.db"] then
    error("one or more BACKUP mirrors were not written")
end
if not files["disk5/hacker_net/recovery.db"] then
    error("RECOVERY disk did not receive a compact copy")
end
if not files["disk8/hacker_net/recovery.db"] then
    error("second RECOVERY disk did not receive a compact copy")
end

local updateMount, updateMedia = storage.bestUpdateMount(config, 1000)
equal(updateMount, "disk6", "dedicated UPDATE disk selected")
equal(updateMedia.role, "update", "UPDATE role metadata")

putState("/hacker_net/data/state.db", state)
putState("/hacker_net/data/state.db.bak", state)
local migrated, migration = storage.migrateInternal(config, state)
equal(migrated, true, "verified DATA migration")
equal(migration.path, "disk1/hacker_net/state.db", "migration destination")
equal(fs.exists("/hacker_net/data/state.db"), false, "full internal state removed after migration")
equal(fs.exists("/hacker_net/data/state.db.bak"), false, "full internal backup removed after migration")
equal(fs.exists("/hacker_net/data/recovery.db"), true, "compact internal recovery retained")

local tinyState = {
    schema = 4,
    accounts = {},
    auditLog = {},
    saveCounter = 9,
}
putState("disk7/hacker_net/state.db", tinyState)
local tinyOriginal = files["disk7/hacker_net/state.db"]
local tinyConfig = {
    storageAssignments = {
        ["disk:1"] = { role = "unassigned", alias = "" },
        ["disk:7"] = { role = "data", alias = "TINY" },
    },
}
local tinySaved, tinyStatus = storage.save(tinyState, false, tinyConfig)
equal(tinySaved, false, "low-space save refused")
if not tostring(tinyStatus.primary):find("Not enough space", 1, true) then
    error("low-space save did not report the required capacity")
end
equal(files["disk7/hacker_net/state.db"], tinyOriginal, "valid current save retained on low-space failure")
equal(tinyState.saveCounter, 9, "failed save counter rolled back")

local uniquenessConfig = deepCopy(config)
local reassigned, reassignmentError = storage.assign(
    uniquenessConfig,
    "disk:3",
    "data",
    "NEW LIVE"
)
equal(reassigned, true, reassignmentError or "reassign DATA disk")
equal(uniquenessConfig.storageAssignments["disk:3"].role, "data", "new DATA assignment")
equal(uniquenessConfig.storageAssignments["disk:1"].role, "unassigned", "old DATA assignment cleared")
equal(driveDefinitions.drive_backup_green.label, "HN_DATA", "new DATA media label")
equal(driveDefinitions.drive_data.label, nil, "old DATA media label cleared")

print("storage_roles_spec.lua: all tests passed")
