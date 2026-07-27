local function combine(...)
    local output = table.concat({ ... }, "/")
    output = output:gsub("//+", "/")
    if output ~= "/" then
        output = output:gsub("/$", "")
    end
    return output
end

local function getDir(path)
    if path == "/" then
        return ""
    end
    local directory = tostring(path):match("^(.*)/[^/]+$") or ""
    return directory == "" and "/" or directory
end

local files = {
    ["/hacker_net/config.db"] = "CONFIG",
    ["/hacker_net/data/state.db"] = "STATE",
    ["/hacker_net/data/state.db.bak"] = "OLDER_STATE",
    ["/hacker_net/host.lua"] = "OLD_HOST",
    ["/hacker_net/client.lua"] = "OLD_CLIENT_SHOULD_BE_REMOVED",
    ["/hacker_net/community.lua"] = "OLD_COMMUNITY_SHOULD_BE_REMOVED",
    ["/hacker_net/version.lua"] = "OLD_VERSION",
    ["/hacker_net/startup.lua"] = "OLD_STARTUP",
}
local directories = {
    ["/"] = true,
    ["/hacker_net"] = true,
    ["/hacker_net/data"] = true,
}
local writes = {}
local downloads = {}

local function ensureDirectory(path)
    local current = path
    while current ~= "" and current ~= "/" do
        directories[current] = true
        current = getDir(current)
    end
    directories["/"] = true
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
    isReadOnly = function()
        return false
    end,
    makeDir = function(path)
        ensureDirectory(path)
    end,
    getSize = function(path)
        return #(files[path] or "")
    end,
    getFreeSpace = function()
        return 0
    end,
    getCapacity = function()
        return 1000000
    end,
    open = function(path, mode)
        if mode == "r" then
            local contents = files[path]
            if contents == nil then
                return nil, "missing"
            end
            return {
                readAll = function()
                    return contents
                end,
                close = function() end,
            }
        elseif mode ~= "w" then
            return nil, "unsupported mode"
        end
        -- Force the installer through its direct, in-memory low-space rollback
        -- path. Destination files remain writable after their old copy is
        -- released.
        if path == "/hacker_net/.update-next" then
            return nil, "simulated full temporary space"
        end
        local buffer = ""
        return {
            write = function(value)
                buffer = buffer .. tostring(value)
            end,
            flush = function() end,
            close = function()
                ensureDirectory(getDir(path))
                files[path] = buffer
                writes[#writes + 1] = path
            end,
        }
    end,
    delete = function(path)
        files[path] = nil
        if directories[path] then
            local prefix = path:gsub("/+$", "") .. "/"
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
            error("missing move source " .. tostring(source))
        end
        ensureDirectory(getDir(destination))
        files[destination] = files[source]
        files[source] = nil
    end,
    copy = function(source, destination)
        if files[source] == nil then
            error("missing copy source " .. tostring(source))
        end
        ensureDirectory(getDir(destination))
        files[destination] = files[source]
    end,
}

textutils = {
    unserialize = function(value)
        if value == "CONFIG" then
            return {
                role = "host",
            }
        elseif value == "STATE" or value == "OLDER_STATE" then
            return {
                schema = 3,
                accounts = {},
            }
        end
    end,
}

peripheral = {
    getNames = function()
        return {}
    end,
}

http = {
    get = function(url)
        local repositoryPath = tostring(url):match("/main/(.-)%?t=")
        downloads[#downloads + 1] = repositoryPath
        local body = "NEW:" .. tostring(repositoryPath)
        return {
            readAll = function()
                return body
            end,
            close = function() end,
        }
    end,
}

colors = {
    red = 1,
    white = 2,
    cyan = 4,
    lime = 8,
    black = 16,
}
term = {
    setBackgroundColor = function() end,
    setTextColor = function() end,
    clear = function() end,
    setCursorPos = function() end,
}
shell = {
    run = function()
        error("update with an existing config must not rerun setup")
    end,
}

local installer = assert(loadfile("install.lua"))
installer("--update")

assert(files["/hacker_net/data/state.db"] == "STATE", "primary player state changed")
assert(files["/hacker_net/data/state.db.bak"] == nil, "verified redundant state backup was not reclaimed")
assert(files["/hacker_net/config.db"] == "CONFIG", "configuration changed")
assert(files["/hacker_net/client.lua"] == nil, "host retained the client runtime")
assert(files["/hacker_net/community.lua"] == nil, "host retained the Community Terminal runtime")
assert(files["/hacker_net/host.lua"] == "NEW:hacker_net/host.lua", "host runtime was not replaced")
assert(
    files["/hacker_net/game/progression.lua"] == "NEW:hacker_net/game/progression.lua",
    "host progression module was not installed"
)
assert(files["/hacker_net/version.lua"] == "NEW:hacker_net/version.lua", "version marker was not installed")
assert(files["/startup/hacker_net.lua"] == files["/hacker_net/startup.lua"], "startup entry was not refreshed")

for _, repositoryPath in ipairs(downloads) do
    assert(repositoryPath ~= "hacker_net/client.lua", "host downloaded the client runtime")
    assert(repositoryPath ~= "hacker_net/community.lua", "host downloaded the Community Terminal runtime")
end
assert(writes[#writes] == "/hacker_net/version.lua", "version marker was not written last")

print("installer_low_space_spec.lua: all tests passed")
