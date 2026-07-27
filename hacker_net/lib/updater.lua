local common = dofile("/hacker_net/lib/common.lua")
local storage = dofile("/hacker_net/lib/storage.lua")
local version = dofile("/hacker_net/version.lua")

local updater = {}

local function download(url)
    if not http then
        return nil, "HTTP API is disabled"
    end
    local response, err = http.get(url, nil, true)
    if not response then
        return nil, err or "Download failed"
    end
    local body = response.readAll()
    response.close()
    if not body or body == "" then
        return nil, "Downloaded file was empty"
    end
    return body
end

function updater.check()
    local separator = common.VERSION_URL:find("?", 1, true) and "&" or "?"
    local body, err = download(common.VERSION_URL .. separator .. "t=" .. tostring(common.now()))
    if not body then
        return nil, err
    end
    local remote = body:match("([%d%.]+)")
    if not remote then
        return nil, "Remote version was invalid"
    end
    return {
        current = version.version,
        remote = remote,
        available = common.compareVersions(version.version, remote) < 0,
    }
end

function updater.install(role)
    local separator = common.INSTALLER_URL:find("?", 1, true) and "&" or "?"
    local body, err = download(common.INSTALLER_URL .. separator .. "t=" .. tostring(common.now()))
    if not body then
        return false, err
    end

    local config = common.loadConfig() or {}
    local mount = storage.bestUpdateMount(config, #body + 4096)
    local path = mount
        and fs.combine(mount, "hacker_net_update/updater.lua")
        or "/hacker_net/.updater.lua"
    local directory = fs.getDir(path)
    if directory ~= "" and not fs.exists(directory) then
        fs.makeDir(directory)
    end
    local handle = fs.open(path, "w")
    if not handle then
        return false, "Could not write updater"
    end
    handle.write(body)
    handle.close()

    -- APIs loaded with dofile do not inherit the shell API. Use os.run for the
    -- exact downloaded path so updates work from both the host and client UI.
    local ok = os.run({}, path, role, "--update")
    if fs.exists(path) then
        fs.delete(path)
    end
    if not ok then
        return false, "Installer reported a failure"
    end
    return true
end

return updater
