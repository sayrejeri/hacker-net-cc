local common = dofile("/hacker_net/lib/common.lua")

local storage = {}

storage.STATE_PATH = "/hacker_net/data/state.db"
storage.BACKUP_LABEL = "HACKER_NET_BACKUP"
storage.DISK_FILE = "hacker_net_state.db"

local function validState(value)
    return type(value) == "table"
        and (tonumber(value.schema) == 1 or tonumber(value.schema) == 2 or tonumber(value.schema) == 3)
        and type(value.accounts) == "table"
end

local function readState(path)
    local value, err = common.readTable(path)
    if not value then
        return nil, err
    end
    if not validState(value) then
        return nil, "Invalid Hacker Net state"
    end
    return value
end

function storage.backupMounts()
    local mounts = {}
    for _, name in ipairs(common.findPeripheralNames("drive")) do
        local drive = peripheral.wrap(name)
        local ok, label = pcall(drive.getDiskLabel)
        if ok and label == storage.BACKUP_LABEL then
            local mountOk, mount = pcall(drive.getMountPath)
            if mountOk and mount then
                mounts[#mounts + 1] = {
                    drive = name,
                    mount = mount,
                    path = fs.combine(mount, storage.DISK_FILE),
                }
            end
        end
    end
    return mounts
end

function storage.backupStatus()
    local statuses = {}
    for _, mount in ipairs(storage.backupMounts()) do
        local drive = peripheral.wrap(mount.drive)
        local diskId
        if drive and type(drive.getDiskID) == "function" then
            local idOk, value = pcall(drive.getDiskID)
            if idOk then
                diskId = value
            end
        end

        local entry = {
            drive = mount.drive,
            mount = mount.mount,
            path = mount.path,
            diskId = diskId,
            valid = false,
            saveCounter = 0,
        }
        if fs.exists(mount.path) then
            local state, readError = readState(mount.path)
            if state then
                entry.valid = true
                entry.saveCounter = tonumber(state.saveCounter) or 0
                entry.savedAt = tonumber(state.savedAt)
            else
                entry.error = tostring(readError)
            end
        else
            entry.error = "Waiting for first mirror"
        end
        statuses[#statuses + 1] = entry
    end
    return statuses
end

function storage.labelBlankFloppies()
    local labeled = {}
    for _, name in ipairs(common.findPeripheralNames("drive")) do
        local drive = peripheral.wrap(name)
        local ok, diskId = pcall(drive.getDiskID)
        local labelOk, label = pcall(drive.getDiskLabel)
        if ok and diskId and labelOk and (label == nil or label == "") then
            local setOk = pcall(drive.setDiskLabel, storage.BACKUP_LABEL)
            if setOk then
                labeled[#labeled + 1] = name
            end
        end
    end
    return labeled
end

function storage.load()
    local primary, primaryError = readState(storage.STATE_PATH)
    if primary then
        return primary, "internal"
    end

    local fallback = storage.STATE_PATH .. ".bak"
    local backup = readState(fallback)
    if backup then
        return backup, "internal backup"
    end

    local newest, source
    for _, mount in ipairs(storage.backupMounts()) do
        local candidate = readState(mount.path)
        if candidate and (not newest or (candidate.saveCounter or 0) > (newest.saveCounter or 0)) then
            newest = candidate
            source = mount.drive
        end
    end
    if newest then
        return newest, "floppy " .. source
    end

    return nil, primaryError or "No state found"
end

local function writePrimary(state)
    state.saveCounter = (state.saveCounter or 0) + 1
    state.savedAt = common.now()

    local ok, err = common.writeTableAtomic(storage.STATE_PATH, state)
    if not ok then
        state.saveCounter = state.saveCounter - 1
        return false, {
            primary = err,
            mirrored = 0,
            mirrorErrors = {},
        }
    end

    return true, {
        primary = "ok",
        mirrored = 0,
        mirrorErrors = {},
    }
end

function storage.mirror(state, status)
    status = status or {
        primary = "ok",
        mirrored = 0,
        mirrorErrors = {},
    }
    status.mirrored = 0
    status.mirrorErrors = {}
    for _, mount in ipairs(storage.backupMounts()) do
        local mirrorOk, mirrorError = common.writeTableAtomic(mount.path, state)
        if mirrorOk then
            status.mirrored = status.mirrored + 1
        else
            status.mirrorErrors[#status.mirrorErrors + 1] = mount.drive .. ": " .. tostring(mirrorError)
        end
    end
    return true, status
end

function storage.save(state, mirrorNow)
    local ok, status = writePrimary(state)
    if not ok then
        return false, status
    end
    if mirrorNow then
        return storage.mirror(state, status)
    end
    return true, status
end

return storage
