local common = dofile("/hacker_net/lib/common.lua")
local display = dofile("/hacker_net/lib/display.lua")
local economy = dofile("/hacker_net/game/economy.lua")
local storage = dofile("/hacker_net/lib/storage.lua")
local updater = dofile("/hacker_net/lib/updater.lua")
local version = dofile("/hacker_net/version.lua")

local config, configError = common.loadConfig()
if not config or config.role ~= "host" then
    printError("This computer is not configured as a Hacker Net host.")
    print(configError or "Run /hacker_net/configure.lua host")
    return
end

local modemNames = common.openAllModems()
if #modemNames == 0 then
    printError("Attach an Ender Modem or Wireless Modem before starting Hacker Net.")
    return
end

local function prepareMonitorConfig()
    local names = display.sortMonitorNames(common.findPeripheralNames("monitor"))
    local assignments, primary = display.resolveAssignments(config, names, "host", "status")
    local changed = false
    if (tonumber(config.displayConfigVersion) or 0) < 3 then
        config.primaryMonitor = display.choosePrimary(names, nil)
        assignments, primary = display.resolveAssignments(config, names, "host", "status")
        config.displayConfigVersion = 3
        for _, name in ipairs(names) do
            config.monitors[name] = assignments[name]
            config.monitorScale[name] = "auto"
        end
        changed = true
    end
    if not config.primaryMonitor and primary then
        config.primaryMonitor = primary
        changed = true
    end
    for _, name in ipairs(names) do
        if config.monitors[name] == nil then
            config.monitors[name] = assignments[name]
            changed = true
        end
        if config.monitorScale[name] == nil then
            config.monitorScale[name] = "auto"
            changed = true
        end
    end
    if changed then
        common.saveConfig(config)
    end
    return assignments, names
end

local initialAssignments, initialMonitorNames = prepareMonitorConfig()
local loadingMonitors = {}
for _, name in ipairs(initialMonitorNames) do
    local role = initialAssignments[name]
    if role ~= "off" and peripheral.getType(name) == "monitor" then
        local monitor = peripheral.wrap(name)
        display.applyMonitorScale(monitor, config.monitorScale[name] or "auto", role)
        loadingMonitors[#loadingMonitors + 1] = monitor
    end
end

local function showLoading(stage, percent)
    local targets = { term.current() }
    for _, monitor in ipairs(loadingMonitors) do
        targets[#targets + 1] = monitor
    end
    for _, target in ipairs(targets) do
        local previous = term.redirect(target)
        local width, height = target.getSize()
        target.setBackgroundColor(colors.black)
        target.setTextColor(colors.cyan)
        target.clear()
        target.setCursorPos(math.max(1, math.floor((width - 10) / 2)), math.max(1, math.floor(height / 2) - 2))
        target.write("HACKER NET")
        target.setTextColor(colors.lightGray)
        target.setCursorPos(2, math.floor(height / 2))
        target.write(("> " .. stage):sub(1, math.max(1, width - 2)))
        local barWidth = math.max(8, width - 6)
        local filled = math.floor(barWidth * percent / 100)
        target.setCursorPos(3, math.min(height, math.floor(height / 2) + 2))
        target.setTextColor(colors.lime)
        target.write(string.rep("#", filled))
        target.setTextColor(colors.gray)
        target.write(string.rep("-", barWidth - filled))
        term.redirect(previous)
    end
end

showLoading("VERIFYING BACKUP DRIVES", 20)

if config.requireBackupDisk and #storage.backupMounts() == 0 then
    printError("A backup floppy labeled " .. storage.BACKUP_LABEL .. " is required.")
    print("Insert one and restart, or change the host configuration.")
    return
end

showLoading("LOADING ACCOUNTS", 45)
local state, loadedFrom = storage.load()
if not state then
    state = {
        schema = 2,
        saveCounter = 0,
        nextAccountId = 1,
        accounts = {},
        paused = false,
        totalGenerated = 0,
        createdAt = common.now(),
    }
    loadedFrom = "new state"
end

state.schema = 2
state.nextAccountId = tonumber(state.nextAccountId) or 1
state.accounts = type(state.accounts) == "table" and state.accounts or {}
state.paused = state.paused == true
state.totalGenerated = tonumber(state.totalGenerated) or 0
for id, account in pairs(state.accounts) do
    if not tostring(account.id or ""):match("^HN%-%d%d%d%d%d%d$") then
        account.id = ("HN-%06d"):format(state.nextAccountId)
        state.nextAccountId = state.nextAccountId + 1
    else
        local numericId = tonumber(tostring(account.id):match("(%d+)$")) or 0
        state.nextAccountId = math.max(state.nextAccountId, numericId + 1)
    end
    account.computerId = tonumber(account.computerId) or tonumber(id)
    economy.normalizeAccount(account)
end

local hostname = config.hostname or common.DEFAULT_HOSTNAME
showLoading("OPENING SECURE NETWORK", 75)
pcall(rednet.unhost, common.PROTOCOL)
local hosted, hostError = pcall(rednet.host, common.PROTOCOL, hostname)
if not hosted then
    printError("Could not host '" .. hostname .. "': " .. tostring(hostError))
    return
end
showLoading("STARTING DATA CORES", 100)

local nativeTerm = term.current()
local activeClients = {}
local sessionTokens = {}
local pendingClicks = {}
local rateLimits = {}
local hitboxes = {}
local monitorRuntime = {}
local displayMonitors = {}
local startedAt = os.clock()
local sessionId = tostring(os.getComputerID()) .. ":" .. tostring(common.now())
local running = true
local rebootAfterExit = false
local statusMessage = "Loaded " .. loadedFrom
local lastSaveStatus = {
    primary = "not saved yet",
    mirrored = #storage.backupMounts(),
    mirrorErrors = {},
}

local function activeClientCount()
    local count = 0
    local now = os.clock()
    for id, entry in pairs(activeClients) do
        if now - entry.lastSeen <= 8 then
            count = count + 1
        else
            activeClients[id] = nil
        end
    end
    return count
end

local function accountCount()
    local count = 0
    for _ in pairs(state.accounts) do
        count = count + 1
    end
    return count
end

local function uniqueDisplayName(requested, senderId)
    local base = common.sanitizeName(requested, "Node " .. tostring(senderId))
    local lower = base:lower()
    for id, account in pairs(state.accounts) do
        if tostring(id) ~= tostring(senderId) and account.displayName:lower() == lower then
            return (base:sub(1, 14) .. " #" .. tostring(senderId)):sub(1, 20)
        end
    end
    return base
end

local function makeServerSnapshot()
    return {
        name = hostname,
        version = version.version,
        sessionId = sessionId,
        paused = state.paused,
        uptime = math.floor(os.clock() - startedAt),
        activeClients = activeClientCount(),
        accounts = accountCount(),
        saveCounter = state.saveCounter or 0,
        backupDisks = #storage.backupMounts(),
        totalGenerated = state.totalGenerated,
    }
end

local function sendPacket(recipient, kind, payload, requestId)
    return rednet.send(recipient, common.packet(kind, payload, requestId, sessionTokens[recipient]), common.PROTOCOL)
end

local function sendSnapshot(recipient, requestId, notice, details, confirmedRequestIds)
    local account = state.accounts[tostring(recipient)]
    if not account then
        return sendPacket(recipient, "error", {
            message = "Account is not registered",
            server = makeServerSnapshot(),
        }, requestId)
    end
    return sendPacket(recipient, "snapshot", {
        account = economy.snapshot(account),
        leaderboard = economy.leaderboard(state.accounts, 10),
        server = makeServerSnapshot(),
        notice = notice,
        details = details,
        confirmedRequestIds = confirmedRequestIds,
        sessionToken = sessionTokens[recipient],
    }, requestId)
end

local function sendError(recipient, requestId, message, details)
    return sendPacket(recipient, "error", {
        message = message,
        details = details,
        server = makeServerSnapshot(),
    }, requestId)
end

local function persist(mirrorNow)
    if config.requireBackupDisk and #storage.backupMounts() == 0 then
        return false, "Required backup disk is missing"
    end
    local saved, result = storage.save(state, mirrorNow == true)
    if saved then
        lastSaveStatus = result
        return true
    end
    return false, result and result.primary or "Unknown save failure"
end

local function hasSeenRequest(account, requestId)
    return requestId and account.recentRequests[requestId] ~= nil
end

local function rememberRequest(account, requestId)
    if not requestId then
        return
    end
    account.recentRequests[requestId] = common.now()
    account.recentRequestOrder[#account.recentRequestOrder + 1] = requestId
    while #account.recentRequestOrder > 64 do
        local oldest = table.remove(account.recentRequestOrder, 1)
        account.recentRequests[oldest] = nil
    end
end

local function mutate(recipient, requestId, mutation)
    local key = tostring(recipient)
    local account = state.accounts[key]
    if not account then
        sendError(recipient, requestId, "Reconnect to register your account")
        return
    end
    if state.paused then
        sendError(recipient, requestId, "Hacker Net is paused by the host")
        return
    end
    if not requestId or requestId == "" then
        sendError(recipient, requestId, "Missing request ID")
        return
    end
    if hasSeenRequest(account, requestId) then
        sendSnapshot(recipient, requestId, "Request already confirmed")
        return
    end

    local before = common.deepCopy(state)
    local ok, notice, details = mutation(account)
    if not ok then
        sendError(recipient, requestId, notice or "Request rejected", details)
        return
    end
    rememberRequest(account, requestId)

    local saved, saveError = persist(true)
    if not saved then
        state = before
        state.paused = true
        statusMessage = "SAVE FAILURE - GAME PAUSED"
        sendError(recipient, requestId, "Save failed; no changes were applied: " .. tostring(saveError))
        return
    end

    statusMessage = notice or "Transaction saved"
    sendSnapshot(recipient, requestId, notice, details)
end

local function clickAllowed(senderId)
    local now = os.clock()
    local entry = rateLimits[senderId]
    if not entry or now - entry.startedAt >= 1 then
        rateLimits[senderId] = { startedAt = now, count = 1 }
        return true
    end
    entry.count = entry.count + 1
    return entry.count <= (tonumber(config.maxClicksPerSecond) or 15)
end

local function register(senderId, requestedName)
    local key = tostring(senderId)
    if state.accounts[key] then
        state.accounts[key].lastSeenAt = common.now()
        return true
    end

    local before = common.deepCopy(state)
    local accountId = ("HN-%06d"):format(state.nextAccountId)
    state.nextAccountId = state.nextAccountId + 1
    state.accounts[key] = economy.newAccount(
        accountId,
        uniqueDisplayName(requestedName, senderId),
        common.now(),
        senderId
    )
    local saved, saveError = persist(true)
    if not saved then
        state = before
        state.paused = true
        statusMessage = "SAVE FAILURE - GAME PAUSED"
        return false, saveError
    end
    statusMessage = "Registered " .. state.accounts[key].displayName
    return true
end

local function handleMessage(senderId, message, protocol)
    if protocol ~= common.PROTOCOL or not common.isPacket(message) then
        return
    end

    activeClients[senderId] = {
        lastSeen = os.clock(),
        version = message.payload.clientVersion,
    }

    if message.kind == "hello" then
        local ok, err = register(senderId, message.payload.displayName)
        if not ok then
            sendError(senderId, message.requestId, "Could not create account: " .. tostring(err))
            return
        end
        sessionTokens[senderId] = common.randomToken(24)
        sendSnapshot(senderId, message.requestId, "Secure session established")
        return
    end

    local account = state.accounts[tostring(senderId)]
    if not account then
        sendError(senderId, message.requestId, "Send hello before making requests")
        return
    end
    if not sessionTokens[senderId] or message.sessionToken ~= sessionTokens[senderId] then
        sendError(senderId, message.requestId, "Session expired; reconnecting")
        return
    end
    account.lastSeenAt = common.now()

    if message.kind == "click" then
        if not clickAllowed(senderId) then
            sendError(senderId, message.requestId, "Click rate limit reached")
            return
        end
        pendingClicks[senderId] = pendingClicks[senderId] or {}
        pendingClicks[senderId][#pendingClicks[senderId] + 1] = message.requestId
    elseif message.kind == "buy_core" then
        mutate(senderId, message.requestId, function(target)
            return economy.buyCore(target, message.payload.coreId, message.payload.amount)
        end)
    elseif message.kind == "buy_upgrade" then
        mutate(senderId, message.requestId, function(target)
            return economy.buyUpgrade(target, message.payload.upgradeId)
        end)
    elseif message.kind == "sync" then
        sendSnapshot(senderId, message.requestId)
    else
        sendError(senderId, message.requestId, "Unknown request")
    end
end

local function broadcastSnapshots(notice, skipped)
    for clientId in pairs(activeClients) do
        if not (skipped and skipped[clientId])
            and os.clock() - activeClients[clientId].lastSeen <= 8 then
            sendSnapshot(clientId, nil, notice)
        end
    end
end

local function productionTick()
    if state.paused then
        return
    end

    -- Deliberately credit one configured tick only. We never compare wall-clock
    -- timestamps, so unloaded/offline time cannot turn into catch-up income.
    local seconds = tonumber(config.tickSeconds) or 1
    local before = common.deepCopy(state)
    local generated = 0
    local clickNotices = {}
    for senderId, requestIds in pairs(pendingClicks) do
        local account = state.accounts[tostring(senderId)]
        if account then
            local gained = 0
            for _, requestId in ipairs(requestIds) do
                if not hasSeenRequest(account, requestId) then
                    gained = gained + economy.applyClick(account)
                    rememberRequest(account, requestId)
                end
            end
            clickNotices[senderId] = { requests = requestIds, gained = gained }
        end
    end
    pendingClicks = {}
    for _, account in pairs(state.accounts) do
        generated = generated + economy.applyProduction(account, seconds)
    end
    if generated <= 0 and next(clickNotices) == nil then
        return
    end

    state.totalGenerated = math.min(common.MAX_VALUE, state.totalGenerated + generated)
    local saved, saveError = persist()
    if not saved then
        state = before
        state.paused = true
        statusMessage = "SAVE FAILURE - GAME PAUSED: " .. tostring(saveError)
        broadcastSnapshots("Host save failed; production paused")
        return
    end
    statusMessage = "Core tick saved +" .. common.formatNumber(generated)
    local directlyNotified = {}
    for senderId, entry in pairs(clickNotices) do
        sendSnapshot(
            senderId,
            entry.requests[#entry.requests],
            "+" .. common.formatNumber(entry.gained) .. " batched data",
            nil,
            entry.requests
        )
        directlyNotified[senderId] = true
    end
    broadcastSnapshots(nil, directlyNotified)
end

local function colorByName(name, fallback)
    return colors[name] or fallback or colors.white
end

local function setHitbox(display, key, x1, y1, x2, y2)
    hitboxes[display] = hitboxes[display] or {}
    hitboxes[display][#hitboxes[display] + 1] = {
        key = key,
        x1 = x1,
        y1 = y1,
        x2 = x2,
        y2 = y2,
    }
end

local function button(target, display, key, x1, y1, x2, y2, label, background)
    local screenWidth, screenHeight = target.getSize()
    x1 = common.clamp(math.floor(x1), 1, screenWidth)
    x2 = common.clamp(math.floor(x2), x1, screenWidth)
    y1 = common.clamp(math.floor(y1), 1, screenHeight)
    y2 = common.clamp(math.floor(y2), y1, screenHeight)
    paintutils.drawFilledBox(x1, y1, x2, y2, background)
    target.setTextColor(colors.black)
    target.setBackgroundColor(background)
    local width = x2 - x1 + 1
    local text = tostring(label):sub(1, width)
    target.setCursorPos(x1 + math.max(0, math.floor((width - #text) / 2)), common.buttonTextRow(y1, y2))
    target.write(text)
    setHitbox(display, key, x1, y1, x2, y2)
end

local function baseScreen(target, title)
    local width, height = target.getSize()
    target.setBackgroundColor(colors.black)
    target.setTextColor(colors.white)
    target.clear()
    paintutils.drawFilledBox(1, 1, width, 1, colors.blue)
    local stateText = state.paused and "PAUSED" or "ONLINE"
    local stateColor = state.paused and colors.orange or colors.lime
    target.setCursorPos(2, 1)
    target.setBackgroundColor(colors.blue)
    target.setTextColor(colors.cyan)
    target.write(("HACKER NET // " .. title):sub(1, math.max(1, width - #stateText - 4)))
    target.setCursorPos(math.max(2, width - #stateText), 1)
    target.setTextColor(stateColor)
    target.write(stateText)
    if height >= 3 then
        target.setCursorPos(2, 2)
        target.setBackgroundColor(colors.black)
        target.setTextColor(colors.lightGray)
        target.write(("HOST #" .. os.getComputerID() .. "  //  " .. hostname):sub(1, math.max(1, width - 2)))
        target.setCursorPos(1, 3)
        target.setTextColor(colors.gray)
        target.write(string.rep("-", width))
    end
    return width, height, math.min(height, 4), height
end

local function drawHost(target, display)
    local width, height, top, bottom = baseScreen(target, "HOST CONTROL")
    local buttonTop = math.max(top, bottom - 2)

    target.setBackgroundColor(colors.black)
    target.setTextColor(state.paused and colors.orange or colors.lime)
    target.setCursorPos(2, top)
    target.write(state.paused and "NETWORK PAUSED" or "NETWORK ONLINE")
    target.setTextColor(colors.lightGray)
    if top + 2 < buttonTop then
        target.setCursorPos(2, top + 2)
        target.write("Players: " .. accountCount() .. "  Active: " .. activeClientCount())
    end
    if top + 3 < buttonTop then
        target.setCursorPos(2, top + 3)
        target.write("Saves: " .. (state.saveCounter or 0) .. "  Backup disks: " .. #storage.backupMounts())
    end
    if top + 4 < buttonTop then
        target.setCursorPos(2, top + 4)
        target.write("Generated: " .. common.formatNumber(state.totalGenerated))
    end
    if buttonTop - 1 > top then
        target.setCursorPos(2, buttonTop - 1)
        target.setTextColor(colors.cyan)
        target.write(statusMessage:sub(1, width - 3))
    end

    local gap = 1
    local available = width - 2 - (gap * 2)
    local each = math.floor(available / 3)
    button(target, display, "pause", 2, buttonTop, 1 + each, bottom, state.paused and "RESUME" or "PAUSE", state.paused and colors.lime or colors.orange)
    button(target, display, "save", 2 + each + gap, buttonTop, 1 + each * 2 + gap, bottom, "SAVE", colors.lightBlue)
    button(target, display, "update", 2 + each * 2 + gap * 2, buttonTop, width - 1, bottom, "UPDATE", colors.cyan)
end

local function drawLeaderboard(target)
    local width, height, top, bottom = baseScreen(target, "GLOBAL RANK")
    local board = economy.leaderboard(state.accounts, math.max(1, bottom - top + 1))
    target.setBackgroundColor(colors.black)
    for index, row in ipairs(board) do
        local y = top + index - 1
        if y <= bottom then
            target.setCursorPos(2, y)
            target.setTextColor(index == 1 and colors.yellow or colors.cyan)
            local left = index .. ". " .. row.name
            target.write(left:sub(1, math.max(1, width - 14)))
            local amount = common.formatNumber(row.lifetimeData)
            target.setCursorPos(math.max(2, width - #amount - 1), y)
            target.setTextColor(colors.white)
            target.write(amount)
        end
    end
end

local function drawStatus(target)
    local width, height, top, bottom = baseScreen(target, "NETWORK STATUS")
    local lines = {
        "STATE     " .. (state.paused and "PAUSED" or "ONLINE"),
        "HOST ID   " .. os.getComputerID(),
        "PLAYERS   " .. accountCount(),
        "ACTIVE    " .. activeClientCount(),
        "SAVES     " .. (state.saveCounter or 0),
        "BACKUPS   " .. #storage.backupMounts(),
        "VERSION   " .. version.version,
    }
    for index, line in ipairs(lines) do
        local y = top + index - 1
        if y <= bottom then
            target.setCursorPos(2, y)
            target.setBackgroundColor(colors.black)
            target.setTextColor(index == 1 and (state.paused and colors.orange or colors.lime) or colors.lightGray)
            target.write(line:sub(1, width - 2))
        end
    end
end

local function renderOn(target, name, role)
    local previous = term.redirect(target)
    local ok, err = pcall(function()
        if role == "leaderboard" then
            drawLeaderboard(target)
        elseif role == "status" then
            drawStatus(target)
        else
            drawHost(target, name)
        end
    end)
    term.redirect(previous)
    if not ok then
        statusMessage = "Render error on " .. name .. ": " .. tostring(err)
    end
end

local function refreshDisplayMonitors(forceName)
    local names = display.sortMonitorNames(common.findPeripheralNames("monitor"))
    local assignments, primary = display.resolveAssignments(config, names, "host", "status")
    local configChanged = false
    if not config.primaryMonitor and primary then
        config.primaryMonitor = primary
        configChanged = true
    end
    for _, name in ipairs(names) do
        if config.monitors[name] == nil then
            config.monitors[name] = assignments[name]
            configChanged = true
        end
        if config.monitorScale[name] == nil then
            config.monitorScale[name] = "auto"
            configChanged = true
        end
    end
    if configChanged then
        common.saveConfig(config)
    end

    local refreshed = {}
    local present = {}
    for _, name in ipairs(names) do
        present[name] = true
        local role = assignments[name]
        if role ~= "off" and peripheral.getType(name) == "monitor" then
            local monitor = peripheral.wrap(name)
            if monitor then
                local runtime = monitorRuntime[name]
                local desiredSetting = display.normalizeScale(config.monitorScale[name])
                local needsFit = forceName == name or runtime == nil or runtime.setting ~= desiredSetting or runtime.role ~= role
                if not needsFit and type(monitor.getTextScale) == "function" then
                    local gotScale, currentScale = pcall(monitor.getTextScale)
                    needsFit = not gotScale or tonumber(currentScale) ~= runtime.scale
                end
                if needsFit then
                    local scale, width, height, scaleError = display.applyMonitorScale(monitor, desiredSetting, role)
                    if scale then
                        runtime = {
                            scale = scale,
                            width = width,
                            height = height,
                            setting = desiredSetting,
                            role = role,
                        }
                        monitorRuntime[name] = runtime
                    else
                        statusMessage = "Could not size " .. name .. ": " .. tostring(scaleError)
                    end
                end
                refreshed[name] = {
                    target = monitor,
                    role = role,
                }
            else
                statusMessage = "Monitor " .. name .. " detached while refreshing"
            end
        end
    end
    for name in pairs(monitorRuntime) do
        if not present[name] then
            monitorRuntime[name] = nil
        end
    end
    displayMonitors = refreshed
end

local function renderAll()
    hitboxes = {}
    renderOn(nativeTerm, "__terminal", "host")
    for name, entry in pairs(displayMonitors) do
        renderOn(entry.target, name, entry.role)
    end
end

local function performAction(action)
    if action == "pause" then
        local before = state.paused
        state.paused = not state.paused
        local saved, err = persist(true)
        if not saved then
            state.paused = before
            statusMessage = "Could not change pause state: " .. tostring(err)
        else
            statusMessage = state.paused and "Network paused" or "Network resumed"
            broadcastSnapshots(statusMessage)
        end
    elseif action == "save" then
        local saved, err = persist(true)
        statusMessage = saved
            and ("Saved internally + " .. tostring(lastSaveStatus.mirrored) .. " backup disk(s)")
            or ("SAVE FAILED: " .. tostring(err))
        if not saved then
            state.paused = true
        end
    elseif action == "update" then
        statusMessage = "Downloading update..."
        renderAll()
        local saved, saveError = persist(true)
        if not saved then
            state.paused = true
            statusMessage = "Update blocked; save failed: " .. tostring(saveError)
            return
        end
        local updated, updateError = updater.install("host")
        if updated then
            statusMessage = "Updated. Rebooting..."
            rebootAfterExit = true
            running = false
        else
            statusMessage = "Update failed: " .. tostring(updateError)
        end
    end
end

local function handleTouch(display, x, y)
    for _, box in ipairs(hitboxes[display] or {}) do
        if x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2 then
            performAction(box.key)
            return
        end
    end
end

local initialSaved, initialError = persist(true)
if not initialSaved then
    state.paused = true
    statusMessage = "Initial save failed: " .. tostring(initialError)
end

local tickTimer = os.startTimer(tonumber(config.tickSeconds) or 1)
local renderTimer = os.startTimer(0.5)
local backupTimer = os.startTimer(tonumber(config.backupInterval) or 20)
refreshDisplayMonitors()
renderAll()

while running do
    local event = { os.pullEventRaw() }
    if event[1] == "rednet_message" then
        handleMessage(event[2], event[3], event[4])
    elseif event[1] == "timer" and event[2] == tickTimer then
        productionTick()
        tickTimer = os.startTimer(tonumber(config.tickSeconds) or 1)
    elseif event[1] == "timer" and event[2] == renderTimer then
        renderAll()
        renderTimer = os.startTimer(0.5)
    elseif event[1] == "timer" and event[2] == backupTimer then
        local mirrored, result = storage.mirror(state, lastSaveStatus)
        if mirrored then
            lastSaveStatus = result
            statusMessage = "Mirrored " .. tostring(result.mirrored) .. " backup disk(s)"
        end
        backupTimer = os.startTimer(tonumber(config.backupInterval) or 20)
    elseif event[1] == "monitor_touch" then
        handleTouch(event[2], event[3], event[4])
        renderAll()
    elseif event[1] == "mouse_click" then
        handleTouch("__terminal", event[3], event[4])
        renderAll()
    elseif event[1] == "key" then
        if event[2] == keys.p then
            performAction("pause")
        elseif event[2] == keys.s then
            performAction("save")
        elseif event[2] == keys.u then
            performAction("update")
        elseif event[2] == keys.q then
            running = false
        end
    elseif event[1] == "terminate" then
        running = false
    elseif event[1] == "peripheral" or event[1] == "peripheral_detach" then
        monitorRuntime[event[2]] = nil
        refreshDisplayMonitors(event[1] == "peripheral" and event[2] or nil)
        renderAll()
    elseif event[1] == "monitor_resize" then
        local name = event[2]
        local runtime = monitorRuntime[name]
        local monitor = peripheral.getType(name) == "monitor" and peripheral.wrap(name) or nil
        local width, height
        if monitor then
            local gotSize
            gotSize, width, height = pcall(monitor.getSize)
            if not gotSize then
                width, height = nil, nil
            end
        end
        if not runtime or width ~= runtime.width or height ~= runtime.height then
            monitorRuntime[name] = nil
            refreshDisplayMonitors(name)
        end
        renderAll()
    end
end

local shutdownSaved, shutdownError = persist(true)
pcall(rednet.unhost, common.PROTOCOL)
nativeTerm.setBackgroundColor(colors.black)
nativeTerm.setTextColor(shutdownSaved and colors.lime or colors.red)
nativeTerm.clear()
nativeTerm.setCursorPos(1, 1)
print(shutdownSaved and "Hacker Net host stopped and saved." or ("Host stopped; final save failed: " .. tostring(shutdownError)))
if rebootAfterExit then
    sleep(0.5)
    os.reboot()
end
