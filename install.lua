-- Hacker Net installer/updater for CC:Tweaked.
--
-- Install a host:
-- wget run https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua host
--
-- Install a client (the safe default):
-- wget run https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua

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
if requestedRole and requestedRole ~= "host" and requestedRole ~= "client" then
    error("Role must be 'host' or 'client'.", 0)
end

local ROOT = "/hacker_net"
local BASE_URL = "https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/"
local STAGING = ROOT .. "/.install"
local ROLLBACK = ROOT .. "/.rollback"
local FILES = {
    "hacker_net/version.lua",
    "hacker_net/lib/common.lua",
    "hacker_net/lib/display.lua",
    "hacker_net/lib/security.lua",
    "hacker_net/lib/storage.lua",
    "hacker_net/lib/updater.lua",
    "hacker_net/game/economy.lua",
    "hacker_net/configure.lua",
    "hacker_net/startup.lua",
    "hacker_net/host.lua",
    "hacker_net/client.lua",
}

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

validateInstallerPaths()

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
    handle.write(contents)
    handle.close()
    return true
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
if type(existingConfig) == "table" and (existingConfig.role == "host" or existingConfig.role == "client") then
    requestedRole = existingConfig.role
elseif requestedRole == nil then
    requestedRole = "client"
end

term.setBackgroundColor(colors.black)
term.setTextColor(colors.cyan)
term.clear()
term.setCursorPos(1, 1)
print("========================================")
print("          HACKER NET INSTALLER")
print("========================================")
term.setTextColor(colors.white)
print(updateMode and "Updating runtime files..." or "Installing runtime files...")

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
