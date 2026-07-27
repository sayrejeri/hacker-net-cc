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
        target.setCursorPos(
            math.max(1, math.floor((width - #common.NETWORK_LABEL) / 2) + 1),
            math.max(1, math.floor(height / 2) - 2)
        )
        target.write(common.NETWORK_LABEL)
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
local configureAfterExit = false
local statusMessage = "Loaded " .. loadedFrom
local hostPage = "overview"
local playerPage = 1
local displayPage = 1
local confirmation
local activityLog = {}
local backupStatusCache = {}
local backupStatusCheckedAt = -100
local lastSaveStatus = {
    primary = "not saved yet",
    mirrored = #storage.backupMounts(),
    mirrorErrors = {},
}

local HOST_PAGE_ORDER = { "overview", "players", "storage", "displays", "system" }
local HOST_PAGE_LABELS = {
    overview = "HOME",
    players = "PLAYERS",
    storage = "STORAGE",
    displays = "DISPLAYS",
    system = "SYSTEM",
}

local function addActivity(message, color)
    table.insert(activityLog, 1, {
        message = tostring(message or ""),
        color = color or colors.lightGray,
        at = common.now(),
    })
    while #activityLog > 12 do
        table.remove(activityLog)
    end
end

addActivity("Host started from " .. tostring(loadedFrom), colors.lime)

local function backupStatuses(force)
    if force or os.clock() - backupStatusCheckedAt >= 10 then
        local ok, statuses = pcall(storage.backupStatus)
        if ok and type(statuses) == "table" then
            backupStatusCache = statuses
        else
            backupStatusCache = {}
            addActivity("Could not inspect backup disks", colors.red)
        end
        backupStatusCheckedAt = os.clock()
    end
    return backupStatusCache
end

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

local function isClientOnline(computerId)
    local entry = activeClients[tonumber(computerId)]
    return entry ~= nil and os.clock() - entry.lastSeen <= 8
end

local function accountCount()
    local count = 0
    for _ in pairs(state.accounts) do
        count = count + 1
    end
    return count
end

local function queuedClickCount()
    local count = 0
    for _, requests in pairs(pendingClicks) do
        count = count + #requests
    end
    return count
end

local function totalBalance()
    local total = 0
    for _, account in pairs(state.accounts) do
        total = math.min(common.MAX_VALUE, total + (tonumber(account.data) or 0))
    end
    return total
end

local function sortedAccounts()
    local accounts = {}
    for _, account in pairs(state.accounts) do
        accounts[#accounts + 1] = account
    end
    table.sort(accounts, function(left, right)
        local leftOnline = isClientOnline(left.computerId)
        local rightOnline = isClientOnline(right.computerId)
        if leftOnline ~= rightOnline then
            return leftOnline
        end
        return tostring(left.displayName):lower() < tostring(right.displayName):lower()
    end)
    return accounts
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
        if not details or details.code ~= "not_enough_data" then
            addActivity(account.displayName .. ": " .. tostring(notice or "request rejected"), colors.red)
        end
        sendError(recipient, requestId, notice or "Request rejected", details)
        return
    end
    rememberRequest(account, requestId)

    local saved, saveError = persist(true)
    if not saved then
        state = before
        state.paused = true
        statusMessage = "SAVE FAILURE - GAME PAUSED"
        addActivity("Save failed; transaction rolled back", colors.red)
        sendError(recipient, requestId, "Save failed; no changes were applied: " .. tostring(saveError))
        return
    end

    statusMessage = notice or "Transaction saved"
    addActivity(account.displayName .. ": " .. statusMessage, colors.lime)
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
        addActivity("Registration save failed for #" .. tostring(senderId), colors.red)
        return false, saveError
    end
    statusMessage = "Registered " .. state.accounts[key].displayName
    addActivity(statusMessage .. " (#" .. tostring(senderId) .. ")", colors.lime)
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
        local wasKnown = state.accounts[tostring(senderId)] ~= nil
        local ok, err = register(senderId, message.payload.displayName)
        if not ok then
            sendError(senderId, message.requestId, "Could not create account: " .. tostring(err))
            return
        end
        sessionTokens[senderId] = common.randomToken(24)
        if wasKnown then
            addActivity(state.accounts[tostring(senderId)].displayName .. " connected", colors.cyan)
        end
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
            local criticals = 0
            local chains = 0
            for _, requestId in ipairs(requestIds) do
                if not hasSeenRequest(account, requestId) then
                    local clickGain, result = economy.applyClick(account)
                    gained = gained + clickGain
                    if result and result.critical then
                        criticals = criticals + 1
                    end
                    if result and result.chain then
                        chains = chains + 1
                    end
                    rememberRequest(account, requestId)
                end
            end
            clickNotices[senderId] = {
                requests = requestIds,
                gained = gained,
                criticals = criticals,
                chains = chains,
            }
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
        addActivity("Production save failed; network paused", colors.red)
        broadcastSnapshots("Host save failed; production paused")
        return
    end
    statusMessage = "Core tick saved +" .. common.formatNumber(generated)
    local directlyNotified = {}
    for senderId, entry in pairs(clickNotices) do
        local clickNotice = "+" .. common.formatNumber(entry.gained) .. " batched data"
        if entry.criticals > 0 then
            clickNotice = clickNotice .. " | " .. tostring(entry.criticals) .. " CRIT"
        end
        if entry.chains > 0 then
            clickNotice = clickNotice .. " | " .. tostring(entry.chains) .. " CHAIN"
        end
        sendSnapshot(
            senderId,
            entry.requests[#entry.requests],
            clickNotice,
            {
                gained = entry.gained,
                criticals = entry.criticals,
                chains = entry.chains,
            },
            entry.requests
        )
        directlyNotified[senderId] = true
    end
    broadcastSnapshots(nil, directlyNotified)
end

local function colorByName(name, fallback)
    return colors[name] or fallback or colors.white
end

local function setHitbox(displayName, key, x1, y1, x2, y2, payload)
    hitboxes[displayName] = hitboxes[displayName] or {}
    hitboxes[displayName][#hitboxes[displayName] + 1] = {
        key = key,
        payload = payload,
        x1 = x1,
        y1 = y1,
        x2 = x2,
        y2 = y2,
    }
end

local function writeAt(target, x, y, text, foreground, background, maximum)
    target.setCursorPos(math.max(1, x), math.max(1, y))
    target.setTextColor(foreground or colors.white)
    target.setBackgroundColor(background or colors.black)
    text = tostring(text or "")
    if maximum then
        text = text:sub(1, maximum)
    end
    target.write(text)
end

local function centeredX(width, text)
    return math.max(1, math.floor((width - #tostring(text)) / 2) + 1)
end

local function button(target, displayName, key, x1, y1, x2, y2, label, background, enabled, payload)
    local screenWidth, screenHeight = target.getSize()
    x1 = common.clamp(math.floor(x1), 1, screenWidth)
    x2 = common.clamp(math.floor(x2), x1, screenWidth)
    y1 = common.clamp(math.floor(y1), 1, screenHeight)
    y2 = common.clamp(math.floor(y2), y1, screenHeight)
    background = enabled == false and colors.gray or background
    paintutils.drawFilledBox(x1, y1, x2, y2, background)
    local width = x2 - x1 + 1
    local text = tostring(label):sub(1, width)
    writeAt(
        target,
        x1 + math.max(0, math.floor((width - #text) / 2)),
        common.buttonTextRow(y1, y2),
        text,
        enabled == false and colors.lightGray or colors.black,
        background
    )
    if enabled ~= false then
        setHitbox(displayName, key, x1, y1, x2, y2, payload)
    end
end

local function navigationTop(height)
    return height >= 16 and height - 2 or height
end

local function baseScreen(target, title, withNavigation)
    local width, height = target.getSize()
    target.setBackgroundColor(colors.black)
    target.setTextColor(colors.white)
    target.clear()
    paintutils.drawFilledBox(1, 1, width, 1, colors.blue)
    local stateText = state.paused and "PAUSED" or "ONLINE"
    local stateColor = state.paused and colors.orange or colors.lime
    writeAt(
        target,
        2,
        1,
        common.NETWORK_LABEL .. " // " .. title,
        colors.cyan,
        colors.blue,
        math.max(1, width - #stateText - 4)
    )
    writeAt(target, math.max(2, width - #stateText), 1, stateText, stateColor, colors.blue)
    if height >= 3 then
        writeAt(
            target,
            2,
            2,
            "HOST #" .. os.getComputerID() .. "  //  " .. hostname .. "  //  v" .. version.version,
            colors.lightGray,
            colors.black,
            width - 2
        )
        writeAt(target, 1, 3, string.rep("-", width), colors.gray, colors.black)
    end
    local bottom = withNavigation and math.max(4, navigationTop(height) - 1) or height
    return width, height, math.min(height, 4), bottom
end

local function drawHostNavigation(target, displayName, width, height)
    local y1 = navigationTop(height)
    local y2 = height
    local each = math.max(5, math.floor(width / #HOST_PAGE_ORDER))
    for index, pageName in ipairs(HOST_PAGE_ORDER) do
        local x1 = (index - 1) * each + 1
        local x2 = index == #HOST_PAGE_ORDER and width or math.min(width, x1 + each - 1)
        button(
            target,
            displayName,
            "host_page",
            x1,
            y1,
            x2,
            y2,
            width < 45 and HOST_PAGE_LABELS[pageName]:sub(1, 3) or HOST_PAGE_LABELS[pageName],
            hostPage == pageName and colors.cyan or colors.blue,
            true,
            pageName
        )
    end
end

local function currentAlert()
    if config.hostnameMigrationError then
        return "HTP CONFIG MIGRATION ERROR"
    end
    if config.requireBackupDisk and #storage.backupMounts() == 0 then
        return "REQUIRED BACKUP DISK MISSING"
    end
    if lastSaveStatus.primary ~= "ok" and lastSaveStatus.primary ~= "not saved yet" then
        return "PRIMARY SAVE ERROR: " .. tostring(lastSaveStatus.primary)
    end
    if #(lastSaveStatus.mirrorErrors or {}) > 0 then
        return "BACKUP ERROR: " .. tostring(lastSaveStatus.mirrorErrors[1])
    end
end

local function drawOverview(target, displayName, width, top, bottom)
    local alert = currentAlert()
    if alert and top + 1 <= bottom then
        paintutils.drawFilledBox(1, top, width, top + 1, colors.red)
        writeAt(target, centeredX(width, "SYSTEM ALERT"), top, "SYSTEM ALERT", colors.white, colors.red)
        writeAt(target, centeredX(width, alert), top + 1, alert, colors.white, colors.red, width)
        top = top + 3
    else
        writeAt(
            target,
            2,
            top,
            state.paused and "NETWORK PAUSED" or "NETWORK HEALTHY",
            state.paused and colors.orange or colors.lime
        )
        top = top + 2
    end

    local controlTop = math.max(top, bottom - 2)
    if top < controlTop then
        writeAt(
            target,
            2,
            top,
            "PLAYERS " .. accountCount() .. "  //  ACTIVE " .. activeClientCount()
                .. "  //  UPTIME " .. common.formatDuration(os.clock() - startedAt),
            colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if top + 1 < controlTop then
        writeAt(
            target,
            2,
            top + 1,
            "BALANCES " .. common.formatNumber(totalBalance())
                .. "  //  GENERATED " .. common.formatNumber(state.totalGenerated),
            colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if top + 2 < controlTop then
        writeAt(
            target,
            2,
            top + 2,
            "SAVES " .. tostring(state.saveCounter or 0)
                .. "  //  BACKUPS " .. tostring(#storage.backupMounts())
                .. "  //  QUEUED " .. tostring(queuedClickCount()),
            colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if controlTop - 1 >= top then
        writeAt(target, 2, controlTop - 1, statusMessage, colors.cyan, colors.black, width - 3)
    end

    local each = math.max(6, math.floor((width - 2) / 4))
    button(
        target,
        displayName,
        "request_pause",
        2,
        controlTop,
        1 + each,
        bottom,
        state.paused and "RESUME" or "PAUSE",
        state.paused and colors.lime or colors.orange,
        true
    )
    button(target, displayName, "save", 2 + each, controlTop, 1 + each * 2, bottom, "SAVE", colors.lightBlue, true)
    button(target, displayName, "request_update", 2 + each * 2, controlTop, 1 + each * 3, bottom, "UPDATE", colors.cyan, true)
    button(target, displayName, "request_shutdown", 2 + each * 3, controlTop, width - 1, bottom, "SHUTDOWN", colors.red, true)
end

local function drawPlayers(target, displayName, width, top, bottom)
    local accounts = sortedAccounts()
    writeAt(target, 2, top, "PLAYER", colors.lightGray)
    writeAt(target, 15, top, "ACCOUNT", colors.lightGray)
    writeAt(target, 25, top, "PC", colors.lightGray)
    writeAt(target, 31, top, "ST", colors.lightGray)
    writeAt(target, 35, top, "DATA / OUTPUT", colors.lightGray)

    local footerY = bottom
    local rows = math.max(1, footerY - top - 1)
    local maxPage = math.max(1, math.ceil(#accounts / rows))
    playerPage = common.clamp(playerPage, 1, maxPage)
    local first = (playerPage - 1) * rows + 1
    local last = math.min(#accounts, first + rows - 1)
    local y = top + 1
    for index = first, last do
        local account = accounts[index]
        local online = isClientOnline(account.computerId)
        writeAt(target, 2, y, account.displayName, online and colors.cyan or colors.lightGray, colors.black, 12)
        writeAt(target, 15, y, account.id, colors.white, colors.black, 9)
        writeAt(target, 25, y, "#" .. tostring(account.computerId or "?"), colors.white, colors.black, 5)
        writeAt(target, 31, y, online and "ON" or "OFF", online and colors.lime or colors.gray, colors.black, 3)
        writeAt(
            target,
            35,
            y,
            common.formatNumber(account.data) .. " " .. common.formatNumber(economy.coreRate(account)) .. "/s",
            colors.white,
            colors.black,
            math.max(1, width - 35)
        )
        y = y + 1
    end
    if #accounts == 0 then
        writeAt(target, 2, top + 2, "No player accounts have connected yet.", colors.lightGray, colors.black, width - 3)
    end

    button(target, displayName, "players_prev", 2, footerY, 9, footerY, "< PREV", colors.blue, playerPage > 1)
    local pageText = "PAGE " .. playerPage .. "/" .. maxPage .. "  //  " .. tostring(#accounts) .. " ACCOUNTS"
    writeAt(target, centeredX(width, pageText), footerY, pageText, colors.lightGray)
    button(target, displayName, "players_next", width - 8, footerY, width - 1, footerY, "NEXT >", colors.blue, playerPage < maxPage)
end

local function drawStorage(target, width, top, bottom)
    local disks = backupStatuses()
    writeAt(
        target,
        2,
        top,
        "PRIMARY SAVE #" .. tostring(state.saveCounter or 0)
            .. "  //  MIRRORED " .. tostring(lastSaveStatus.mirrored or 0),
        colors.cyan,
        colors.black,
        width - 3
    )
    local y = top + 2
    for _, disk in ipairs(disks) do
        if y > bottom then
            break
        end
        local health = disk.valid and "HEALTHY" or "WAITING"
        local healthColor = disk.valid and colors.lime or colors.orange
        writeAt(
            target,
            2,
            y,
            tostring(disk.drive) .. "  DISK #" .. tostring(disk.diskId or "?"),
            colors.white,
            colors.black,
            math.max(1, width - #health - 4)
        )
        writeAt(target, math.max(2, width - #health - 1), y, health, healthColor)
        if y + 1 <= bottom then
            local detail = disk.valid
                and ("SAVE #" .. tostring(disk.saveCounter or 0) .. "  //  " .. tostring(disk.mount))
                or tostring(disk.error or "Waiting for mirror")
            writeAt(target, 4, y + 1, detail, colors.lightGray, colors.black, width - 5)
        end
        y = y + 3
    end
    if #disks == 0 then
        writeAt(target, 2, top + 2, "No HACKER_NET_BACKUP floppies detected.", colors.orange, colors.black, width - 3)
        writeAt(target, 2, top + 3, "Insert a labeled disk in any connected drive.", colors.lightGray, colors.black, width - 3)
    end
end

local function drawDisplays(target, displayName, width, top, bottom)
    local names = display.sortMonitorNames(common.findPeripheralNames("monitor"))
    writeAt(
        target,
        2,
        top,
        "MAIN " .. tostring(config.primaryMonitor or "NONE") .. "  //  " .. tostring(#names) .. " CONNECTED",
        colors.cyan,
        colors.black,
        width - 3
    )
    local y = top + 2
    local perPage = math.max(1, math.floor((bottom - y) / 3))
    local maxPage = math.max(1, math.ceil(#names / perPage))
    displayPage = common.clamp(displayPage, 1, maxPage)
    local first = (displayPage - 1) * perPage + 1
    local last = math.min(#names, first + perPage - 1)
    for index = first, last do
        local name = names[index]
        if y + 1 > bottom - 1 then
            break
        end
        local isPrimary = name == config.primaryMonitor
        writeAt(
            target,
            2,
            y,
            display.monitorLabel(name) .. (isPrimary and "  [MAIN]" or ""),
            isPrimary and colors.lime or colors.white,
            colors.black,
            width - 3
        )
        local half = math.floor(width / 2)
        button(
            target,
            displayName,
            "display_cycle_role",
            2,
            y + 1,
            half,
            y + 1,
            "ROLE " .. tostring(config.monitors[name] or "status"):upper(),
            colors.blue,
            not isPrimary,
            name
        )
        button(
            target,
            displayName,
            "display_cycle_scale",
            half + 1,
            y + 1,
            width - 1,
            y + 1,
            "SCALE " .. tostring(config.monitorScale[name] or "auto"):upper(),
            colors.purple,
            true,
            name
        )
        y = y + 3
    end
    if #names == 0 then
        writeAt(target, 2, top + 2, "No monitors are currently attached.", colors.lightGray, colors.black, width - 3)
    end
    local each = math.max(6, math.floor((width - 2) / 4))
    button(
        target,
        displayName,
        "displays_prev",
        2,
        bottom,
        1 + each,
        bottom,
        "< PAGE",
        colors.blue,
        displayPage > 1
    )
    button(
        target,
        displayName,
        "displays_next",
        2 + each,
        bottom,
        1 + each * 2,
        bottom,
        "PAGE >",
        colors.blue,
        displayPage < maxPage
    )
    button(
        target,
        displayName,
        "display_next_primary",
        2 + each * 2,
        bottom,
        1 + each * 3,
        bottom,
        "NEXT MAIN",
        colors.lightBlue,
        #names > 1
    )
    button(
        target,
        displayName,
        "configure",
        2 + each * 3,
        bottom,
        width - 1,
        bottom,
        "WIZARD",
        colors.cyan,
        true
    )
end

local function drawSystem(target, width, top, bottom)
    local lines = {
        "HOST ID      #" .. tostring(os.getComputerID()),
        "NETWORK      " .. common.NETWORK_LABEL .. " (" .. hostname .. ")",
        "VERSION      " .. version.version,
        "SESSION      " .. sessionId,
        "UPTIME       " .. common.formatDuration(os.clock() - startedAt),
        "QUEUED       " .. tostring(queuedClickCount()) .. " CLICK(S)",
        "LAST SAVE    " .. tostring(lastSaveStatus.primary),
    }
    local y = top
    for _, line in ipairs(lines) do
        if y > bottom then
            break
        end
        writeAt(target, 2, y, line, colors.lightGray, colors.black, width - 3)
        y = y + 1
    end
    if y <= bottom then
        writeAt(target, 2, y, "RECENT ACTIVITY", colors.cyan, colors.black, width - 3)
        y = y + 1
    end
    for _, entry in ipairs(activityLog) do
        if y > bottom then
            break
        end
        writeAt(target, 3, y, "> " .. entry.message, entry.color, colors.black, width - 4)
        y = y + 1
    end
end

local function drawConfirmation(target, displayName, width, height)
    if not confirmation then
        return
    end
    hitboxes[displayName] = {}
    local y1 = math.max(3, math.floor(height / 2) - 3)
    local y2 = math.min(height - 1, y1 + 6)
    paintutils.drawFilledBox(1, y1, width, y2, colors.gray)
    writeAt(target, centeredX(width, confirmation.title), y1 + 1, confirmation.title, colors.white, colors.gray)
    writeAt(target, centeredX(width, confirmation.detail), y1 + 2, confirmation.detail, colors.lightGray, colors.gray, width)
    local middle = math.floor(width / 2)
    button(target, displayName, "confirm_action", 2, y2 - 1, middle - 1, y2, "CONFIRM", colors.red, true)
    button(target, displayName, "cancel_action", middle + 1, y2 - 1, width - 1, y2, "CANCEL", colors.lightBlue, true)
end

local function drawHost(target, displayName)
    local title = HOST_PAGE_LABELS[hostPage] or "CONTROL"
    local width, height, top, bottom = baseScreen(target, title, true)
    if hostPage == "players" then
        drawPlayers(target, displayName, width, top, bottom)
    elseif hostPage == "storage" then
        drawStorage(target, width, top, bottom)
    elseif hostPage == "displays" then
        drawDisplays(target, displayName, width, top, bottom)
    elseif hostPage == "system" then
        drawSystem(target, width, top, bottom)
    else
        drawOverview(target, displayName, width, top, bottom)
    end
    drawHostNavigation(target, displayName, width, height)
    drawConfirmation(target, displayName, width, height)
end

local function drawLeaderboard(target)
    local width, _, top, bottom = baseScreen(target, "GLOBAL RANK", false)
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
    local width, _, top, bottom = baseScreen(target, "NETWORK STATUS", false)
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

local function performAction(action, payload)
    if action == "host_page" then
        hostPage = payload
        confirmation = nil
    elseif action == "players_prev" then
        playerPage = math.max(1, playerPage - 1)
    elseif action == "players_next" then
        playerPage = playerPage + 1
    elseif action == "displays_prev" then
        displayPage = math.max(1, displayPage - 1)
    elseif action == "displays_next" then
        displayPage = displayPage + 1
    elseif action == "request_pause" then
        confirmation = {
            action = "pause",
            title = state.paused and "RESUME HTP NETWORK?" or "PAUSE HTP NETWORK?",
            detail = state.paused and "Players will regain access." or "Clicks and production will stop.",
        }
    elseif action == "request_update" then
        confirmation = {
            action = "update",
            title = "UPDATE AND REBOOT?",
            detail = "A verified save will run before installing.",
        }
    elseif action == "request_shutdown" then
        confirmation = {
            action = "shutdown",
            title = "SAFELY SHUT DOWN?",
            detail = "The host will save and disconnect every client.",
        }
    elseif action == "cancel_action" then
        confirmation = nil
    elseif action == "confirm_action" then
        local confirmedAction = confirmation and confirmation.action
        confirmation = nil
        if confirmedAction then
            performAction(confirmedAction)
        end
    elseif action == "pause" then
        local before = state.paused
        state.paused = not state.paused
        local saved, err = persist(true)
        if not saved then
            state.paused = before
            statusMessage = "Could not change pause state: " .. tostring(err)
        else
            statusMessage = state.paused and "Network paused" or "Network resumed"
            addActivity(statusMessage .. " by host", state.paused and colors.orange or colors.lime)
            broadcastSnapshots(statusMessage)
        end
    elseif action == "save" then
        local saved, err = persist(true)
        backupStatusCheckedAt = -100
        statusMessage = saved
            and ("Saved internally + " .. tostring(lastSaveStatus.mirrored) .. " backup disk(s)")
            or ("SAVE FAILED: " .. tostring(err))
        if not saved then
            state.paused = true
            addActivity(statusMessage, colors.red)
        else
            addActivity(statusMessage, colors.lime)
        end
    elseif action == "update" then
        statusMessage = "Downloading update..."
        renderAll()
        local saved, saveError = persist(true)
        if not saved then
            state.paused = true
            statusMessage = "Update blocked; save failed: " .. tostring(saveError)
            addActivity(statusMessage, colors.red)
            return
        end
        local updated, updateError = updater.install("host")
        if updated then
            statusMessage = "Updated. Rebooting..."
            rebootAfterExit = true
            running = false
        else
            statusMessage = "Update failed: " .. tostring(updateError)
            addActivity(statusMessage, colors.red)
        end
    elseif action == "shutdown" then
        addActivity("Safe shutdown requested", colors.orange)
        running = false
    elseif action == "configure" then
        local saved, saveError = persist(true)
        if not saved then
            state.paused = true
            statusMessage = "Configuration blocked; save failed: " .. tostring(saveError)
            addActivity(statusMessage, colors.red)
            return
        end
        configureAfterExit = true
        running = false
    elseif action == "display_cycle_role" and payload then
        local roles = { "status", "leaderboard", "host", "off" }
        local current = 1
        for index, role in ipairs(roles) do
            if config.monitors[payload] == role then
                current = index
                break
            end
        end
        local oldRole = config.monitors[payload]
        config.monitors[payload] = roles[(current % #roles) + 1]
        local saved, saveError = common.saveConfig(config)
        if not saved then
            config.monitors[payload] = oldRole
            statusMessage = "Could not save display role: " .. tostring(saveError)
            addActivity(statusMessage, colors.red)
            return
        end
        monitorRuntime[payload] = nil
        refreshDisplayMonitors(payload)
        statusMessage = payload .. " role: " .. tostring(config.monitors[payload])
    elseif action == "display_cycle_scale" and payload then
        local scales = { "auto", 0.5, 1, 1.5, 2, 2.5, 3, 4, 5 }
        local current = 1
        for index, scale in ipairs(scales) do
            if tostring(config.monitorScale[payload] or "auto") == tostring(scale) then
                current = index
                break
            end
        end
        local oldScale = config.monitorScale[payload]
        config.monitorScale[payload] = scales[(current % #scales) + 1]
        local saved, saveError = common.saveConfig(config)
        if not saved then
            config.monitorScale[payload] = oldScale
            statusMessage = "Could not save display scale: " .. tostring(saveError)
            addActivity(statusMessage, colors.red)
            return
        end
        monitorRuntime[payload] = nil
        refreshDisplayMonitors(payload)
        statusMessage = payload .. " scale: " .. tostring(config.monitorScale[payload])
    elseif action == "display_next_primary" then
        local names = display.sortMonitorNames(common.findPeripheralNames("monitor"))
        if #names > 1 then
            local current = 1
            for index, name in ipairs(names) do
                if name == config.primaryMonitor then
                    current = index
                    break
                end
            end
            local oldPrimary = config.primaryMonitor
            local newPrimary = names[(current % #names) + 1]
            local oldPrimaryRole = oldPrimary and config.monitors[oldPrimary] or nil
            local newPrimaryRole = config.monitors[newPrimary]
            if oldPrimary and oldPrimary ~= newPrimary then
                config.monitors[oldPrimary] = "status"
            end
            config.primaryMonitor = newPrimary
            config.monitors[newPrimary] = "host"
            local saved, saveError = common.saveConfig(config)
            if not saved then
                config.primaryMonitor = oldPrimary
                if oldPrimary then
                    config.monitors[oldPrimary] = oldPrimaryRole
                end
                config.monitors[newPrimary] = newPrimaryRole
                statusMessage = "Could not save main monitor: " .. tostring(saveError)
                addActivity(statusMessage, colors.red)
                return
            end
            monitorRuntime = {}
            refreshDisplayMonitors()
            statusMessage = "Main monitor: " .. newPrimary
        end
    end
end

local function handleTouch(displayName, x, y)
    for _, box in ipairs(hitboxes[displayName] or {}) do
        if x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2 then
            performAction(box.key, box.payload)
            return
        end
    end
end

local initialSaved, initialError = persist(true)
if not initialSaved then
    state.paused = true
    statusMessage = "Initial save failed: " .. tostring(initialError)
    addActivity(statusMessage, colors.red)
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
            backupStatusCheckedAt = -100
            statusMessage = "Mirrored " .. tostring(result.mirrored) .. " backup disk(s)"
            if #(result.mirrorErrors or {}) > 0 then
                addActivity("Backup mirror completed with errors", colors.red)
            end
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
            performAction("request_pause")
        elseif event[2] == keys.s then
            performAction("save")
        elseif event[2] == keys.u then
            performAction("request_update")
        elseif event[2] == keys.q then
            performAction("request_shutdown")
        end
    elseif event[1] == "terminate" then
        running = false
    elseif event[1] == "peripheral" or event[1] == "peripheral_detach" then
        backupStatusCheckedAt = -100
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
print(shutdownSaved and "HTP Network host stopped and saved." or ("Host stopped; final save failed: " .. tostring(shutdownError)))
if configureAfterExit then
    shell.run("/hacker_net/configure.lua", "host")
    sleep(0.5)
    os.reboot()
elseif rebootAfterExit then
    sleep(0.5)
    os.reboot()
end
