local common = dofile("/hacker_net/lib/common.lua")
local display = dofile("/hacker_net/lib/display.lua")
local security = dofile("/hacker_net/lib/security.lua")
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

local function choiceIndex(choices, selected, fallback)
    for index, value in ipairs(choices) do
        if value == selected then
            return index
        end
    end
    return fallback or 1
end

local function chooseMonitor(prompt, names, defaultName)
    print(prompt)
    for index, name in ipairs(names) do
        print(("  %d) %s"):format(index, display.monitorLabel(name)))
    end
    local defaultIndex = choiceIndex(names, defaultName, 1)
    while true do
        local answer = tonumber(ask("Choice", defaultIndex))
        if answer and names[answer] then
            return names[answer]
        end
        printError("Choose a monitor number from the list.")
    end
end

local function configureScale(config, name, previousScales, migrateToAuto)
    local previous = display.normalizeScale(previousScales[name])
    local automaticDefault = migrateToAuto or previous == "auto"
    if yesNo("Automatically size the UI on " .. name, automaticDefault) then
        config.monitorScale[name] = "auto"
        return
    end
    local default = type(previous) == "number" and previous or 0.5
    config.monitorScale[name] = display.normalizeScale(ask("Manual text scale for " .. name .. " (0.5-5)", default))
end

local function configureMonitors(config, primaryRole, extraRoles, defaultExtraRole)
    local previousRoles = type(config.monitors) == "table" and common.deepCopy(config.monitors) or {}
    local previousScales = type(config.monitorScale) == "table" and common.deepCopy(config.monitorScale) or {}
    local migrateToAuto = (tonumber(config.displayConfigVersion) or 0) < 3
    config.monitors = previousRoles
    config.monitorScale = previousScales
    local names = display.sortMonitorNames(common.findPeripheralNames("monitor"))
    if #names == 0 then
        print("No monitors detected. You can rerun configuration after attaching them.")
        return
    end

    print("")
    print("Detected " .. #names .. " monitor(s).")
    local preferred = migrateToAuto and nil or config.primaryMonitor
    if not preferred and not migrateToAuto then
        for _, name in ipairs(names) do
            if previousRoles[name] == primaryRole then
                preferred = name
                break
            end
        end
    end
    local automaticPrimary = display.choosePrimary(names, preferred)
    local primary
    if #names == 1 then
        primary = names[1]
        print(display.monitorLabel(primary) .. " automatically assigned as " .. primaryRole .. ".")
    else
        primary = chooseMonitor(
            "Choose the main interactive monitor (a touching monitor is selected automatically):",
            names,
            automaticPrimary
        )
    end

    config.primaryMonitor = primary
    for _, name in ipairs(names) do
        if name == primary then
            config.monitors[name] = primaryRole
        else
            local previousRole = previousRoles[name]
            if previousRole == primaryRole then
                previousRole = nil
            end
            local defaultRole = previousRole or defaultExtraRole
            config.monitors[name] = choose(
                "Role for " .. display.monitorLabel(name) .. ":",
                extraRoles,
                choiceIndex(extraRoles, defaultRole, 1)
            )
        end
        configureScale(config, name, previousScales, migrateToAuto)
    end
    config.displayConfigVersion = 3
end

term.setBackgroundColor(colors.black)
term.setTextColor(colors.cyan)
term.clear()
term.setCursorPos(1, 1)
print("========================================")
print("          HTP NETWORK CONFIG")
print("========================================")
term.setTextColor(colors.white)

if role ~= "host" and role ~= "client" and role ~= "community" then
    printError("Role must be host, client, or community.")
    return false
end

local config = common.deepCopy(existing)
config.role = role
config.hostname = common.normalizeHostname(existing.hostname)
config.monitors = type(existing.monitors) == "table" and common.deepCopy(existing.monitors) or {}
config.monitorScale = type(existing.monitorScale) == "table" and common.deepCopy(existing.monitorScale) or {}

if role == "host" then
    print("Network: " .. common.NETWORK_LABEL .. " (" .. config.hostname .. ")")
    config.hostSecret = existing.hostSecret or common.randomToken(32)
    config.requireJoinApproval = yesNo(
        "Require host approval or a one-use invite for new players",
        existing.requireJoinApproval ~= false
    )
    config.backupInterval = tonumber(ask("Backup floppy mirror interval in seconds", existing.backupInterval or 20)) or 20
    config.maxClicksPerSecond = nil
    config.tickSeconds = 1
    config.requireBackupDisk = yesNo("Require at least one assigned BACKUP disk before starting", existing.requireBackupDisk or false)
    config.storageAssignments = type(existing.storageAssignments) == "table"
        and common.deepCopy(existing.storageAssignments) or {}
    config.publicLeaderboardCategories = type(existing.publicLeaderboardCategories) == "table"
        and common.deepCopy(existing.publicLeaderboardCategories) or nil
    configureMonitors(config, "host", { "leaderboard", "status", "host", "off" }, "status")

    if yesNo("Assign every inserted blank floppy as a BACKUP now", true) then
        local labeled = storage.labelBlankFloppies()
        print("Labeled " .. #labeled .. " blank backup floppy/floppies.")
    end
    os.setComputerLabel("HTP Network Host")
    print("")
    print("Host computer ID: #" .. os.getComputerID())
elseif role == "client" then
    config.playerName = common.sanitizeName(ask("Your in-game/display name", existing.playerName or "Operator"), "Operator")
    local accessCode = security.normalizeCode(ask(
        "One-use JOIN/MOVE code (leave blank for host approval)",
        existing.accessCode or ""
    ))
    config.accessCode = accessCode ~= "" and accessCode or nil
    config.hostId = tonumber(existing.hostId)
    config.hostPinned = existing.hostPinned == true
    local defaultTerminalMode = existing.terminalMode
    if defaultTerminalMode ~= "companion"
        and defaultTerminalMode ~= "full"
        and defaultTerminalMode ~= "profile"
        and defaultTerminalMode ~= "network" then
        defaultTerminalMode = existing.useTerminal == true and "full" or "companion"
    end
    config.terminalMode = choose(
        "Computer screen mode while a monitor is active:",
        { "companion", "full", "profile", "network" },
        choiceIndex({ "companion", "full", "profile", "network" }, defaultTerminalMode, 1)
    )
    config.useTerminal = config.terminalMode == "full"
    config.terminalMirrorConfigured = true
    configureMonitors(
        config,
        "main",
        { "mirror", "cores", "leaderboard", "stats", "status", "off" },
        "status"
    )
    os.setComputerLabel("HTP - " .. config.playerName)
else
    config.terminalName = common.sanitizeName(
        ask("Community Terminal name", existing.terminalName or "Community Access"),
        "Community Access"
    )
    local accessCode = security.normalizeCode(ask(
        "One-use JOIN code for terminal approval (leave blank for host approval)",
        existing.accessCode or ""
    ))
    config.accessCode = accessCode ~= "" and accessCode or nil
    config.hostId = tonumber(existing.hostId)
    config.hostPinned = existing.hostPinned == true
    configureMonitors(
        config,
        "main",
        { "public", "leaderboard", "status", "mirror", "off" },
        "leaderboard"
    )
    os.setComputerLabel("HTP Community - " .. config.terminalName)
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
