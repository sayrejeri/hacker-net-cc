local common = {}

common.ROOT = "/hacker_net"
common.CONFIG_PATH = common.ROOT .. "/config.db"
common.VERSION_URL = "https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/version.txt"
common.INSTALLER_URL = "https://raw.githubusercontent.com/sayrejeri/hacker-net-cc/main/install.lua"
common.PROTOCOL = "hacker_net:v3"
common.APP = "HACKER_NET"
common.DEFAULT_HOSTNAME = "htp"
common.LEGACY_DEFAULT_HOSTNAME = "hacker-net"
common.NETWORK_LABEL = "HTP NETWORK"
common.MAX_VALUE = 9000000000000000

local requestCounter = 0

function common.randomToken(length)
    length = tonumber(length) or 24
    local seed = table.concat({
        tostring(os.getComputerID()),
        tostring(common.now()),
        tostring(os.clock()),
        tostring(math.random()),
    }, ":")
    local output = {}
    for index = 1, length do
        local byte = seed:byte(((index * 7) % #seed) + 1) or index
        output[index] = ("%x"):format((byte + index * 13 + math.random(0, 15)) % 16)
    end
    return table.concat(output)
end

function common.now()
    if os.epoch then
        return os.epoch("utc")
    end
    return math.floor(os.clock() * 1000)
end

function common.clamp(value, minimum, maximum)
    value = tonumber(value) or minimum
    if value < minimum then
        return minimum
    elseif value > maximum then
        return maximum
    end
    return value
end

function common.buttonTextRow(y1, y2)
    return math.ceil((tonumber(y1) + tonumber(y2)) / 2)
end

function common.terminalUsesGameScreen(monitorCount, mirrorConfigured, useTerminal)
    if (tonumber(monitorCount) or 0) <= 0 then
        return true
    end
    return mirrorConfigured == true and useTerminal == true
end

function common.round(value)
    return math.floor((tonumber(value) or 0) + 0.5)
end

function common.sanitizeName(value, fallback)
    value = tostring(value or "")
    value = value:gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    value = value:gsub("[^%w _%-]", "")
    if value == "" then
        value = fallback or "Operator"
    end
    return value:sub(1, 20)
end

function common.deepCopy(value, seen)
    if type(value) ~= "table" then
        return value
    end
    seen = seen or {}
    if seen[value] then
        return seen[value]
    end
    local output = {}
    seen[value] = output
    for key, child in pairs(value) do
        output[common.deepCopy(key, seen)] = common.deepCopy(child, seen)
    end
    return output
end

function common.formatNumber(value)
    value = tonumber(value) or 0
    local negative = value < 0
    value = math.abs(value)
    local suffixes = {
        { 1e15, "Q" },
        { 1e12, "T" },
        { 1e9, "B" },
        { 1e6, "M" },
        { 1e3, "K" },
    }
    for _, entry in ipairs(suffixes) do
        if value >= entry[1] then
            local amount = value / entry[1]
            local text
            if amount >= 100 then
                text = string.format("%.0f", amount)
            elseif amount >= 10 then
                text = string.format("%.1f", amount)
            else
                text = string.format("%.2f", amount)
            end
            text = text:gsub("%.?0+$", "")
            return (negative and "-" or "") .. text .. entry[2]
        end
    end
    return (negative and "-" or "") .. tostring(math.floor(value + 0.00001))
end

function common.formatDuration(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local days = math.floor(seconds / 86400)
    local hours = math.floor((seconds % 86400) / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    local remaining = seconds % 60
    if days > 0 then
        return ("%dd %02dh"):format(days, hours)
    elseif hours > 0 then
        return ("%dh %02dm"):format(hours, minutes)
    elseif minutes > 0 then
        return ("%dm %02ds"):format(minutes, remaining)
    end
    return tostring(remaining) .. "s"
end

function common.normalizeHostname(value)
    local hostname = tostring(value or ""):lower()
    hostname = hostname:gsub("[%c%s]+", "-"):gsub("[^%w_%-]", "")
    hostname = hostname:gsub("^%-+", ""):gsub("%-+$", "")
    if hostname == "" or hostname == common.LEGACY_DEFAULT_HOSTNAME then
        return common.DEFAULT_HOSTNAME, true
    end
    return hostname, false
end

function common.findPeripheralNames(peripheralType)
    local output = {}
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == peripheralType then
            output[#output + 1] = name
        end
    end
    table.sort(output)
    return output
end

function common.openAllModems()
    local names = common.findPeripheralNames("modem")
    for _, name in ipairs(names) do
        if not rednet.isOpen(name) then
            rednet.open(name)
        end
    end
    return names
end

function common.packet(kind, payload, requestId, sessionToken)
    return {
        app = common.APP,
        protocolVersion = 3,
        kind = kind,
        payload = payload or {},
        requestId = requestId,
        sessionToken = sessionToken,
        sentAt = common.now(),
    }
end

function common.isPacket(message)
    return type(message) == "table"
        and message.app == common.APP
        and message.protocolVersion == 3
        and type(message.kind) == "string"
        and type(message.payload) == "table"
end

function common.nextRequestId()
    requestCounter = requestCounter + 1
    return table.concat({
        tostring(os.getComputerID()),
        tostring(common.now()),
        tostring(requestCounter),
    }, ":")
end

local function readSerialized(path)
    if not fs.exists(path) or fs.isDir(path) then
        return nil, "File not found"
    end
    local handle = fs.open(path, "r")
    if not handle then
        return nil, "Could not open " .. path
    end
    local contents = handle.readAll()
    handle.close()
    local value = textutils.unserialize(contents)
    if type(value) ~= "table" then
        return nil, "Invalid serialized table"
    end
    return value
end

function common.readTable(path)
    local ok, value, err = pcall(readSerialized, path)
    if not ok then
        return nil, tostring(value)
    end
    return value, err
end

function common.writeTableAtomic(path, value)
    local directory = fs.getDir(path)
    if directory ~= "" and not fs.exists(directory) then
        fs.makeDir(directory)
    end

    local temporary = path .. ".tmp"
    local backup = path .. ".bak"
    if fs.exists(temporary) then
        fs.delete(temporary)
    end

    local handle = fs.open(temporary, "w")
    if not handle then
        return false, "Could not open temporary save"
    end
    handle.write(textutils.serialize(value))
    handle.flush()
    handle.close()

    local ok, err = pcall(function()
        if fs.exists(backup) then
            fs.delete(backup)
        end
        if fs.exists(path) then
            fs.move(path, backup)
        end
        fs.move(temporary, path)
    end)

    if not ok then
        if fs.exists(temporary) then
            fs.delete(temporary)
        end
        if not fs.exists(path) and fs.exists(backup) then
            pcall(fs.move, backup, path)
        end
        return false, tostring(err)
    end
    return true
end

function common.loadConfig()
    local config, err = common.readTable(common.CONFIG_PATH)
    if not config then
        return nil, err
    end
    local hostname, migrated = common.normalizeHostname(config.hostname)
    config.hostname = hostname
    config.monitors = type(config.monitors) == "table" and config.monitors or {}
    config.monitorScale = type(config.monitorScale) == "table" and config.monitorScale or {}
    if migrated then
        local saved, saveError = common.writeTableAtomic(common.CONFIG_PATH, config)
        if not saved then
            config.hostnameMigrationError = tostring(saveError)
        end
    end
    return config
end

function common.saveConfig(config)
    return common.writeTableAtomic(common.CONFIG_PATH, config)
end

local function parseVersion(version)
    local values = {}
    for number in tostring(version or "0"):gmatch("%d+") do
        values[#values + 1] = tonumber(number)
    end
    return values
end

function common.compareVersions(left, right)
    local a, b = parseVersion(left), parseVersion(right)
    for index = 1, math.max(#a, #b) do
        local av, bv = a[index] or 0, b[index] or 0
        if av < bv then
            return -1
        elseif av > bv then
            return 1
        end
    end
    return 0
end

function common.centerText(target, y, text)
    local width = target.getSize()
    target.setCursorPos(math.max(1, math.floor((width - #text) / 2) + 1), y)
    target.write(text:sub(1, width))
end

return common
