-- Hacker Net installer/updater for CC:Tweaked.
--
-- Install a host:
-- wget run https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua host
--
-- Install a client (the safe default):
-- wget run https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua
--
-- Install a shared Community Terminal:
-- wget run https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua community

local arguments = { ... }
local selfTestMode = arguments[1] == "--self-test"
local requestedRole = arguments[1]
local updateMode = arguments[2] == "--update" or arguments[1] == "--update"
local existingConfig

if selfTestMode then
    requestedRole = nil
end
if requestedRole == "--update" then
    requestedRole = nil
end
if requestedRole
    and requestedRole ~= "host"
    and requestedRole ~= "client"
    and requestedRole ~= "community" then
    error("Role must be 'host', 'client', or 'community'.", 0)
end

local ROOT = "/hacker_net"
local BASE_URL = "https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/"
local STAGING
local ROLLBACK
local MANIFEST = {
    "hacker_net/lib/common.lua",
    "hacker_net/lib/display.lua",
    "hacker_net/lib/security.lua",
    "hacker_net/lib/storage.lua",
    "hacker_net/lib/updater.lua",
    "hacker_net/game/economy.lua",
    "hacker_net/game/progression.lua",
    "hacker_net/configure.lua",
    "hacker_net/startup.lua",
    "hacker_net/host.lua",
    "hacker_net/client.lua",
    "hacker_net/community.lua",
    -- Keep the on-disk version marker old until every runtime file has been
    -- replaced. An interrupted low-space update will therefore offer Retry
    -- instead of reporting a partial installation as current.
    "hacker_net/version.lua",
}

local function filesForRole(role)
    local output = {}
    for _, repositoryPath in ipairs(MANIFEST) do
        local roleFile = repositoryPath == "hacker_net/host.lua" and "host"
            or repositoryPath == "hacker_net/client.lua" and "client"
            or repositoryPath == "hacker_net/community.lua" and "community"
            or nil
        local hostOnly = repositoryPath == "hacker_net/game/economy.lua"
            or repositoryPath == "hacker_net/game/progression.lua"
        if (not roleFile or roleFile == role)
            and (not hostOnly or role == "host") then
            output[#output + 1] = repositoryPath
        end
    end
    return output
end

local function fail(message)
    term.setTextColor(colors.red)
    print("Install failed: " .. tostring(message))
    term.setTextColor(colors.white)
    error(tostring(message), 0)
end

local function relativePath(repositoryPath)
    -- string.gsub returns both the updated string and a replacement count.
    -- Store the string first so fs.combine only receives one path value.
    local path = repositoryPath:gsub("^hacker_net/", "")
    return path
end

local function destinationPath(repositoryPath)
    return fs.combine(ROOT, relativePath(repositoryPath))
end

local function stagedPath(repositoryPath)
    return fs.combine(STAGING, relativePath(repositoryPath))
end

local function rollbackPath(repositoryPath)
    return fs.combine(ROLLBACK, relativePath(repositoryPath))
end

local function validateInstallerPaths()
    local repositoryPath = "hacker_net/lib/common.lua"
    local combined, combineError
    local ok

    ok, combined = pcall(destinationPath, repositoryPath)
    if not ok then
        combineError = combined
    end

    if relativePath(repositoryPath) ~= "lib/common.lua"
        or not ok
        or type(combined) ~= "string" then
        error("Installer path self-test failed: " .. tostring(combineError or combined), 0)
    end
end

local function validateInstallerManifest()
    local seen = {}
    for _, repositoryPath in ipairs(MANIFEST) do
        if seen[repositoryPath] then
            error("Installer manifest contains duplicate " .. repositoryPath, 0)
        end
        seen[repositoryPath] = true
    end
    for _, required in ipairs({
        "hacker_net/game/progression.lua",
        "hacker_net/community.lua",
        "hacker_net/version.lua",
    }) do
        if not seen[required] then
            error("Installer manifest is missing " .. required, 0)
        end
    end
    if MANIFEST[#MANIFEST] ~= "hacker_net/version.lua" then
        error("Installer must replace the version marker last", 0)
    end
    for _, role in ipairs({ "host", "client", "community" }) do
        local files = filesForRole(role)
        if files[#files] ~= "hacker_net/version.lua" then
            error("The " .. role .. " installer must replace the version marker last", 0)
        end
        local expected = "hacker_net/" .. role .. ".lua"
        local roleFound = false
        for _, repositoryPath in ipairs(files) do
            if repositoryPath == expected then
                roleFound = true
            elseif repositoryPath == "hacker_net/host.lua"
                or repositoryPath == "hacker_net/client.lua"
                or repositoryPath == "hacker_net/community.lua" then
                error("The " .. role .. " installer includes another role's runtime", 0)
            end
        end
        if not roleFound then
            error("The " .. role .. " installer is missing " .. expected, 0)
        end
    end
end

validateInstallerPaths()
validateInstallerManifest()

if selfTestMode then
    return
end

local function ensureParent(path)
    local directory = fs.getDir(path)
    if directory ~= "" and not fs.exists(directory) then
        fs.makeDir(directory)
    end
end

local function download(url)
    if not http then
        return nil, "The HTTP API is disabled"
    end
    local response, err = http.get(url, nil, true)
    if not response then
        return nil, err or "HTTP request failed"
    end
    local body = response.readAll()
    response.close()
    if not body or body == "" then
        return nil, "Downloaded file was empty"
    end
    return body
end

local function writeFile(path, contents)
    ensureParent(path)
    local handle = fs.open(path, "w")
    if not handle then
        return false, "Could not open " .. path
    end
    local wrote, writeError = pcall(function()
        handle.write(contents)
        if type(handle.flush) == "function" then
            handle.flush()
        end
        handle.close()
    end)
    if not wrote then
        pcall(handle.close)
        return false, tostring(writeError)
    end
    return true
end

local function readFile(path)
    local handle, openError = fs.open(path, "r")
    if not handle then
        return nil, tostring(openError or ("Could not open " .. path))
    end
    local ok, contents = pcall(handle.readAll)
    pcall(handle.close)
    if not ok then
        return nil, tostring(contents)
    end
    return contents
end

local function validStateFile(path)
    if not fs.exists(path) or fs.isDir(path) then
        return false
    end
    local contents = readFile(path)
    if not contents then
        return false
    end
    local ok, value = pcall(textutils.unserialize, contents)
    return ok
        and type(value) == "table"
        and type(value.accounts) == "table"
        and tonumber(value.schema) ~= nil
end

if fs.exists(ROOT .. "/config.db") then
    local handle = fs.open(ROOT .. "/config.db", "r")
    if handle then
        existingConfig = textutils.unserialize(handle.readAll())
        handle.close()
    end
end

-- Updates always preserve the installed role. Fresh installs are clients unless
-- the owner deliberately types the private "host" argument.
if type(existingConfig) == "table"
    and (existingConfig.role == "host"
        or existingConfig.role == "client"
        or existingConfig.role == "community") then
    requestedRole = existingConfig.role
elseif requestedRole == nil then
    requestedRole = "client"
end

local FILES = filesForRole(requestedRole)
local activeFiles = {}
for _, repositoryPath in ipairs(FILES) do
    activeFiles[repositoryPath] = true
end
-- A host never executes the player or kiosk runtime, and those computers never
-- execute the large host/economy modules. Removing stale role-only files keeps
-- updates from wasting the computer's limited internal storage.
for _, repositoryPath in ipairs(MANIFEST) do
    if not activeFiles[repositoryPath] then
        local destination = destinationPath(repositoryPath)
        if fs.exists(destination) and not fs.isDir(destination) then
            fs.delete(destination)
        end
    end
end

local function mountedMedia()
    local output = {}
    local assignments = type(existingConfig) == "table"
        and type(existingConfig.storageAssignments) == "table"
        and existingConfig.storageAssignments or {}
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "drive" then
            local drive = peripheral.wrap(name)
            local mountOk, mount = pcall(drive.getMountPath)
            if mountOk and mount and not fs.isReadOnly(mount) then
                local idOk, diskId = pcall(drive.getDiskID)
                diskId = idOk and diskId or nil
                local labelOk, label = pcall(drive.getDiskLabel)
                label = labelOk and label or nil
                local key = diskId ~= nil and ("disk:" .. tostring(diskId))
                    or ("drive:" .. tostring(name))
                local assignment = assignments[key]
                    or (diskId ~= nil and assignments[tostring(diskId)] or nil)
                local role = type(assignment) == "table" and assignment.role
                    or label == "HN_UPDATE" and "update"
                    or label == "HN_DATA" and "data"
                    or label == "HN_BACKUP" and "backup"
                    or label == "HACKER_NET_BACKUP" and "backup"
                    or "unassigned"
                local freeOk, free = pcall(fs.getFreeSpace, mount)
                output[#output + 1] = {
                    name = name,
                    mount = mount,
                    free = freeOk and free or 0,
                    role = role,
                }
            end
        end
    end
    table.sort(output, function(left, right)
        if (left.role == "update") ~= (right.role == "update") then
            return left.role == "update"
        end
        local leftFree = left.free == "unlimited" and math.huge or tonumber(left.free) or 0
        local rightFree = right.free == "unlimited" and math.huge or tonumber(right.free) or 0
        return leftFree > rightFree
    end)
    return output
end

local currentRuntimeBytes = 0
for _, repositoryPath in ipairs(FILES) do
    local destination = destinationPath(repositoryPath)
    if fs.exists(destination) and not fs.isDir(destination) then
        currentRuntimeBytes = currentRuntimeBytes + fs.getSize(destination)
    end
end
local requiredScratchBytes = math.max(
    524288,
    currentRuntimeBytes * 2 + 262144
)
local scratchMedia
for _, media in ipairs(mountedMedia()) do
    if media.free == "unlimited"
        or (tonumber(media.free) and tonumber(media.free) >= requiredScratchBytes) then
        scratchMedia = media
        break
    end
end
local scratchRoot = scratchMedia and fs.combine(scratchMedia.mount, "hacker_net_update") or ROOT
STAGING = fs.combine(scratchRoot, ".install")
ROLLBACK = fs.combine(scratchRoot, ".rollback")

local internalFree = fs.getFreeSpace(fs.exists(ROOT) and ROOT or "/")
if updateMode
    and not scratchMedia
    and internalFree ~= "unlimited"
    and tonumber(internalFree) < requiredScratchBytes then
    -- Interrupted installers may leave scratch files behind. They are never
    -- configuration or player data.
    for _, path in ipairs({
        ROOT .. "/.install",
        ROOT .. "/.rollback",
        ROOT .. "/.update-next",
        ROOT .. "/.update-previous",
    }) do
        if fs.exists(path) then
            fs.delete(path)
        end
    end
    -- A verified primary state is the authoritative copy. On a computer which
    -- is already full, its older atomic .bak may be removed once to make room
    -- for the runtime update. v0.6 can then move live data to assigned media.
    if validStateFile(ROOT .. "/data/state.db")
        and fs.exists(ROOT .. "/data/state.db.bak") then
        fs.delete(ROOT .. "/data/state.db.bak")
    end
    if validStateFile(ROOT .. "/data/recovery.db")
        and fs.exists(ROOT .. "/data/recovery.db.bak") then
        fs.delete(ROOT .. "/data/recovery.db.bak")
    end
    internalFree = fs.getFreeSpace(fs.exists(ROOT) and ROOT or "/")
end
local streamingUpdate = not scratchMedia
    and internalFree ~= "unlimited"
    and tonumber(internalFree) < requiredScratchBytes

term.setBackgroundColor(colors.black)
term.setTextColor(colors.cyan)
term.clear()
term.setCursorPos(1, 1)
print("========================================")
print("          HACKER NET INSTALLER")
print("========================================")
term.setTextColor(colors.white)
print(updateMode and "Updating runtime files..." or "Installing runtime files...")
if scratchMedia then
    print("Using " .. tostring(scratchMedia.name) .. " for update staging.")
elseif streamingUpdate then
    print("Low-space update mode enabled.")
end

if streamingUpdate then
    if fs.exists(STAGING) then
        fs.delete(STAGING)
    end
    if fs.exists(ROLLBACK) then
        fs.delete(ROLLBACK)
    end
    local temporary = ROOT .. "/.update-next"
    local previous = ROOT .. "/.update-previous"
    local cacheKey = tostring(os.epoch and os.epoch("utc") or os.clock())
    for index, repositoryPath in ipairs(FILES) do
        local url = BASE_URL .. repositoryPath .. "?t=" .. cacheKey
        print(("[%d/%d] %s"):format(index, #FILES, relativePath(repositoryPath)))
        local contents, downloadError = download(url)
        if not contents then
            fail(repositoryPath .. ": " .. tostring(downloadError))
        end
        if fs.exists(temporary) then
            fs.delete(temporary)
        end
        local wrote, writeError = writeFile(temporary, contents)
        local destination = destinationPath(repositoryPath)
        ensureParent(destination)
        if wrote then
            if fs.exists(previous) then
                fs.delete(previous)
            end
            local replaced, replaceError = pcall(function()
                if fs.exists(destination) then
                    fs.move(destination, previous)
                end
                fs.move(temporary, destination)
            end)
            if not replaced then
                if not fs.exists(destination) and fs.exists(previous) then
                    pcall(fs.move, previous, destination)
                end
                if fs.exists(temporary) then
                    fs.delete(temporary)
                end
                fail("Could not replace " .. repositoryPath .. ": " .. tostring(replaceError))
            end
            if fs.exists(previous) then
                fs.delete(previous)
            end
        else
            if fs.exists(temporary) then
                fs.delete(temporary)
            end
            -- Last-resort low-space swap. Keep the old file in memory, remove
            -- it to release its bytes, write the replacement, and restore the
            -- old contents immediately if the write fails. The version marker
            -- remains last, so a power loss still advertises an incomplete
            -- update on the next manual installer run.
            local previousContents
            if fs.exists(destination) then
                previousContents = readFile(destination)
                if not previousContents then
                    fail("Could not read old " .. repositoryPath .. " for low-space rollback")
                end
                fs.delete(destination)
            end
            local directOk, directError = writeFile(destination, contents)
            if not directOk then
                if fs.exists(destination) then
                    fs.delete(destination)
                end
                if previousContents then
                    local restored, restoreError = writeFile(destination, previousContents)
                    if not restored then
                        fail(
                            "Could not replace or restore " .. repositoryPath
                                .. ": " .. tostring(restoreError)
                        )
                    end
                end
                fail(
                    tostring(directError or writeError)
                        .. " (attach higher-capacity writable media or free "
                        .. tostring(#contents) .. " bytes)"
                )
            end
        end
    end
else
if fs.exists(STAGING) then
    fs.delete(STAGING)
end
if fs.exists(ROLLBACK) then
    fs.delete(ROLLBACK)
end
fs.makeDir(STAGING)

local cacheKey = tostring(os.epoch and os.epoch("utc") or os.clock())
for index, repositoryPath in ipairs(FILES) do
    local url = BASE_URL .. repositoryPath .. "?t=" .. cacheKey
    print(("[%d/%d] %s"):format(index, #FILES, relativePath(repositoryPath)))
    local contents, err = download(url)
    if not contents then
        fs.delete(STAGING)
        fail(repositoryPath .. ": " .. tostring(err))
    end
    local ok, writeError = writeFile(stagedPath(repositoryPath), contents)
    if not ok then
        fs.delete(STAGING)
        fail(writeError)
    end
end

fs.makeDir(ROLLBACK)
for _, repositoryPath in ipairs(FILES) do
    local destination = destinationPath(repositoryPath)
    if fs.exists(destination) then
        ensureParent(rollbackPath(repositoryPath))
        fs.copy(destination, rollbackPath(repositoryPath))
    end
end

local replaced, replaceError = pcall(function()
    for _, repositoryPath in ipairs(FILES) do
        local destination = destinationPath(repositoryPath)
        ensureParent(destination)
        if fs.exists(destination) then
            fs.delete(destination)
        end
        fs.move(stagedPath(repositoryPath), destination)
    end
end)

if not replaced then
    for _, repositoryPath in ipairs(FILES) do
        local backup = rollbackPath(repositoryPath)
        local destination = destinationPath(repositoryPath)
        if fs.exists(backup) then
            if fs.exists(destination) then
                fs.delete(destination)
            end
            ensureParent(destination)
            fs.copy(backup, destination)
        end
    end
    if fs.exists(STAGING) then
        fs.delete(STAGING)
    end
    if fs.exists(ROLLBACK) then
        fs.delete(ROLLBACK)
    end
    fail("Could not replace runtime files: " .. tostring(replaceError))
end

if fs.exists(STAGING) then
    fs.delete(STAGING)
end
if fs.exists(ROLLBACK) then
    fs.delete(ROLLBACK)
end
end

if not fs.exists("/startup") then
    fs.makeDir("/startup")
end
local startupPath = "/startup/hacker_net.lua"
if fs.exists(startupPath) then
    fs.delete(startupPath)
end
fs.copy(ROOT .. "/startup.lua", startupPath)

local configExists = fs.exists(ROOT .. "/config.db")
if not updateMode or not configExists then
    local configured = shell.run(ROOT .. "/configure.lua", requestedRole)
    if not configured then
        fail("Configuration did not complete")
    end
end

term.setTextColor(colors.lime)
print("")
print(updateMode and "Hacker Net updated." or "Hacker Net installed.")
term.setTextColor(colors.white)
print("Run " .. ROOT .. "/startup.lua or reboot.")
