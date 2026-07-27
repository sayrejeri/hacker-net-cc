local common = dofile("/hacker_net/lib/common.lua")

local storage = {}

storage.STATE_PATH = "/hacker_net/data/state.db"
storage.RECOVERY_PATH = "/hacker_net/data/recovery.db"
storage.BACKUP_LABEL = "HACKER_NET_BACKUP"
storage.DISK_FILE = "hacker_net_state.db"
storage.ROLE_ORDER = { "data", "backup", "archive", "recovery", "update" }
storage.ROLE_LABELS = {
    data = "HN_DATA",
    backup = "HN_BACKUP",
    archive = "HN_ARCHIVE",
    recovery = "HN_RECOVERY",
    update = "HN_UPDATE",
}
storage.ROLE_NAMES = {
    data = "LIVE DATA",
    backup = "BACKUP",
    archive = "HISTORY ARCHIVE",
    recovery = "RECOVERY",
    update = "UPDATE SPACE",
}

local roleByLabel = {
    [storage.BACKUP_LABEL] = "backup",
}
for role, label in pairs(storage.ROLE_LABELS) do
    roleByLabel[label] = role
end

local function validState(value)
    local schema = tonumber(type(value) == "table" and value.schema)
    return type(value) == "table"
        and schema ~= nil
        and schema >= 1
        and schema <= 4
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

local function safeCall(target, method, ...)
    if not target or type(target[method]) ~= "function" then
        return nil
    end
    local ok, value = pcall(target[method], ...)
    if ok then
        return value
    end
end

local function pathSize(path)
    if not fs.exists(path) or fs.isDir(path) then
        return 0
    end
    local ok, value = pcall(fs.getSize, path)
    return ok and tonumber(value) or 0
end

local function spaceAt(path)
    local directory = fs.getDir(path)
    while directory ~= "" and not fs.exists(directory) do
        directory = fs.getDir(directory)
    end
    if directory == "" then
        directory = "/"
    end
    local freeOk, free = pcall(fs.getFreeSpace, directory)
    local capacityOk, capacity = pcall(fs.getCapacity, directory)
    return {
        free = freeOk and free or nil,
        capacity = capacityOk and capacity or nil,
    }
end

local function enoughSpace(free, required)
    return free == "unlimited"
        or (tonumber(free) ~= nil and tonumber(free) >= tonumber(required))
end

local function ensureDirectory(path)
    local directory = fs.getDir(path)
    if directory ~= "" and not fs.exists(directory) then
        local ok, err = pcall(fs.makeDir, directory)
        if not ok then
            return false, tostring(err)
        end
    end
    return true
end

local function writeContents(path, contents)
    local directoryOk, directoryError = ensureDirectory(path)
    if not directoryOk then
        return false, directoryError
    end
    local handle, openError = fs.open(path, "w")
    if not handle then
        return false, tostring(openError or ("Could not open " .. path))
    end
    local writeOk, writeError = pcall(function()
        handle.write(contents)
        if type(handle.flush) == "function" then
            handle.flush()
        end
        handle.close()
    end)
    if not writeOk then
        pcall(handle.close)
        return false, tostring(writeError)
    end
    return true
end

local function serializedState(state)
    local ok, value = pcall(textutils.serialize, state)
    if not ok or type(value) ~= "string" then
        return nil, tostring(value or "Could not serialize state")
    end
    return value
end

-- Keep a valid current file until the complete replacement has been written.
-- If space is tight, an older .bak may be removed first; the current file is
-- never removed before the temporary replacement is complete.
local function writeAtomic(path, state, verifier)
    local contents, serializeError = serializedState(state)
    if not contents then
        return false, serializeError
    end
    local temporary = path .. ".tmp"
    local backup = path .. ".bak"
    local required = #contents + 256

    local directoryOk, directoryError = ensureDirectory(path)
    if not directoryOk then
        return false, directoryError
    end
    if fs.exists(temporary) then
        pcall(fs.delete, temporary)
    end

    local available = spaceAt(path)
    if not enoughSpace(available.free, required) and fs.exists(backup) then
        pcall(fs.delete, backup)
        available = spaceAt(path)
    end
    if not enoughSpace(available.free, required) then
        return false, "Not enough space for save (need "
            .. tostring(required) .. " bytes, free " .. tostring(available.free or "?") .. ")"
    end

    local wrote, writeError = writeContents(temporary, contents)
    if not wrote then
        if fs.exists(temporary) then
            pcall(fs.delete, temporary)
        end
        return false, writeError
    end
    local verify = common.readTable(temporary)
    local verified
    if type(verifier) == "function" then
        verified = verify and verifier(verify) == true
    else
        verified = validState(verify)
            and tonumber(verify.saveCounter) == tonumber(state.saveCounter)
    end
    if not verified then
        pcall(fs.delete, temporary)
        return false, "Temporary save verification failed"
    end

    local replaced, replaceError = pcall(function()
        if fs.exists(backup) then
            fs.delete(backup)
        end
        if fs.exists(path) then
            fs.move(path, backup)
        end
        fs.move(temporary, path)
    end)
    if not replaced then
        if fs.exists(temporary) then
            pcall(fs.delete, temporary)
        end
        if not fs.exists(path) and fs.exists(backup) then
            pcall(fs.move, backup, path)
        end
        return false, tostring(replaceError)
    end
    return true, #contents
end

-- Backup disks are redundant with the primary and with one another. Replacing
-- one mirror may discard that disk's previous mirror to make room, while every
-- other valid copy remains untouched.
local function writeMirror(path, state)
    local contents, serializeError = serializedState(state)
    if not contents then
        return false, serializeError
    end
    local temporary = path .. ".tmp"
    local required = #contents + 256
    local directoryOk, directoryError = ensureDirectory(path)
    if not directoryOk then
        return false, directoryError
    end
    if fs.exists(temporary) then
        pcall(fs.delete, temporary)
    end
    local available = spaceAt(path)
    if not enoughSpace(available.free, required) and fs.exists(path) then
        pcall(fs.delete, path)
        available = spaceAt(path)
    end
    if not enoughSpace(available.free, required) then
        return false, "Not enough space for mirror (need "
            .. tostring(required) .. " bytes, free " .. tostring(available.free or "?") .. ")"
    end
    local wrote, writeError = writeContents(temporary, contents)
    if not wrote then
        pcall(fs.delete, temporary)
        return false, writeError
    end
    local verify = readState(temporary)
    if not verify or tonumber(verify.saveCounter) ~= tonumber(state.saveCounter) then
        pcall(fs.delete, temporary)
        return false, "Mirror verification failed"
    end
    if fs.exists(path) then
        pcall(fs.delete, path)
    end
    local moved, moveError = pcall(fs.move, temporary, path)
    if not moved then
        pcall(fs.delete, temporary)
        return false, tostring(moveError)
    end
    return true, #contents
end

local function assignmentKey(entry)
    if entry.diskId ~= nil then
        return "disk:" .. tostring(entry.diskId)
    end
    return "drive:" .. tostring(entry.drive)
end

local function normalizeAssignments(config)
    config = type(config) == "table" and config or {}
    config.storageAssignments = type(config.storageAssignments) == "table"
        and config.storageAssignments or {}
    return config.storageAssignments
end

function storage.isRole(role)
    for _, expected in ipairs(storage.ROLE_ORDER) do
        if role == expected then
            return true
        end
    end
    return role == "unassigned"
end

function storage.assignedRoleCount(config, role)
    local count = 0
    for _, assignment in pairs(normalizeAssignments(config)) do
        if type(assignment) == "table" and assignment.role == role then
            count = count + 1
        end
    end
    return count
end

function storage.media(config)
    local assignments = normalizeAssignments(config)
    local media = {}
    for _, name in ipairs(common.findPeripheralNames("drive")) do
        local drive = peripheral.wrap(name)
        local mount = safeCall(drive, "getMountPath")
        if mount then
            local diskId = safeCall(drive, "getDiskID")
            local label = safeCall(drive, "getDiskLabel")
            local entry = {
                drive = name,
                mount = mount,
                diskId = diskId,
                label = label,
                writable = safeCall(fs, "isReadOnly", mount) ~= true,
            }
            entry.key = assignmentKey(entry)
            local assigned = assignments[entry.key]
            if type(assigned) ~= "table" and diskId ~= nil then
                assigned = assignments[tostring(diskId)]
            end
            entry.role = type(assigned) == "table" and assigned.role or roleByLabel[label]
            if not storage.isRole(entry.role) then
                entry.role = "unassigned"
            end
            entry.role = entry.role or "unassigned"
            entry.alias = type(assigned) == "table" and tostring(assigned.alias or "") or ""
            local status = spaceAt(mount)
            entry.free = status.free
            entry.capacity = status.capacity
            entry.used = tonumber(entry.capacity) and tonumber(entry.free)
                and math.max(0, tonumber(entry.capacity) - tonumber(entry.free)) or nil
            media[#media + 1] = entry
        end
    end
    table.sort(media, function(left, right)
        if left.role ~= right.role then
            return tostring(left.role) < tostring(right.role)
        end
        if left.diskId ~= right.diskId then
            return tostring(left.diskId or left.drive) < tostring(right.diskId or right.drive)
        end
        return left.drive < right.drive
    end)
    return media
end

function storage.roleMounts(config, role)
    local output = {}
    for _, entry in ipairs(storage.media(config)) do
        if entry.role == role and entry.writable then
            output[#output + 1] = entry
        end
    end
    return output
end

function storage.assign(config, identifier, role, alias)
    if not storage.isRole(role) then
        return false, "Unknown storage role"
    end
    local connected = storage.media(config)
    local selected
    for _, entry in ipairs(connected) do
        if tostring(entry.key) == tostring(identifier)
            or tostring(entry.diskId) == tostring(identifier)
            or tostring(entry.drive) == tostring(identifier) then
            selected = entry
            break
        end
    end
    if not selected then
        return false, "Storage disk is no longer connected"
    end
    if role ~= "unassigned" and not selected.writable then
        return false, "Storage disk is read-only"
    end
    local assignments = normalizeAssignments(config)
    if role == "unassigned" then
        assignments[selected.key] = {
            role = "unassigned",
            alias = "",
            diskId = selected.diskId,
            drive = selected.drive,
        }
    else
        if role == "data" then
            local oldData = {}
            for _, entry in ipairs(connected) do
                if entry.key ~= selected.key and entry.role == "data" then
                    oldData[#oldData + 1] = entry
                end
            end
            for key, assignment in pairs(assignments) do
                if type(assignment) == "table" and assignment.role == "data" then
                    assignment.role = "unassigned"
                    assignment.alias = ""
                end
            end
            for _, entry in ipairs(oldData) do
                assignments[entry.key] = {
                    role = "unassigned",
                    alias = "",
                    diskId = entry.diskId,
                    drive = entry.drive,
                }
                local oldDrive = peripheral.wrap(entry.drive)
                if oldDrive and type(oldDrive.setDiskLabel) == "function" then
                    pcall(oldDrive.setDiskLabel, nil)
                end
            end
        end
        assignments[selected.key] = {
            role = role,
            alias = common.sanitizeName(alias or selected.alias or "", ""):sub(1, 16),
            diskId = selected.diskId,
            drive = selected.drive,
        }
    end
    local drive = peripheral.wrap(selected.drive)
    if drive and type(drive.setDiskLabel) == "function" then
        pcall(drive.setDiskLabel, role == "unassigned" and nil or storage.ROLE_LABELS[role])
    end
    return true, selected.key
end

local function rolePath(entry, role)
    if role == "data" then
        return fs.combine(entry.mount, "hacker_net/state.db")
    elseif role == "recovery" then
        return fs.combine(entry.mount, "hacker_net/recovery.db")
    elseif role == "backup" then
        return fs.combine(entry.mount, "hacker_net/backup.db")
    end
end

local function legacyBackupPath(entry)
    return fs.combine(entry.mount, storage.DISK_FILE)
end

function storage.backupMounts(config)
    local mounts = {}
    for _, entry in ipairs(storage.media(config)) do
        if entry.role == "backup" then
            entry.path = rolePath(entry, "backup")
            entry.legacyPath = legacyBackupPath(entry)
            mounts[#mounts + 1] = entry
        end
    end
    return mounts
end

local function newestCandidate(candidates)
    local newest
    for _, candidate in ipairs(candidates) do
        local state = readState(candidate.path)
        if state and (not newest
            or (tonumber(state.saveCounter) or 0) > (tonumber(newest.state.saveCounter) or 0)) then
            newest = {
                state = state,
                source = candidate.source,
                path = candidate.path,
                priority = candidate.priority,
            }
        end
    end
    return newest
end

function storage.load(config)
    local candidates = {}
    for _, entry in ipairs(storage.roleMounts(config, "data")) do
        local path = rolePath(entry, "data")
        candidates[#candidates + 1] = {
            path = path,
            source = "data disk " .. tostring(entry.alias ~= "" and entry.alias or entry.diskId or entry.drive),
            priority = 1,
        }
        candidates[#candidates + 1] = {
            path = path .. ".bak",
            source = "data disk backup " .. tostring(entry.alias ~= "" and entry.alias or entry.diskId or entry.drive),
            priority = 2,
        }
    end
    candidates[#candidates + 1] = { path = storage.STATE_PATH, source = "internal", priority = 3 }
    candidates[#candidates + 1] = { path = storage.STATE_PATH .. ".bak", source = "internal backup", priority = 4 }
    candidates[#candidates + 1] = { path = storage.RECOVERY_PATH, source = "internal recovery", priority = 5 }
    for _, entry in ipairs(storage.roleMounts(config, "recovery")) do
        local path = rolePath(entry, "recovery")
        candidates[#candidates + 1] = {
            path = path,
            source = "recovery disk " .. tostring(entry.alias ~= "" and entry.alias or entry.diskId or entry.drive),
            priority = 6,
        }
    end
    for _, entry in ipairs(storage.backupMounts(config)) do
        candidates[#candidates + 1] = {
            path = entry.path,
            source = "backup disk " .. tostring(entry.alias ~= "" and entry.alias or entry.diskId or entry.drive),
            priority = 7,
        }
        candidates[#candidates + 1] = {
            path = entry.legacyPath,
            source = "legacy backup " .. tostring(entry.diskId or entry.drive),
            priority = 8,
        }
    end
    local newest = newestCandidate(candidates)
    if newest then
        return newest.state, newest.source, newest.path
    end
    return nil, "No valid Hacker Net state found"
end

local function primaryDestination(config)
    local data = storage.roleMounts(config, "data")
    if #data > 0 then
        return rolePath(data[1], "data"), data[1]
    end
    return storage.STATE_PATH, {
        drive = "internal",
        mount = "/",
        role = "data",
        alias = "COMPUTER",
        key = "internal",
    }
end

local function recoveryCopy(state)
    local copy = common.deepCopy(state)
    copy.auditLog = {}
    copy.joinRequests = {}
    copy.inviteCodes = {}
    copy.transferCodes = {}
    copy.quickLoginCodes = {}
    copy.communityTerminalRequests = {}
    copy.leaderboardHistory = {}
    copy.hallOfFame = {}
    copy.pendingArchive = nil
    for _, account in pairs(copy.accounts or {}) do
        account.purchaseHistory = {}
        account.transferHistory = {}
        account.prestigeHistory = {}
        account.recentRequests = {}
        account.recentRequestOrder = {}
    end
    return copy
end

local function archiveBatch(state)
    local batch = {
        schema = 1,
        createdAt = common.now(),
        saveCounter = (tonumber(state.saveCounter) or 0) + 1,
        audit = {},
        purchases = {},
        transfers = {},
        prestiges = {},
    }
    local auditLimit = 250
    while #(state.auditLog or {}) > auditLimit do
        batch.audit[#batch.audit + 1] = table.remove(state.auditLog, 1)
    end
    for _, account in pairs(state.accounts or {}) do
        while #(account.purchaseHistory or {}) > 50 do
            batch.purchases[#batch.purchases + 1] = {
                accountId = account.id,
                entry = table.remove(account.purchaseHistory, 1),
            }
        end
        while #(account.transferHistory or {}) > 50 do
            batch.transfers[#batch.transfers + 1] = {
                accountId = account.id,
                entry = table.remove(account.transferHistory, 1),
            }
        end
        while #(account.prestigeHistory or {}) > 50 do
            batch.prestiges[#batch.prestiges + 1] = {
                accountId = account.id,
                entry = table.remove(account.prestigeHistory, 1),
            }
        end
    end
    local count = #batch.audit + #batch.purchases + #batch.transfers + #batch.prestiges
    return count > 0 and batch or nil, count
end

local function splitArchive(batch)
    local parts = {}
    local current
    local currentCount = 0
    local function beginPart()
        current = {
            schema = batch.schema,
            createdAt = batch.createdAt,
            saveCounter = batch.saveCounter,
            audit = {},
            purchases = {},
            transfers = {},
            prestiges = {},
        }
        parts[#parts + 1] = current
        currentCount = 0
    end
    local function append(field, value)
        if not current or currentCount >= 100 then
            beginPart()
        end
        current[field][#current[field] + 1] = value
        currentCount = currentCount + 1
    end
    for _, value in ipairs(batch.audit or {}) do
        append("audit", value)
    end
    for _, value in ipairs(batch.purchases or {}) do
        append("purchases", value)
    end
    for _, value in ipairs(batch.transfers or {}) do
        append("transfers", value)
    end
    for _, value in ipairs(batch.prestiges or {}) do
        append("prestiges", value)
    end
    for index, part in ipairs(parts) do
        part.part = index
        part.parts = #parts
    end
    return parts
end

local function writeArchive(config, batch)
    local mounts = storage.roleMounts(config, "archive")
    table.sort(mounts, function(left, right)
        return tostring(left.diskId or left.drive) < tostring(right.diskId or right.drive)
    end)
    if #mounts == 0 then
        return false, "No archive disk assigned"
    end
    local parts = splitArchive(batch)
    local errors = {}
    local paths = {}
    local written = {}
    local bytes = 0
    local function rollbackParts()
        for index = #written, 1, -1 do
            local record = written[index]
            if fs.exists(record.path) then
                pcall(fs.delete, record.path)
            end
            if record.existed and fs.exists(record.path .. ".bak") then
                pcall(fs.move, record.path .. ".bak", record.path)
            elseif fs.exists(record.path .. ".bak") then
                pcall(fs.delete, record.path .. ".bak")
            end
        end
    end
    for partIndex, part in ipairs(parts) do
        local partWritten = false
        for attempt = 0, #mounts - 1 do
            local entry = mounts[((partIndex + attempt - 1) % #mounts) + 1]
            local suffix = #parts > 1 and ("-part" .. ("%02d"):format(partIndex)) or ""
            local path = fs.combine(
                entry.mount,
                "hacker_net/archive/"
                    .. tostring(batch.saveCounter) .. "-" .. tostring(batch.createdAt)
                    .. suffix .. ".db"
            )
            local existed = fs.exists(path)
            local wrote, result = writeAtomic(path, part, function(value)
                return type(value) == "table"
                    and tonumber(value.schema) == 1
                    and tonumber(value.saveCounter) == tonumber(batch.saveCounter)
                    and tonumber(value.part) == partIndex
                    and tonumber(value.parts) == #parts
            end)
            if wrote then
                paths[#paths + 1] = path
                written[#written + 1] = {
                    path = path,
                    existed = existed,
                }
                bytes = bytes + result
                partWritten = true
                break
            end
            errors[#errors + 1] = tostring(entry.drive)
                .. " part " .. tostring(partIndex) .. ": " .. tostring(result)
        end
        if not partWritten then
            rollbackParts()
            return false, table.concat(errors, "; ")
        end
    end
    return true, {
        path = paths[1],
        paths = paths,
        parts = #parts,
        bytes = bytes,
    }
end

function storage.save(state, mirrorNow, config)
    config = type(config) == "table" and config or {}
    local beforeArchive = common.deepCopy(state)
    local archive, archiveCount = archiveBatch(state)
    local archiveStatus
    if archive then
        local archived, result = writeArchive(config, archive)
        if archived then
            archiveStatus = {
                archived = archiveCount,
                path = result.path,
                paths = result.paths,
                parts = result.parts,
                bytes = result.bytes,
            }
        else
            state.auditLog = beforeArchive.auditLog
            for key, account in pairs(beforeArchive.accounts or {}) do
                if state.accounts[key] then
                    state.accounts[key].purchaseHistory = account.purchaseHistory
                    state.accounts[key].transferHistory = account.transferHistory
                    state.accounts[key].prestigeHistory = account.prestigeHistory
                end
            end
            archiveStatus = {
                archived = 0,
                pending = archiveCount,
                error = result,
            }
        end
    end

    state.saveCounter = (tonumber(state.saveCounter) or 0) + 1
    state.savedAt = common.now()
    local primaryPath, primaryMedia = primaryDestination(config)
    local saved, saveResult = writeAtomic(primaryPath, state)
    if not saved then
        state.saveCounter = state.saveCounter - 1
        return false, {
            primary = saveResult,
            primaryPath = primaryPath,
            primaryDisk = primaryMedia.key,
            mirrored = 0,
            mirrorErrors = {},
            archive = archiveStatus,
        }
    end

    local status = {
        primary = "ok",
        primaryPath = primaryPath,
        primaryDisk = primaryMedia.key,
        primaryBytes = saveResult,
        mirrored = 0,
        mirrorErrors = {},
        archive = archiveStatus,
    }

    local recoveryTargets = storage.roleMounts(config, "recovery")
    local compact = recoveryCopy(state)
    status.recoveries = 0
    status.recoveryErrors = {}
    for _, entry in ipairs(recoveryTargets) do
        local recoveryOk, recoveryError = writeAtomic(rolePath(entry, "recovery"), compact)
        if recoveryOk then
            status.recoveries = status.recoveries + 1
            status.recoveryDisk = status.recoveryDisk or entry.key
        else
            status.recoveryErrors[#status.recoveryErrors + 1] =
                tostring(entry.alias ~= "" and entry.alias or entry.drive)
                    .. ": " .. tostring(recoveryError)
        end
    end
    if status.recoveries > 0 then
        status.recovery = "ok"
    elseif primaryPath ~= storage.STATE_PATH then
        local recoveryOk, recoveryError = writeAtomic(storage.RECOVERY_PATH, compact)
        status.recovery = recoveryOk and "internal" or nil
        if not recoveryOk then
            status.recoveryErrors[#status.recoveryErrors + 1] =
                "internal: " .. tostring(recoveryError)
        end
    end
    status.recoveryError = status.recoveryErrors[1]

    if mirrorNow then
        return storage.mirror(state, status, config)
    end
    return true, status
end

function storage.mirror(state, status, config)
    status = status or {
        primary = "ok",
        mirrored = 0,
        mirrorErrors = {},
    }
    status.mirrored = 0
    status.mirrorErrors = {}
    for _, entry in ipairs(storage.backupMounts(config)) do
        local mirrorOk, mirrorResult = writeMirror(entry.path, state)
        if mirrorOk then
            status.mirrored = status.mirrored + 1
        else
            status.mirrorErrors[#status.mirrorErrors + 1] =
                tostring(entry.alias ~= "" and entry.alias or entry.drive) .. ": " .. tostring(mirrorResult)
        end
    end
    return true, status
end

function storage.backupStatus(config)
    local statuses = {}
    local primaryPath, primaryMedia = primaryDestination(config)
    for _, entry in ipairs(storage.media(config)) do
        local path = rolePath(entry, entry.role)
        local state
        local readError
        if path and fs.exists(path) then
            state, readError = readState(path)
        elseif entry.role == "backup" then
            local legacy = legacyBackupPath(entry)
            if fs.exists(legacy) then
                path = legacy
                state, readError = readState(legacy)
            end
        end
        statuses[#statuses + 1] = {
            key = entry.key,
            drive = entry.drive,
            mount = entry.mount,
            path = path,
            diskId = entry.diskId,
            label = entry.label,
            alias = entry.alias,
            role = entry.role,
            writable = entry.writable,
            free = entry.free,
            capacity = entry.capacity,
            used = entry.used,
            selectedPrimary = entry.key == primaryMedia.key and primaryPath == path,
            valid = state ~= nil,
            saveCounter = state and (tonumber(state.saveCounter) or 0) or 0,
            savedAt = state and tonumber(state.savedAt) or nil,
            error = readError or (path and "Waiting for first save" or nil),
        }
    end
    local internal = spaceAt("/")
    statuses.internal = {
        key = "internal",
        role = primaryMedia.key == "internal" and "data" or "runtime",
        path = storage.STATE_PATH,
        free = internal.free,
        capacity = internal.capacity,
        selectedPrimary = primaryMedia.key == "internal",
        stateBytes = pathSize(storage.STATE_PATH),
        backupBytes = pathSize(storage.STATE_PATH .. ".bak"),
        recoveryBytes = pathSize(storage.RECOVERY_PATH),
    }
    return statuses
end

function storage.migrateInternal(config, state)
    local primaryPath, primaryMedia = primaryDestination(config)
    if primaryMedia.key == "internal" then
        return false, "Assign a DATA disk before migrating"
    end
    local wrote, writeError = writeAtomic(primaryPath, state)
    if not wrote then
        return false, "DATA disk verification failed: " .. tostring(writeError)
    end
    local verified = readState(primaryPath)
    if not verified or tonumber(verified.saveCounter) ~= tonumber(state.saveCounter) then
        return false, "DATA disk did not verify after migration"
    end

    local initialInternalBytes = pathSize(storage.STATE_PATH)
        + pathSize(storage.STATE_PATH .. ".bak")
        + pathSize(storage.RECOVERY_PATH)
        + pathSize(storage.RECOVERY_PATH .. ".bak")
    -- The verified DATA disk and current internal state are now two complete
    -- copies. Remove the redundant internal .bak first so a computer which was
    -- already full has room to build its smaller recovery copy.
    if fs.exists(storage.STATE_PATH .. ".bak") then
        fs.delete(storage.STATE_PATH .. ".bak")
    end
    local compact = recoveryCopy(state)
    local recoveryOk, recoveryError = writeAtomic(storage.RECOVERY_PATH, compact)
    if not recoveryOk and fs.exists(storage.RECOVERY_PATH) then
        -- The external DATA copy and full internal state are still valid, so an
        -- obsolete compact recovery can also be discarded before one retry.
        fs.delete(storage.RECOVERY_PATH)
        recoveryOk, recoveryError = writeAtomic(storage.RECOVERY_PATH, compact)
    end
    if not recoveryOk then
        return false, "Could not create compact internal recovery copy: " .. tostring(recoveryError)
    end

    if fs.exists(storage.STATE_PATH) then
        fs.delete(storage.STATE_PATH)
    end
    if fs.exists(storage.RECOVERY_PATH .. ".bak") then
        fs.delete(storage.RECOVERY_PATH .. ".bak")
    end
    local finalInternalBytes = pathSize(storage.RECOVERY_PATH)
    local freed = math.max(0, initialInternalBytes - finalInternalBytes)
    return true, {
        path = primaryPath,
        disk = primaryMedia.key,
        freed = freed,
    }
end

function storage.labelBlankFloppies()
    local labeled = {}
    for _, name in ipairs(common.findPeripheralNames("drive")) do
        local drive = peripheral.wrap(name)
        local diskId = safeCall(drive, "getDiskID")
        local label = safeCall(drive, "getDiskLabel")
        if diskId and (label == nil or label == "") then
            local setOk = pcall(drive.setDiskLabel, storage.ROLE_LABELS.backup)
            if setOk then
                labeled[#labeled + 1] = name
            end
        end
    end
    return labeled
end

function storage.bestUpdateMount(config, requiredBytes)
    local candidates = storage.roleMounts(config, "update")
    if #candidates == 0 then
        candidates = storage.media(config)
    end
    table.sort(candidates, function(left, right)
        local leftFree = left.free == "unlimited" and math.huge or tonumber(left.free) or -1
        local rightFree = right.free == "unlimited" and math.huge or tonumber(right.free) or -1
        return leftFree > rightFree
    end)
    for _, entry in ipairs(candidates) do
        if entry.writable and enoughSpace(entry.free, tonumber(requiredBytes) or 0) then
            return entry.mount, entry
        end
    end
end

return storage
