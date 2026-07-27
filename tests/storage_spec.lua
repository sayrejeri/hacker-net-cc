local realDofile = dofile

local common = {
    findPeripheralNames = function(peripheralType)
        if peripheralType == "drive" then
            return { "drive_1" }
        end
        return {}
    end,
    readTable = function(path)
        if path == "disk/hacker_net_state.db" then
            return {
                schema = 3,
                accounts = {},
                saveCounter = 7,
                savedAt = 123,
            }
        end
        return nil, "missing"
    end,
}

fs = {
    combine = function(left, right)
        return left .. "/" .. right
    end,
    exists = function(path)
        return path == "disk/hacker_net_state.db"
    end,
    isReadOnly = function()
        return false
    end,
    isDir = function()
        return false
    end,
    getDir = function(path)
        return path:match("^(.*)/[^/]+$") or ""
    end,
    getFreeSpace = function()
        return 500000
    end,
    getCapacity = function()
        return 1000000
    end,
    getSize = function()
        return 100
    end,
}

peripheral = {
    wrap = function(name)
        if name ~= "drive_1" then
            return nil
        end
        return {
            getDiskLabel = function()
                return "HACKER_NET_BACKUP"
            end,
            getMountPath = function()
                return "disk"
            end,
            getDiskID = function()
                return 42
            end,
        }
    end,
}

dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    end
    return realDofile(path)
end

local storage = realDofile("hacker_net/lib/storage.lua")
local statuses = storage.backupStatus()

assert(#statuses == 1, "backup status did not include the connected disk")
assert(statuses[1].drive == "drive_1", "backup status drive name")
assert(statuses[1].diskId == 42, "backup status disk ID")
assert(statuses[1].valid == true, "backup status validity")
assert(statuses[1].saveCounter == 7, "backup status save number")
assert(statuses[1].savedAt == 123, "backup status saved time")
assert(statuses[1].role == "backup", "legacy backup label did not migrate to backup role")
assert(statuses.internal.free == 500000, "internal free space was not reported")

print("storage_spec.lua: all tests passed")
