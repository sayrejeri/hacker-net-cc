local realDofile = dofile
local realHttp = http
local realFs = fs
local realOsRun = os.run
local realShell = shell

local downloadedBody = "-- test installer"
local writtenBody
local writtenPath
local deletedPath
local runArguments
local updateMount

local common = {
    INSTALLER_URL = "https://example.invalid/install.lua",
    VERSION_URL = "https://example.invalid/version.txt",
    now = function()
        return 123
    end,
    loadConfig = function()
        return {}
    end,
}

dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    elseif path == "/hacker_net/lib/storage.lua" then
        return {
            bestUpdateMount = function()
                return updateMount
            end,
        }
    elseif path == "/hacker_net/version.lua" then
        return { version = "0.6.0" }
    end
    return realDofile(path)
end

http = {
    get = function()
        return {
            readAll = function()
                return downloadedBody
            end,
            close = function() end,
        }
    end,
}

fs = {
    combine = function(left, right)
        return left .. "/" .. right
    end,
    getDir = function(path)
        return path:match("^(.*)/[^/]+$") or ""
    end,
    makeDir = function() end,
    open = function(path, mode)
        if mode ~= "w" then
            return nil
        end
        writtenPath = path
        return {
            write = function(contents)
                writtenBody = contents
            end,
            close = function() end,
        }
    end,
    exists = function(path)
        return path == writtenPath
    end,
    delete = function(path)
        deletedPath = path
    end,
}

os.run = function(environment, path, role, updateFlag)
    runArguments = {
        environment = environment,
        path = path,
        role = role,
        updateFlag = updateFlag,
    }
    return true
end

-- Recreate the environment that caused the in-game failure: libraries loaded
-- through dofile cannot rely on the shell API being present.
shell = nil

local updater = realDofile("hacker_net/lib/updater.lua")
local ok, err = updater.install("client")

assert(ok, err or "updater should succeed without shell")
assert(writtenBody == downloadedBody, "downloaded installer was not written")
assert(type(runArguments.environment) == "table", "os.run environment was not provided")
assert(runArguments.path == "/hacker_net/.updater.lua", "wrong updater path")
assert(runArguments.role == "client", "role was not forwarded")
assert(runArguments.updateFlag == "--update", "update flag was not forwarded")
assert(deletedPath == "/hacker_net/.updater.lua", "temporary updater was not deleted")

writtenBody = nil
writtenPath = nil
deletedPath = nil
runArguments = nil
updateMount = "disk"
local externalOk, externalError = updater.install("client")
assert(externalOk, externalError or "updater should use external update storage")
assert(writtenPath == "disk/hacker_net_update/updater.lua", "updater did not use the selected UPDATE disk")
assert(runArguments.path == writtenPath, "external updater path was not executed")
assert(deletedPath == writtenPath, "external temporary updater was not deleted")

dofile = realDofile
http = realHttp
fs = realFs
os.run = realOsRun
shell = realShell

print("updater_spec.lua: all tests passed")
