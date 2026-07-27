local common = dofile("/hacker_net/lib/common.lua")
local updater = dofile("/hacker_net/lib/updater.lua")
local version = dofile("/hacker_net/version.lua")

local config, configError = common.loadConfig()
if not config or config.role ~= "client" then
    printError("This computer is not configured as a Hacker Net client.")
    print(configError or "Run /hacker_net/configure.lua client")
    return
end

local modemNames = common.openAllModems()
if #modemNames == 0 then
    printError("Attach an Ender Modem or Wireless Modem before starting Hacker Net.")
    return
end

local nativeTerm = term.current()
local serverId = tonumber(config.hostId)
local sessionToken
local account
local leaderboard = {}
local server = {}
local connected = false
local lastHostSeen = -100
local page = "main"
local corePage = 1
local notice = "Searching for " .. (config.hostname or common.DEFAULT_HOSTNAME)
local noticeColor = colors.lightGray
local hitboxes = {}
local pending = {}
local pendingCount = 0
local running = true
local rebootAfterExit = false
local configureAfterExit = false
local buyAmount = 1
local startupStage = "OPENING MODEMS"

local PAGE_ORDER = { "main", "cores", "power", "rank", "net" }
local PAGE_LABELS = {
    main = "HACK",
    cores = "CORES",
    power = "POWER",
    rank = "RANK",
    net = "NET",
}

local function isPlayable()
    return connected and account ~= nil and not server.paused
end

local function setNotice(message, color)
    notice = tostring(message or "")
    noticeColor = color or colors.lightGray
end

local function discoverHost()
    setNotice("Scanning Rednet for host...", colors.cyan)
    startupStage = "DISCOVERING HOST"
    local found = rednet.lookup(common.PROTOCOL, config.hostname or common.DEFAULT_HOSTNAME)
    if type(found) == "number" then
        if config.hostPinned and config.hostId and found ~= config.hostId then
            serverId = config.hostId
            setNotice("Different host rejected; pinned to #" .. tostring(config.hostId), colors.red)
            return true
        end
        serverId = found
        if config.hostId ~= found then
            config.hostId = found
        end
        config.hostPinned = true
        common.saveConfig(config)
        return true
    end
    serverId = nil
    setNotice("Host is offline or out of modem range", colors.red)
    return false
end

local function send(kind, payload, allowOffline)
    if not serverId and not discoverHost() then
        return nil
    end
    if not allowOffline and not connected then
        setNotice("Waiting for the host", colors.red)
        return nil
    end
    if pendingCount >= 32 then
        setNotice("Waiting for confirmed clicks...", colors.orange)
        return nil
    end

    local requestId = common.nextRequestId()
    local sent = rednet.send(serverId, common.packet(kind, payload, requestId, sessionToken), common.PROTOCOL)
    if not sent then
        connected = false
        setNotice("Could not send to host", colors.red)
        return nil
    end
    pending[requestId] = os.clock()
    pendingCount = pendingCount + 1
    return requestId
end

local function hello()
    if not serverId and not discoverHost() then
        return
    end
    send("hello", {
        displayName = config.playerName,
        clientVersion = version.version,
    }, true)
end

local function clearPending(requestId)
    if requestId and pending[requestId] then
        pending[requestId] = nil
        pendingCount = math.max(0, pendingCount - 1)
    end
end

local function expirePending()
    local now = os.clock()
    for requestId, sentAt in pairs(pending) do
        if now - sentAt > 10 then
            pending[requestId] = nil
            pendingCount = math.max(0, pendingCount - 1)
        end
    end
end

local function handleMessage(senderId, message, protocol)
    if protocol ~= common.PROTOCOL or not common.isPacket(message) then
        return
    end
    if serverId and senderId ~= serverId then
        return
    end

    serverId = senderId
    if config.hostId ~= senderId then
        if config.hostPinned and config.hostId then
            return
        end
        config.hostId = senderId
        config.hostPinned = true
        common.saveConfig(config)
    end
    connected = true
    lastHostSeen = os.clock()
    clearPending(message.requestId)

    if message.kind == "snapshot" then
        sessionToken = message.payload.sessionToken or sessionToken
        startupStage = "NETWORK READY"
        account = message.payload.account or account
        leaderboard = message.payload.leaderboard or leaderboard
        server = message.payload.server or server
        if message.payload.notice then
            setNotice(message.payload.notice, colors.lime)
        elseif server.paused then
            setNotice("Host paused the network", colors.orange)
        else
            setNotice("Synced with host #" .. tostring(senderId), colors.lime)
        end
    elseif message.kind == "error" then
        server = message.payload.server or server
        setNotice(message.payload.message or "Host rejected the request", colors.red)
        if tostring(message.payload.message or ""):find("Session expired", 1, true) then
            sessionToken = nil
            hello()
        end
    end
end

local function colorByName(name, fallback)
    return colors[name] or fallback or colors.white
end

local function setHitbox(display, key, x1, y1, x2, y2, payload)
    hitboxes[display] = hitboxes[display] or {}
    hitboxes[display][#hitboxes[display] + 1] = {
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
    if maximum then
        text = tostring(text):sub(1, maximum)
    end
    target.write(tostring(text))
end

local function button(target, display, key, x1, y1, x2, y2, label, background, enabled, payload)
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
        setHitbox(display, key, x1, y1, x2, y2, payload)
    end
end

local function baseScreen(target, title)
    local width, height = target.getSize()
    target.setBackgroundColor(colors.black)
    target.setTextColor(colors.white)
    target.clear()
    paintutils.drawFilledBox(1, 1, width, 1, colors.blue)
    writeAt(target, 2, 1, ("HACKER NET // " .. title):sub(1, math.max(1, width - 2)), colors.cyan, colors.blue)
    for y = 3, height - 1, 4 do
        writeAt(target, 1, y, string.rep(".", width), colors.gray, colors.black)
    end
    return width, height
end

local function drawNavigation(target, display, width, height)
    local y = height
    local each = math.max(4, math.floor(width / #PAGE_ORDER))
    for index, pageName in ipairs(PAGE_ORDER) do
        local x1 = (index - 1) * each + 1
        local x2 = index == #PAGE_ORDER and width or math.min(width, x1 + each - 1)
        local active = page == pageName
        button(
            target,
            display,
            "page",
            x1,
            y,
            x2,
            y,
            width < 35 and PAGE_LABELS[pageName]:sub(1, 1) or PAGE_LABELS[pageName],
            active and colors.cyan or colors.blue,
            true,
            pageName
        )
    end
end

local function drawNoAccount(target, display, title)
    local width, height = baseScreen(target, title)
    local line = serverId and "INITIALIZING NETWORK..." or "HOST OFFLINE"
    writeAt(target, math.max(2, math.floor((width - #line) / 2)), math.floor(height / 2), line, serverId and colors.orange or colors.red)
    writeAt(target, 2, math.floor(height / 2) + 1, "> " .. startupStage, colors.cyan, colors.black, width - 3)
    writeAt(target, 2, math.floor(height / 2) + 2, notice, noticeColor, colors.black, width - 3)
    drawNavigation(target, display, width, height)
end

local function drawMain(target, display)
    if not account then
        drawNoAccount(target, display, "ACCESS TERMINAL")
        return
    end
    local width, height = baseScreen(target, "ACCESS TERMINAL")
    if width < 26 or height < 13 then
        writeAt(target, 2, 3, "Screen too small", colors.red)
        return
    end

    local status = not connected and "HOST OFFLINE"
        or server.paused and "NETWORK PAUSED"
        or "LINK ONLINE"
    local statusColor = not connected and colors.red
        or server.paused and colors.orange
        or colors.lime

    writeAt(target, 2, 3, account.displayName .. " [" .. account.rank .. "]", colors.cyan, colors.black, width - 3)
    local statusX = math.max(2, width - #status - 1)
    writeAt(target, statusX, 3, status, statusColor)
    writeAt(target, 2, 5, "DATA", colors.lightGray)
    writeAt(target, 8, 5, common.formatNumber(account.data), colors.white)
    local rate = common.formatNumber(account.coreRate) .. "/s"
    writeAt(target, math.max(2, width - #rate - 1), 5, rate, colors.cyan)

    local top = 7
    local bottom = math.max(top + 2, height - 4)
    local enabled = isPlayable()
    local label = not connected and "HOST OFFLINE"
        or server.paused and "HOST PAUSED"
        or "EXECUTE HACK  +" .. common.formatNumber(account.clickValue)
    button(target, display, "click", 4, top, width - 3, bottom, label, colors.cyan, enabled)

    writeAt(target, 2, height - 2, notice, noticeColor, colors.black, width - 3)
    drawNavigation(target, display, width, height)
end

local function drawCores(target, display)
    if not account then
        drawNoAccount(target, display, "CORE MARKET")
        return
    end
    local width, height = baseScreen(target, "CORE MARKET")
    local rowsAvailable = math.max(1, height - 5)
    local perPage = rowsAvailable
    local cores = account.cores or {}
    local maxPage = math.max(1, math.ceil(#cores / perPage))
    corePage = common.clamp(corePage, 1, maxPage)
    local first = (corePage - 1) * perPage + 1
    local last = math.min(#cores, first + perPage - 1)

    writeAt(target, 2, 2, "Output: " .. common.formatNumber(account.coreRate) .. "/s", colors.cyan, colors.black, math.max(1, width - 14))
    button(target, display, "buy_amount", math.max(2, width - 11), 2, width - 1, 2, "BUY " .. tostring(buyAmount):upper(), colors.purple, true)
    local y = 3
    for index = first, last do
        local core = cores[index]
        local owned = "x" .. tostring(core.owned)
        writeAt(target, 2, y, core.name, colorByName(core.color, colors.white), colors.black, math.max(1, width - 20))
        writeAt(target, math.max(2, width - #owned - 12), y, owned, colors.lightGray)

        if core.unlocked then
            local price = common.formatNumber(core.cost)
            button(
                target,
                display,
                "buy_core",
                math.max(3, width - #price - 7),
                y,
                width - 1,
                y,
                "BUY " .. price,
                colors.lime,
                isPlayable(),
                core.id
            )
        else
            local unlock = "LOCK " .. common.formatNumber(core.unlock)
            writeAt(target, math.max(2, width - #unlock - 1), y, unlock, colors.gray)
        end
        y = y + 1
    end

    if maxPage > 1 then
        button(target, display, "core_prev", 2, height - 1, 8, height - 1, "< PREV", colors.blue, corePage > 1)
        writeAt(target, math.floor(width / 2) - 2, height - 1, corePage .. "/" .. maxPage, colors.lightGray)
        button(target, display, "core_next", width - 7, height - 1, width - 1, height - 1, "NEXT >", colors.blue, corePage < maxPage)
    else
        writeAt(target, 2, height - 1, notice, noticeColor, colors.black, width - 3)
    end
    drawNavigation(target, display, width, height)
end

local function drawPower(target, display)
    if not account then
        drawNoAccount(target, display, "UPGRADES")
        return
    end
    local width, height = baseScreen(target, "UPGRADES")
    writeAt(target, 2, 3, "CLICK PAYLOAD", colors.cyan)
    writeAt(target, 2, 4, "Level " .. account.clickLevel .. "  |  +" .. common.formatNumber(account.clickValue) .. " per hack", colors.lightGray)
    button(
        target,
        display,
        "buy_upgrade",
        2,
        6,
        width - 1,
        7,
        "UPGRADE  " .. common.formatNumber(account.clickUpgradeCost),
        colors.lime,
        isPlayable(),
        "click"
    )

    writeAt(target, 2, 9, "CORE OVERCLOCK", colors.cyan)
    writeAt(target, 2, 10, "Level " .. account.overclockLevel .. "  |  x" .. tostring(account.overclockMultiplier), colors.lightGray)
    if height >= 14 then
        button(
            target,
            display,
            "buy_upgrade",
            2,
            12,
            width - 1,
            13,
            "OVERCLOCK  " .. common.formatNumber(account.overclockCost),
            colors.orange,
            isPlayable(),
            "overclock"
        )
    end
    writeAt(target, 2, height - 2, notice, noticeColor, colors.black, width - 3)
    drawNavigation(target, display, width, height)
end

local function drawLeaderboard(target, display)
    local width, height = baseScreen(target, "GLOBAL RANK")
    local maxRows = math.max(1, height - 4)
    for index = 1, math.min(#leaderboard, maxRows) do
        local row = leaderboard[index]
        local y = index + 2
        local name = index .. ". " .. tostring(row.name)
        writeAt(target, 2, y, name, index == 1 and colors.yellow or colors.cyan, colors.black, math.max(1, width - 15))
        local amount = common.formatNumber(row.lifetimeData)
        writeAt(target, math.max(2, width - #amount - 1), y, amount, colors.white)
    end
    if #leaderboard == 0 then
        writeAt(target, 2, 4, connected and "No ranked nodes yet" or "Host offline", connected and colors.lightGray or colors.red)
    end
    drawNavigation(target, display, width, height)
end

local function drawStats(target, display)
    if not account then
        drawNoAccount(target, display, "NODE STATS")
        return
    end
    local width, height = baseScreen(target, "NODE STATS")
    local lines = {
        { "OPERATOR", account.displayName },
        { "ACCOUNT", account.id or "PENDING" },
        { "COMPUTER", "#" .. tostring(os.getComputerID()) },
        { "RANK", account.rank },
        { "CURRENT DATA", common.formatNumber(account.data) },
        { "LIFETIME DATA", common.formatNumber(account.lifetimeData) },
        { "TOTAL CLICKS", common.formatNumber(account.totalClicks) },
        { "CLICK POWER", common.formatNumber(account.clickValue) },
        { "CORE OUTPUT", common.formatNumber(account.coreRate) .. "/s" },
        { "OVERCLOCK", "x" .. tostring(account.overclockMultiplier) },
    }
    for index, row in ipairs(lines) do
        local y = index + 2
        if y < height then
            writeAt(target, 2, y, row[1], colors.cyan, colors.black, math.max(1, math.floor(width / 2) - 1))
            writeAt(target, math.floor(width / 2), y, row[2], colors.white, colors.black, math.max(1, math.ceil(width / 2) - 1))
        end
    end
    drawNavigation(target, display, width, height)
end

local function drawNetwork(target, display)
    local width, height = baseScreen(target, "NETWORK")
    local status = connected and (server.paused and "PAUSED" or "ONLINE") or "OFFLINE"
    local statusColor = not connected and colors.red or server.paused and colors.orange or colors.lime
    local lines = {
        { "STATUS", status, statusColor },
        { "ACCOUNT", account and account.id or "PENDING", colors.white },
        { "COMPUTER", "#" .. tostring(os.getComputerID()), colors.white },
        { "HOST", serverId and ("#" .. serverId) or "NOT FOUND", colors.white },
        { "SERVER", server.name or config.hostname, colors.white },
        { "PLAYERS", tostring(server.accounts or 0), colors.white },
        { "ACTIVE", tostring(server.activeClients or 0), colors.white },
        { "SAVES", tostring(server.saveCounter or 0), colors.white },
        { "BACKUP DISKS", tostring(server.backupDisks or 0), colors.white },
        { "VERSION", version.version, colors.white },
    }
    for index, row in ipairs(lines) do
        local y = index + 2
        if y < height - 4 then
            writeAt(target, 2, y, row[1], colors.cyan)
            writeAt(target, math.max(13, math.floor(width / 2)), y, row[2], row[3], colors.black, math.max(1, math.ceil(width / 2) - 1))
        end
    end

    local buttonY = math.max(4, height - 4)
    local buttonBottom = math.min(height - 2, buttonY + 2)
    local each = math.floor((width - 4) / 3)
    button(target, display, "reconnect", 2, buttonY, 1 + each, buttonBottom, "RECONNECT", colors.lightBlue, true)
    button(target, display, "configure", 3 + each, buttonY, 2 + each * 2, buttonBottom, "MONITORS", colors.purple, true)
    button(target, display, "update", 4 + each * 2, buttonY, width - 1, buttonBottom, "UPDATE", colors.cyan, true)
    drawNavigation(target, display, width, height)
end

local function drawRole(target, display, role)
    if role == "leaderboard" then
        drawLeaderboard(target, display)
    elseif role == "cores" then
        drawCores(target, display)
    elseif role == "stats" then
        drawStats(target, display)
    elseif role == "status" then
        drawNetwork(target, display)
    elseif page == "cores" then
        drawCores(target, display)
    elseif page == "power" then
        drawPower(target, display)
    elseif page == "rank" then
        drawLeaderboard(target, display)
    elseif page == "net" then
        drawNetwork(target, display)
    else
        drawMain(target, display)
    end
end

local function renderOn(target, name, role)
    local previous = term.redirect(target)
    local ok, err = pcall(drawRole, target, name, role)
    term.redirect(previous)
    if not ok then
        setNotice("Render error on " .. name .. ": " .. tostring(err), colors.red)
    end
end

local function activeMonitorCount()
    local count = 0
    for name, role in pairs(config.monitors or {}) do
        if role ~= "off" and peripheral.getType(name) == "monitor" then
            count = count + 1
        end
    end
    return count
end

local function renderTerminalStatus(monitorCount)
    local width, height = nativeTerm.getSize()
    local status = connected and (server.paused and "PAUSED" or "ONLINE") or "OFFLINE"
    local statusColor = not connected and colors.red or server.paused and colors.orange or colors.lime

    nativeTerm.setBackgroundColor(colors.black)
    nativeTerm.setTextColor(colors.white)
    nativeTerm.clear()
    writeAt(nativeTerm, 1, 1, string.rep(" ", width), colors.white, colors.blue)
    writeAt(nativeTerm, 2, 1, "HACKER NET // CLIENT", colors.cyan, colors.blue, math.max(1, width - 2))
    writeAt(nativeTerm, 2, 3, "STATUS", colors.cyan)
    writeAt(nativeTerm, 13, 3, status, statusColor, colors.black, math.max(1, width - 13))
    writeAt(nativeTerm, 2, 4, "COMPUTER", colors.cyan)
    writeAt(nativeTerm, 13, 4, "#" .. tostring(os.getComputerID()), colors.white, colors.black, math.max(1, width - 13))
    writeAt(nativeTerm, 2, 5, "HOST", colors.cyan)
    writeAt(nativeTerm, 13, 5, serverId and ("#" .. tostring(serverId)) or "SEARCHING", colors.white, colors.black, math.max(1, width - 13))
    writeAt(nativeTerm, 2, 6, "MONITORS", colors.cyan)
    writeAt(nativeTerm, 13, 6, tostring(monitorCount) .. " ACTIVE", colors.white, colors.black, math.max(1, width - 13))
    if height >= 8 then
        writeAt(nativeTerm, 2, 8, "Game UI is running on the monitor.", colors.lightGray, colors.black, math.max(1, width - 2))
    end
    if height >= 10 then
        writeAt(nativeTerm, 2, 10, "M monitors  U update  Q exit", colors.cyan, colors.black, math.max(1, width - 2))
    end
end

local function renderAll()
    hitboxes = {}
    local monitorCount = activeMonitorCount()
    if common.terminalUsesGameScreen(monitorCount, config.terminalMirrorConfigured, config.useTerminal) then
        renderOn(nativeTerm, "__terminal", "mirror")
    else
        renderTerminalStatus(monitorCount)
    end

    for name, role in pairs(config.monitors or {}) do
        if role ~= "off" and peripheral.getType(name) == "monitor" then
            local monitor = peripheral.wrap(name)
            pcall(monitor.setTextScale, (config.monitorScale or {})[name] or 0.5)
            renderOn(monitor, name, role)
        end
    end
end

local function installUpdate()
    setNotice("Downloading update...", colors.cyan)
    renderAll()
    local ok, err = updater.install("client")
    if ok then
        setNotice("Update installed. Rebooting...", colors.lime)
        rebootAfterExit = true
        running = false
    else
        setNotice("Update failed: " .. tostring(err), colors.red)
    end
end

local function performAction(key, payload)
    if key == "page" then
        page = payload
    elseif key == "click" then
        if isPlayable() then
            send("click", {})
        end
    elseif key == "buy_core" then
        if isPlayable() then
            send("buy_core", { coreId = payload, amount = buyAmount })
        end
    elseif key == "buy_amount" then
        buyAmount = buyAmount == 1 and 10 or buyAmount == 10 and "max" or 1
    elseif key == "buy_upgrade" then
        if isPlayable() then
            send("buy_upgrade", { upgradeId = payload })
        end
    elseif key == "core_prev" then
        corePage = math.max(1, corePage - 1)
    elseif key == "core_next" then
        corePage = corePage + 1
    elseif key == "reconnect" then
        connected = false
        sessionToken = nil
        serverId = config.hostId
        hello()
    elseif key == "configure" then
        configureAfterExit = true
        running = false
    elseif key == "update" then
        installUpdate()
    end
end

local function handleTouch(display, x, y)
    for _, box in ipairs(hitboxes[display] or {}) do
        if x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2 then
            performAction(box.key, box.payload)
            return
        end
    end
end

hello()
local heartbeatTimer = os.startTimer(2)
local renderTimer = os.startTimer(0.25)
renderAll()

while running do
    local event = { os.pullEventRaw() }
    if event[1] == "rednet_message" then
        handleMessage(event[2], event[3], event[4])
        renderAll()
    elseif event[1] == "timer" and event[2] == heartbeatTimer then
        expirePending()
        local silence = os.clock() - lastHostSeen
        if silence > 6 then
            if connected then
                setNotice("Host heartbeat lost", colors.red)
            end
            connected = false
        end
        if silence > 10 then
            serverId = nil
        end
        hello()
        heartbeatTimer = os.startTimer(2)
    elseif event[1] == "timer" and event[2] == renderTimer then
        renderAll()
        renderTimer = os.startTimer(0.25)
    elseif event[1] == "monitor_touch" then
        handleTouch(event[2], event[3], event[4])
        renderAll()
    elseif event[1] == "mouse_click"
        and common.terminalUsesGameScreen(activeMonitorCount(), config.terminalMirrorConfigured, config.useTerminal) then
        handleTouch("__terminal", event[3], event[4])
        renderAll()
    elseif event[1] == "key" then
        local key = event[2]
        if key == keys.one then
            page = "main"
        elseif key == keys.two then
            page = "cores"
        elseif key == keys.three then
            page = "power"
        elseif key == keys.four then
            page = "rank"
        elseif key == keys.five then
            page = "net"
        elseif key == keys.space or key == keys.enter then
            performAction("click")
        elseif key == keys.r then
            performAction("reconnect")
        elseif key == keys.m then
            performAction("configure")
        elseif key == keys.u then
            performAction("update")
        elseif key == keys.q then
            running = false
        end
        renderAll()
    elseif event[1] == "terminate" then
        running = false
    elseif event[1] == "peripheral" or event[1] == "peripheral_detach" or event[1] == "monitor_resize" then
        renderAll()
    end
end

nativeTerm.setBackgroundColor(colors.black)
nativeTerm.setTextColor(colors.white)
nativeTerm.clear()
nativeTerm.setCursorPos(1, 1)

if configureAfterExit then
    shell.run("/hacker_net/configure.lua", "client")
    sleep(0.5)
    os.reboot()
elseif rebootAfterExit then
    sleep(0.5)
    os.reboot()
else
    print("Hacker Net client closed.")
end
