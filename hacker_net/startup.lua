local common = dofile("/hacker_net/lib/common.lua")
local config = common.loadConfig()

if not config then
    shell.run("/hacker_net/configure.lua")
    config = common.loadConfig()
end

if not config or (config.role ~= "host"
    and config.role ~= "client"
    and config.role ~= "community") then
    printError("Hacker Net is not configured.")
    print("Run: /hacker_net/configure.lua")
    return
end

local program = "/hacker_net/" .. config.role .. ".lua"
if not fs.exists(program) then
    printError("Missing Hacker Net " .. config.role .. " program.")
    return
end

shell.run(program)
