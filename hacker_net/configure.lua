local common = dofile("/hacker_net/lib/common.lua")
local storage = dofile("/hacker_net/lib/storage.lua")

local arguments = { ... }
local existing = common.loadConfig() or {}
local role = arguments[1] or existing.role or "client"

local function ask(prompt, default)
    term.setTextColor(colors.cyan)
    write(prompt)
    term.setTextColor(colors.lightGray)
    if default ~= nil then
        write(" [" .. tostring(default) .. "]")
    end
    write(": ")
    term.setTextColor(colors.white)
    local value = read()
    if value == "" and default ~= nil then
        return tostring(default)
    end
    return value
end

local function yesNo(prompt, default)
    local marker = default and "Y/n" or "y/N"
    local value = ask(prompt .. " (" .. marker .. ")", "")
    if value == "" then
        return default
    end
    return value:lower():sub(1, 1) == "y"
end

local function choose(prompt, choices, default)
    print(prompt)
    for index, value in ipairs(choices) do
        print(("  %d) %s"):format(index, value))
    end
    while true do
        local answer = tonumber(ask("Choice", default or 1))
        if answer and choices[answer] then
            return choices[answer]
        end
        printError("Choose a number from the list.")
    end
end

local function configureMonitors(config, roles)
    config.monitors = {}
    config.monitorScale = config.monitorScale or {}
    local names = common.findPeripheralNames("monitor")
    if #names == 0 then
        print("No monitors detected. You can rerun configuration after attaching them.")
        return
    end

    print("")
    print("Detected " .. #names .. " monitor(s).")
    for index, name in ipairs(names) do
        local defaultRole = index == 1 and roles[1] or roles[math.min(2, #roles)]
        config.monitors[name] = choose("Role for " .. name .. ":", roles, 1)
        config.monitorScale[name] = tonumber(ask("Text scale for " .. name, config.monitorScale[name] or 0.5)) or 0.5
    end
end

term.setBackgroundColor(colors.black)
term.setTextColor(colors.cyan)
term.clear()
term.setCursorPos(1, 1)
print("========================================")
print("          HACKER NET CONFIG")
print("========================================")
term.setTextColor(colors.white)

if role ~= "host" and role ~= "client" then
    printError("Role must be host or client.")
    return false
end

local config = {
    role = role,
    hostname = common.sanitizeName(ask("Host network name", existing.hostname or common.DEFAULT_HOSTNAME), common.DEFAULT_HOSTNAME):lower():gsub(" ", "-"),
    monitors = {},
    monitorScale = existing.monitorScale or {},
}

if role == "host" then
    config.hostSecret = existing.hostSecret or common.randomToken(32)
    config.backupInterval = tonumber(ask("Backup floppy mirror interval in seconds", existing.backupInterval or 20)) or 20
    config.maxClicksPerSecond = tonumber(ask("Maximum clicks per second per client", existing.maxClicksPerSecond or 15)) or 15
    config.tickSeconds = 1
    config.requireBackupDisk = yesNo("Require a HACKER_NET_BACKUP floppy before starting", existing.requireBackupDisk or false)
    configureMonitors(config, { "host", "leaderboard", "status", "off" })

    if yesNo("Label every inserted blank floppy HACKER_NET_BACKUP now", true) then
        local labeled = storage.labelBlankFloppies()
        print("Labeled " .. #labeled .. " blank backup floppy/floppies.")
    end
    os.setComputerLabel("Hacker Net Host")
    print("")
    print("Host computer ID: #" .. os.getComputerID())
else
    config.playerName = common.sanitizeName(ask("Your in-game/display name", existing.playerName or "Operator"), "Operator")
    config.hostId = tonumber(existing.hostId)
    config.hostPinned = existing.hostPinned == true
    local mirrorDefault = existing.terminalMirrorConfigured == true and existing.useTerminal == true
    config.useTerminal = yesNo("Mirror game UI here when a monitor is active", mirrorDefault)
    config.terminalMirrorConfigured = true
    configureMonitors(config, { "main", "cores", "leaderboard", "stats", "status", "mirror", "off" })
    os.setComputerLabel("Hacker Net - " .. config.playerName)
end

local ok, err = common.saveConfig(config)
if not ok then
    printError("Could not save configuration: " .. tostring(err))
    return false
end

term.setTextColor(colors.lime)
print("")
print("Configuration saved.")
term.setTextColor(colors.white)
print("Reboot or run /hacker_net/startup.lua")
return true
