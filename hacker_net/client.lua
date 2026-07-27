local common = dofile("/hacker_net/lib/common.lua")
local displayUtil = dofile("/hacker_net/lib/display.lua")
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
local banner
local hitboxes = {}
local pending = {}
local pendingCount = 0
local monitorRuntime = {}
local displayMonitors = {}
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

local function showBanner(title, detail, color, seconds)
    banner = {
        title = tostring(title or "NOTICE"),
        detail = tostring(detail or ""),
        color = color or colors.cyan,
        expiresAt = os.clock() + (tonumber(seconds) or 4),
    }
end

local function activeBanner()
    if banner and os.clock() >= banner.expiresAt then
        banner = nil
    end
    return banner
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
    pending[requestId] = {
        sentAt = os.clock(),
        kind = kind,
        payload = payload,
    }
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

local function heartbeat()
    if connected and sessionToken then
        send("sync", { clientVersion = version.version })
    else
        hello()
    end
end

local function clearPending(requestId)
    if requestId and pending[requestId] then
        local entry = pending[requestId]
        pending[requestId] = nil
        pendingCount = math.max(0, pendingCount - 1)
        return entry
    end
end

local function expirePending()
    local now = os.clock()
    for requestId, entry in pairs(pending) do
        local sentAt = type(entry) == "table" and entry.sentAt or entry
        if now - (tonumber(sentAt) or now) > 10 then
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
    local request = clearPending(message.requestId)
    local confirmedRequestIds = type(message.payload.confirmedRequestIds) == "table"
        and message.payload.confirmedRequestIds or {}
    for _, confirmedRequestId in ipairs(confirmedRequestIds) do
        if confirmedRequestId ~= message.requestId then
            clearPending(confirmedRequestId)
        end
    end

    if message.kind == "snapshot" then
        sessionToken = message.payload.sessionToken or sessionToken
        startupStage = "NETWORK READY"
        account = message.payload.account or account
        leaderboard = message.payload.leaderboard or leaderboard
        server = message.payload.server or server
        if message.payload.notice then
            if request and (request.kind == "buy_core" or request.kind == "buy_upgrade") then
                local details = message.payload.details or {}
                local detail = message.payload.notice
                if details.balance ~= nil then
                    detail = detail .. "  |  BALANCE " .. common.formatNumber(details.balance)
                end
                showBanner("PURCHASE COMPLETE", detail, colors.lime, 3.5)
            elseif request and request.kind == "click" then
                setNotice(message.payload.notice, colors.lime)
            elseif request and request.kind == "hello" then
                setNotice("Secure link established with host #" .. tostring(senderId), colors.lime)
            else
                setNotice(message.payload.notice, colors.lime)
            end
        elseif server.paused then
            setNotice("Host paused the network", colors.orange)
        end
    elseif message.kind == "error" then
        server = message.payload.server or server
        local errorMessage = message.payload.message or "Host rejected the request"
        local details = message.payload.details or {}
        if details.code == "not_enough_data" then
            showBanner(
                "NOT ENOUGH DATA",
                "NEED " .. common.formatNumber(details.need)
                    .. "  |  BALANCE " .. common.formatNumber(details.balance)
                    .. "  |  SHORT " .. common.formatNumber(details.short),
                colors.red,
                4
            )
        elseif details.code == "core_locked" then
            showBanner(
                "CORE LOCKED",
                "EARN " .. common.formatNumber(details.short) .. " MORE LIFETIME DATA",
                colors.gray,
                4
            )
        elseif request and (request.kind == "buy_core" or request.kind == "buy_upgrade") then
            showBanner("PURCHASE REJECTED", errorMessage, colors.red, 4)
        else
            setNotice(errorMessage, colors.red)
        end
        if tostring(errorMessage):find("Session expired", 1, true) then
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
        setHitbox(display, key, x1, y1, x2, y2, payload)
    end
end

local function centeredX(width, text)
    return math.max(1, math.floor((width - #tostring(text)) / 2) + 1)
end

local function connectionStatus()
    if not connected then
        return "OFFLINE", colors.red
    elseif server.paused then
        return "PAUSED", colors.orange
    end
    return "ONLINE #" .. tostring(serverId or "?"), colors.lime
end

local function navigationTop(height)
    return height >= 16 and height - 2 or height
end

local function baseScreen(target, title, showBalance)
    local width, height = target.getSize()
    target.setBackgroundColor(colors.black)
    target.setTextColor(colors.white)
    target.clear()
    paintutils.drawFilledBox(1, 1, width, 1, colors.blue)
    local status, statusColor = connectionStatus()
    local header = "HACKER NET // " .. title
    local statusX = math.max(2, width - #status)
    writeAt(target, 2, 1, header, colors.cyan, colors.blue, math.max(1, statusX - 3))
    writeAt(target, statusX, 1, status, statusColor, colors.blue, math.max(1, width - statusX + 1))

    if height >= 3 then
        local subtitle = account and (account.displayName .. "  [" .. account.rank .. "]") or "SECURE NETWORK TERMINAL"
        local balanceText = showBalance and account and ("DATA " .. common.formatNumber(account.data)) or nil
        local balanceX = balanceText and math.max(2, width - #balanceText) or width
        writeAt(target, 2, 2, subtitle, colors.lightGray, colors.black, math.max(1, balanceX - 3))
        if showBalance and account then
            writeAt(
                target,
                balanceX,
                2,
                balanceText,
                colors.white,
                colors.black,
                math.max(1, width - 1)
            )
        end
        writeAt(target, 1, 3, string.rep("-", width), colors.gray, colors.black)
    end
    return width, height, math.min(height, 4), math.max(4, navigationTop(height) - 1)
end

local function drawNavigation(target, display, width, height)
    local y1 = navigationTop(height)
    local y2 = height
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
            y1,
            x2,
            y2,
            width < 35 and PAGE_LABELS[pageName]:sub(1, 1) or PAGE_LABELS[pageName],
            active and colors.cyan or colors.blue,
            true,
            pageName
        )
    end
end

local function drawBanner(target, width, height)
    local current = activeBanner()
    if not current or height < 7 then
        return
    end
    local navTop = navigationTop(height)
    local y1 = common.clamp(math.floor(height / 2) - 1, 3, math.max(3, navTop - 3))
    local y2 = math.min(navTop - 1, y1 + 2)
    local foreground = current.color == colors.gray and colors.white or colors.black
    paintutils.drawFilledBox(1, y1, width, y2, current.color)
    writeAt(
        target,
        centeredX(width, current.title),
        y1,
        current.title,
        foreground,
        current.color,
        width
    )
    if y2 > y1 then
        local detail = current.detail
        local lines = {}
        while detail ~= "" and #lines < (y2 - y1) do
            local line = detail:sub(1, width)
            if #detail > width then
                local splitAt
                for index = #line, 1, -1 do
                    local character = line:sub(index, index)
                    if character == " " or character == "|" then
                        splitAt = index
                        break
                    end
                end
                if splitAt and splitAt > math.floor(width / 2) then
                    line = detail:sub(1, splitAt)
                    detail = detail:sub(splitAt + 1)
                else
                    detail = detail:sub(width + 1)
                end
            else
                detail = ""
            end
            line = line:gsub("^%s+", ""):gsub("%s+$", "")
            lines[#lines + 1] = line
        end
        local firstRow = y1 + 1
        for index, line in ipairs(lines) do
            writeAt(
                target,
                centeredX(width, line),
                firstRow + index - 1,
                line,
                foreground,
                current.color,
                width
            )
        end
    end
end

local function finishScreen(target, display, width, height)
    drawNavigation(target, display, width, height)
    drawBanner(target, width, height)
end

local function drawNoAccount(target, display, title)
    local width, height, top, bottom = baseScreen(target, title, false)
    local line = serverId and "INITIALIZING NETWORK..." or "HOST OFFLINE"
    local middle = common.clamp(math.floor((top + bottom) / 2), top, bottom)
    writeAt(target, centeredX(width, line), middle, line, serverId and colors.orange or colors.red)
    if middle + 1 <= bottom then
        writeAt(target, 2, middle + 1, "> " .. startupStage, colors.cyan, colors.black, width - 3)
    end
    if middle + 2 <= bottom then
        writeAt(target, 2, middle + 2, notice, noticeColor, colors.black, width - 3)
    end
    finishScreen(target, display, width, height)
end

local function drawMain(target, display)
    if not account then
        drawNoAccount(target, display, "ACCESS TERMINAL")
        return
    end
    local width, height, top, bottom = baseScreen(target, "ACCESS TERMINAL", true)
    local rate = common.formatNumber(account.coreRate) .. "/s"
    writeAt(target, 2, top, "CLICK +" .. common.formatNumber(account.clickValue), colors.cyan, colors.black, width - 3)
    writeAt(target, math.max(2, width - #rate), top, rate, colors.cyan)
    if top + 1 <= bottom then
        writeAt(
            target,
            2,
            top + 1,
            "CORE OUTPUT  " .. common.formatNumber(account.coreRate) .. " DATA/S",
            colors.lightGray,
            colors.black,
            width - 3
        )
    end

    local enabled = isPlayable()
    local label = not connected and "HOST OFFLINE"
        or server.paused and "HOST PAUSED"
        or "EXECUTE HACK  +" .. common.formatNumber(account.clickValue)
    local buttonTop = math.min(bottom, top + 3)
    local buttonBottom = math.max(buttonTop, bottom - 1)
    button(target, display, "click", 3, buttonTop, width - 2, buttonBottom, label, colors.cyan, enabled)

    if bottom >= top then
        writeAt(target, 2, bottom, notice, noticeColor, colors.black, width - 3)
    end
    finishScreen(target, display, width, height)
end

local function drawCores(target, display)
    if not account then
        drawNoAccount(target, display, "CORE MARKET")
        return
    end
    local width, height, top, bottom = baseScreen(target, "CORE MARKET", true)
    local cores = account.cores or {}
    local cardRows = height >= 18 and 3 or 2
    local listTop = math.min(bottom, top + 2)
    local listBottom = math.max(listTop, bottom - 1)
    local perPage = math.max(1, math.floor((listBottom - listTop + 1) / cardRows))
    local maxPage = math.max(1, math.ceil(#cores / perPage))
    corePage = common.clamp(corePage, 1, maxPage)
    local first = (corePage - 1) * perPage + 1
    local last = math.min(#cores, first + perPage - 1)

    writeAt(
        target,
        2,
        top,
        "OUTPUT " .. common.formatNumber(account.coreRate) .. " DATA/S",
        colors.cyan,
        colors.black,
        math.max(1, width - 15)
    )
    button(
        target,
        display,
        "buy_amount",
        math.max(2, width - 13),
        top,
        width - 1,
        top,
        "AMOUNT " .. tostring(buyAmount):upper(),
        colors.purple,
        true
    )

    local y = listTop
    for index = first, last do
        local core = cores[index]
        local owned = "x" .. tostring(core.owned)
        local rate = "+" .. common.formatNumber(core.rate) .. "/S EACH"
        writeAt(
            target,
            2,
            y,
            core.name,
            colorByName(core.color, colors.white),
            colors.black,
            math.max(1, width - #owned - 4)
        )
        writeAt(target, math.max(2, width - #owned), y, owned, colors.lightGray)
        if cardRows == 3 and y + 1 <= listBottom then
            writeAt(target, 3, y + 1, rate, colors.lightGray, colors.black, width - 4)
        end

        local quote = displayUtil.coreQuote(core, buyAmount, account.data, isPlayable())
        local background = quote.state == "affordable" and colors.lime
            or quote.state == "short" and colors.red
            or colors.gray
        local label
        if quote.state == "offline" then
            label = "HOST OFFLINE"
        elseif quote.state == "locked" then
            label = "LOCKED | LIFETIME " .. common.formatNumber(core.unlock)
        elseif buyAmount == "max" and quote.quantity > 0 then
            label = "BUY MAX x" .. tostring(quote.quantity) .. " | " .. common.formatNumber(quote.cost)
        elseif quote.state == "short" and width >= 38 then
            label = "NEED " .. common.formatNumber(quote.cost) .. " | SHORT " .. common.formatNumber(quote.short)
        else
            label = "BUY " .. tostring(buyAmount):upper() .. " | " .. common.formatNumber(quote.cost)
        end
        local purchaseY = math.min(listBottom, y + cardRows - 1)
        button(
            target,
            display,
            "buy_core",
            2,
            purchaseY,
            width - 1,
            purchaseY,
            label,
            background,
            isPlayable() and core.unlocked == true,
            core.id
        )
        y = y + cardRows
    end

    if maxPage > 1 and bottom >= top then
        button(target, display, "core_prev", 2, bottom, 9, bottom, "< PREV", colors.blue, corePage > 1)
        local pageText = "PAGE " .. corePage .. "/" .. maxPage
        writeAt(target, centeredX(width, pageText), bottom, pageText, colors.lightGray)
        button(target, display, "core_next", width - 8, bottom, width - 1, bottom, "NEXT >", colors.blue, corePage < maxPage)
    else
        writeAt(target, 2, bottom, notice, noticeColor, colors.black, width - 3)
    end
    finishScreen(target, display, width, height)
end

local function drawPower(target, display)
    if not account then
        drawNoAccount(target, display, "UPGRADES")
        return
    end
    local width, height, top, bottom = baseScreen(target, "UPGRADES", true)
    local available = math.max(2, bottom - top + 1)
    local gap = available >= 10 and 1 or 0
    local firstHeight = math.max(2, math.floor((available - gap) / 2))
    local firstBottom = math.min(bottom, top + firstHeight - 1)
    local secondTop = math.min(bottom, firstBottom + gap + 1)

    local function upgradeCard(y1, y2, title, description, cost, upgradeId)
        paintutils.drawFilledBox(2, y1, width - 1, y1, colors.blue)
        writeAt(target, 3, y1, title, colors.cyan, colors.blue, width - 4)
        if y1 + 1 <= y2 then
            writeAt(target, 3, y1 + 1, description, colors.lightGray, colors.black, width - 4)
        end
        local state, short = displayUtil.affordability(account.data, cost, true, isPlayable())
        local background = state == "affordable" and colors.lime
            or state == "short" and colors.red
            or colors.gray
        local label = state == "offline" and "HOST OFFLINE"
            or state == "short" and (
                "NEED " .. common.formatNumber(cost) .. " | SHORT " .. common.formatNumber(short)
            )
            or "PURCHASE | " .. common.formatNumber(cost) .. " DATA"
        local buttonTop = math.min(y2, y1 + 2)
        local buttonBottom = y2
        button(
            target,
            display,
            "buy_upgrade",
            2,
            buttonTop,
            width - 1,
            buttonBottom,
            label,
            background,
            isPlayable(),
            upgradeId
        )
    end

    upgradeCard(
        top,
        firstBottom,
        "CLICK PAYLOAD  LV." .. tostring(account.clickLevel),
        "+" .. common.formatNumber(account.clickValue) .. " DATA PER HACK",
        account.clickUpgradeCost,
        "click"
    )
    upgradeCard(
        secondTop,
        bottom,
        "CORE OVERCLOCK  LV." .. tostring(account.overclockLevel),
        "PASSIVE OUTPUT x" .. tostring(account.overclockMultiplier),
        account.overclockCost,
        "overclock"
    )
    finishScreen(target, display, width, height)
end

local function drawLeaderboard(target, display)
    local width, height, top, bottom = baseScreen(target, "GLOBAL RANK", account ~= nil)
    writeAt(target, 2, top, "NODE", colors.lightGray, colors.black, math.max(1, width - 16))
    writeAt(target, math.max(2, width - 12), top, "LIFETIME", colors.lightGray)
    local maxRows = math.max(1, bottom - top)
    for index = 1, math.min(#leaderboard, maxRows) do
        local row = leaderboard[index]
        local y = top + index
        local name = index .. ". " .. tostring(row.name)
        writeAt(target, 2, y, name, index == 1 and colors.yellow or colors.cyan, colors.black, math.max(1, width - 15))
        local amount = common.formatNumber(row.lifetimeData)
        writeAt(target, math.max(2, width - #amount - 1), y, amount, colors.white)
    end
    if #leaderboard == 0 then
        writeAt(target, 2, math.min(bottom, top + 2), connected and "No ranked nodes yet" or "Host offline", connected and colors.lightGray or colors.red)
    end
    finishScreen(target, display, width, height)
end

local function drawStats(target, display)
    if not account then
        drawNoAccount(target, display, "NODE STATS")
        return
    end
    local width, height, top, bottom = baseScreen(target, "NODE PROFILE", true)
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
        local y = top + index - 1
        if y <= bottom then
            writeAt(target, 2, y, row[1], colors.cyan, colors.black, math.max(1, math.floor(width / 2) - 1))
            writeAt(target, math.floor(width / 2), y, row[2], colors.white, colors.black, math.max(1, math.ceil(width / 2) - 1))
        end
    end
    finishScreen(target, display, width, height)
end

local function drawNetwork(target, display)
    local width, height, top, bottom = baseScreen(target, "NETWORK", account ~= nil)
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
    local buttonY = math.max(top, bottom - 2)
    for index, row in ipairs(lines) do
        local y = top + index - 1
        if y < buttonY then
            writeAt(target, 2, y, row[1], colors.cyan)
            writeAt(target, math.max(13, math.floor(width / 2)), y, row[2], row[3], colors.black, math.max(1, math.ceil(width / 2) - 1))
        end
    end

    local buttonBottom = bottom
    local each = math.floor((width - 4) / 3)
    button(target, display, "reconnect", 2, buttonY, 1 + each, buttonBottom, "RECONNECT", colors.lightBlue, true)
    button(target, display, "configure", 3 + each, buttonY, 2 + each * 2, buttonBottom, "MONITORS", colors.purple, true)
    button(target, display, "update", 4 + each * 2, buttonY, width - 1, buttonBottom, "UPDATE", colors.cyan, true)
    finishScreen(target, display, width, height)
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

local function refreshDisplayMonitors(forceName)
    local names = displayUtil.sortMonitorNames(common.findPeripheralNames("monitor"))
    local assignments, primary = displayUtil.resolveAssignments(config, names, "main", "status")
    local configChanged = false

    if (tonumber(config.displayConfigVersion) or 0) < 3 then
        config.primaryMonitor = displayUtil.choosePrimary(names, nil)
        assignments, primary = displayUtil.resolveAssignments(config, names, "main", "status")
        config.displayConfigVersion = 3
        for _, name in ipairs(names) do
            config.monitors[name] = assignments[name]
            config.monitorScale[name] = "auto"
        end
        configChanged = true
    end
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
        local saved, saveError = common.saveConfig(config)
        if not saved then
            setNotice("Could not save display settings: " .. tostring(saveError), colors.red)
        end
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
                local desiredSetting = displayUtil.normalizeScale(config.monitorScale[name])
                local needsFit = forceName == name or runtime == nil or runtime.setting ~= desiredSetting or runtime.role ~= role
                if not needsFit and type(monitor.getTextScale) == "function" then
                    local gotScale, currentScale = pcall(monitor.getTextScale)
                    needsFit = not gotScale or tonumber(currentScale) ~= runtime.scale
                end

                if needsFit then
                    local scale, width, height, scaleError = displayUtil.applyMonitorScale(monitor, desiredSetting, role)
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
                        setNotice("Could not size " .. name .. ": " .. tostring(scaleError), colors.red)
                    end
                end
                refreshed[name] = {
                    target = monitor,
                    role = role,
                }
            else
                setNotice("Monitor " .. name .. " detached while refreshing", colors.orange)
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

local function activeMonitorCount()
    local count = 0
    for _ in pairs(displayMonitors) do
        count = count + 1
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

    for name, entry in pairs(displayMonitors) do
        renderOn(entry.target, name, entry.role)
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

refreshDisplayMonitors()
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
        heartbeat()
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
