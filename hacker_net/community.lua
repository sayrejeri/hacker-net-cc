local common = dofile("/hacker_net/lib/common.lua")
local displayUtil = dofile("/hacker_net/lib/display.lua")
local updater = dofile("/hacker_net/lib/updater.lua")
local version = dofile("/hacker_net/version.lua")

local config, configError = common.loadConfig()
if not config or config.role ~= "community" then
    printError("This computer is not configured as a Community Terminal.")
    print(configError or "Run /hacker_net/configure.lua community")
    return
end

local modemNames = common.openAllModems()
if #modemNames == 0 then
    printError("Attach an Ender Modem or Wireless Modem before starting Hacker Net.")
    return
end

local nativeTerm = term.current()
local serverId = tonumber(config.hostId)
local server = {}
local terminalInfo
local connected = false
local sessionToken
local sessionExpiresAt
local account
local leaderboards = {}
local leaderboardCategories = {}
local placements = {}
local dailyTask
local achievements
local page = "public"
local leaderboardIndex = 1
local corePage = 1
local upgradePage = 1
local buyAmount = 1
local notice = "Searching for the HTP host"
local noticeColor = colors.lightGray
local banner
local pending = {}
local pendingCount = 0
local queuedHacks = 0
local hitboxes = {}
local monitorRuntime = {}
local displayMonitors = {}
local inputMode
local inputValue = ""
local inputExtra
local createdAccountId
local createdAccessCode
local prestigeConfirmUntil
local running = true
local rebootAfterExit = false
local configureAfterExit = false
local lastHostSeen = -100

local PLAY_PAGES = { "play", "cores", "power", "reboot", "rank", "profile" }
local PLAY_LABELS = {
    play = "HACK",
    cores = "CORES",
    power = "POWER",
    reboot = "REBOOT",
    rank = "RANK",
    profile = "PROFILE",
}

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
    local found = rednet.lookup(common.PROTOCOL, config.hostname or common.DEFAULT_HOSTNAME)
    if type(found) == "number" then
        if config.hostPinned and config.hostId and tonumber(config.hostId) ~= found then
            serverId = tonumber(config.hostId)
            setNotice("Different HTP host rejected", colors.red)
            return false
        end
        serverId = found
        return true
    end
    serverId = nil
    setNotice("HTP host is offline or out of range", colors.red)
    return false
end

local function send(kind, payload, allowOffline)
    if not serverId and not discoverHost() then
        return nil
    end
    if not allowOffline and not connected then
        setNotice("Waiting for Community Terminal approval", colors.orange)
        return nil
    end
    if pendingCount >= 32 then
        return nil
    end
    local requestId = common.nextRequestId()
    local sent = rednet.send(
        serverId,
        common.packet(kind, payload or {}, requestId, sessionToken),
        common.PROTOCOL
    )
    if not sent then
        connected = false
        return nil
    end
    pending[requestId] = {
        kind = kind,
        payload = payload or {},
        sentAt = os.clock(),
    }
    pendingCount = pendingCount + 1
    return requestId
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
    for requestId, entry in pairs(pending) do
        if os.clock() - (tonumber(entry.sentAt) or os.clock()) > 10 then
            pending[requestId] = nil
            pendingCount = math.max(0, pendingCount - 1)
        end
    end
end

local function hello()
    send("community_hello", {
        terminalName = config.terminalName,
        clientVersion = version.version,
        accessCode = config.accessCode,
    }, true)
end

local function clearSession(message)
    sessionToken = nil
    sessionExpiresAt = nil
    account = nil
    dailyTask = nil
    achievements = nil
    queuedHacks = 0
    page = "public"
    inputMode = nil
    inputValue = ""
    setNotice(message or "Logged out", colors.lightGray)
end

local function applyPublic(payload, senderId)
    connected = true
    server = payload.server or server
    terminalInfo = payload.terminal or terminalInfo
    leaderboards = payload.leaderboards or leaderboards
    leaderboardCategories = payload.leaderboardCategories or leaderboardCategories
    if not config.hostPinned then
        config.hostId = senderId
        config.hostPinned = true
        config.accessCode = nil
        common.saveConfig(config)
    end
    if payload.notice then
        setNotice(payload.notice, colors.lime)
    end
    if payload.details and payload.details.registrationApproved then
        page = "create"
        showBanner(
            "ACCOUNT APPROVED",
            "PRESS CREATE AGAIN TO RECEIVE YOUR ACCESS CODE",
            colors.lime,
            7
        )
    end
end

local function handleSnapshot(payload)
    connected = true
    server = payload.server or server
    account = payload.account or account
    leaderboards = payload.leaderboards or leaderboards
    leaderboardCategories = payload.leaderboardCategories or leaderboardCategories
    placements = payload.placements or placements
    dailyTask = payload.task or dailyTask
    achievements = payload.achievements or achievements
    sessionToken = payload.sessionToken or sessionToken
    sessionExpiresAt = payload.expiresAt or sessionExpiresAt
    if page == "public" or page == "login" or page == "create" then
        page = "play"
    end
    if payload.notice then
        setNotice(payload.notice, colors.lime)
    end
    local details = payload.details or {}
    if details.code == "prestige_complete" then
        showBanner(
            "SYSTEM REBOOT COMPLETE",
            "PRESTIGE " .. tostring(details.prestige)
                .. "  //  OUTPUT x" .. string.format("%.2f", details.multiplier or 1),
            colors.magenta,
            7
        )
    elseif type(details.achievements) == "table" and details.achievements[1] then
        showBanner(
            "ACHIEVEMENT UNLOCKED",
            tostring(details.achievements[1].name)
                .. "  //  " .. tostring(details.achievements[1].title),
            colors.yellow,
            6
        )
    elseif type(details.taskCompletions) == "table" and details.taskCompletions[1] then
        showBanner(
            "DAILY TASK COMPLETE",
            "+" .. common.formatNumber(details.taskCompletions[1].reward)
                .. " DATA  //  STREAK " .. tostring(details.taskCompletions[1].streak),
            colors.lime,
            6
        )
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
    lastHostSeen = os.clock()
    local request = clearPending(message.requestId)
    for _, requestId in ipairs(message.payload.confirmedRequestIds or {}) do
        clearPending(requestId)
    end

    if message.kind == "community_public" then
        if account then
            clearSession()
        end
        applyPublic(message.payload, senderId)
    elseif message.kind == "community_snapshot" then
        handleSnapshot(message.payload)
    elseif message.kind == "community_created" then
        createdAccountId = message.payload.accountId
        createdAccessCode = message.payload.accessCode
        inputMode = "confirm_access"
        inputValue = ""
        showBanner(
            "SAVE YOUR LOGIN",
            tostring(createdAccountId) .. "  //  CODE " .. tostring(createdAccessCode),
            colors.yellow,
            15
        )
    elseif message.kind == "community_logout" then
        clearSession(message.payload.message or "Logged out")
    elseif message.kind == "community_error" then
        server = message.payload.server or server
        local details = message.payload.details or {}
        local errorMessage = message.payload.message or "Request rejected"
        if details.code == "community_terminal_pending" then
            connected = false
            setNotice("Waiting for host approval for computer #" .. os.getComputerID(), colors.orange)
        elseif details.code == "community_terminal_denied"
            or details.code == "community_terminal_revoked" then
            connected = false
            showBanner("TERMINAL ACCESS DENIED", errorMessage, colors.red, 10)
        elseif details.code == "community_account_pending" then
            page = "create"
            showBanner("ACCOUNT REQUEST SENT", "WAITING FOR HOST APPROVAL", colors.orange, 7)
        elseif details.code == "community_account_denied" then
            page = "public"
            showBanner("ACCOUNT REQUEST DENIED", errorMessage, colors.red, 7)
        elseif details.code == "community_login_failed"
            or details.code == "community_code_confirmation_failed" then
            showBanner("LOGIN FAILED", errorMessage, colors.red, 5)
        elseif details.code == "community_login_cooldown" then
            showBanner(
                "LOGIN COOLDOWN",
                "TRY AGAIN IN " .. tostring(details.retrySeconds or 60) .. " SECONDS",
                colors.red,
                6
            )
        elseif details.code == "community_session_expired" then
            clearSession("Session expired")
            showBanner("AUTOMATIC LOGOUT", "SESSION ENDED AFTER INACTIVITY", colors.orange, 6)
        elseif details.code == "not_enough_data" then
            showBanner(
                "NOT ENOUGH DATA",
                "NEED " .. common.formatNumber(details.need)
                    .. "  //  SHORT " .. common.formatNumber(details.short),
                colors.red,
                5
            )
        elseif details.code == "prestige_locked" then
            showBanner(
                "REBOOT NOT READY",
                "SHORT " .. common.formatNumber(details.short) .. " RUN DATA",
                colors.red,
                5
            )
        else
            showBanner("REQUEST REJECTED", errorMessage, colors.red, 5)
        end
    end
end

local function colorByName(name, fallback)
    return colors[name] or fallback or colors.white
end

local function writeAt(target, x, y, text, foreground, background, maximum)
    local width, height = target.getSize()
    if y < 1 or y > height or x > width then
        return
    end
    text = tostring(text or "")
    if maximum then
        text = text:sub(1, math.max(0, maximum))
    end
    target.setCursorPos(math.max(1, x), y)
    target.setTextColor(foreground or colors.white)
    target.setBackgroundColor(background or colors.black)
    target.write(text:sub(1, math.max(0, width - math.max(1, x) + 1)))
end

local function centeredX(width, text)
    return math.max(1, math.floor((width - #tostring(text or "")) / 2) + 1)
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

local function button(target, display, key, x1, y1, x2, y2, label, background, enabled, payload)
    local width, height = target.getSize()
    x1 = common.clamp(x1, 1, width)
    x2 = common.clamp(x2, x1, width)
    y1 = common.clamp(y1, 1, height)
    y2 = common.clamp(y2, y1, height)
    background = enabled == false and colors.gray or background
    paintutils.drawFilledBox(x1, y1, x2, y2, background)
    local row = common.buttonTextRow(y1, y2)
    local text = tostring(label or "")
    if #text > x2 - x1 + 1 then
        text = text:sub(1, x2 - x1 + 1)
    end
    writeAt(
        target,
        x1 + math.max(0, math.floor((x2 - x1 + 1 - #text) / 2)),
        row,
        text,
        background == colors.gray and colors.lightGray or colors.black,
        background
    )
    if enabled ~= false then
        setHitbox(display, key, x1, y1, x2, y2, payload)
    end
end

local function baseScreen(target, title, showBalance)
    local width, height = target.getSize()
    target.setBackgroundColor(colors.black)
    target.setTextColor(colors.white)
    target.clear()
    writeAt(target, 2, 1, common.NETWORK_LABEL, colors.cyan)
    writeAt(target, math.max(2, width - #title), 1, title, colors.white)
    if showBalance and account then
        writeAt(target, 2, 2, "DATA " .. common.formatNumber(account.data), colors.white)
    else
        writeAt(
            target,
            2,
            2,
            connected and "COMMUNITY TERMINAL ONLINE" or "CONNECTING TO HOST",
            connected and colors.lime or colors.orange
        )
    end
    writeAt(target, 1, 3, string.rep("-", width), colors.gray)
    return width, height, 4, math.max(4, height - 4)
end

local function drawBanner(target, width, height)
    local current = activeBanner()
    local y1 = math.max(1, height - 3)
    local title = current and current.title or "TERMINAL STATUS"
    local detail = current and current.detail or notice
    local background = current and current.color or colors.blue
    paintutils.drawFilledBox(1, y1, width, y1, background)
    writeAt(target, centeredX(width, title), y1, title, colors.white, background, width)
    paintutils.drawFilledBox(1, y1 + 1, width, y1 + 1, colors.black)
    writeAt(target, centeredX(width, detail), y1 + 1, detail, current and colors.white or noticeColor, colors.black, width - 2)
end

local function drawPlayNavigation(target, display, width, height)
    local y = height
    local each = math.max(3, math.floor(width / #PLAY_PAGES))
    for index, name in ipairs(PLAY_PAGES) do
        local x1 = (index - 1) * each + 1
        local x2 = index == #PLAY_PAGES and width or math.min(width, x1 + each - 1)
        button(
            target,
            display,
            "page",
            x1,
            y,
            x2,
            y,
            width < 44 and PLAY_LABELS[name]:sub(1, 2) or PLAY_LABELS[name],
            page == name and colors.cyan or colors.blue,
            true,
            name
        )
    end
end

local function finish(target, display, width, height, navigation)
    if navigation then
        drawPlayNavigation(target, display, width, height)
    end
    drawBanner(target, width, height)
end

local function boardRows()
    if #leaderboardCategories == 0 then
        return "lifetime", leaderboards.lifetime or {}
    end
    leaderboardIndex = common.clamp(leaderboardIndex, 1, #leaderboardCategories)
    local category = leaderboardCategories[leaderboardIndex]
    return category, leaderboards[category] or {}
end

local function drawPublic(target, display)
    local category, rows = boardRows()
    local width, height, top, bottom = baseScreen(
        target,
        tostring(category):gsub("_", " "):upper(),
        false
    )
    local listBottom = math.max(top, bottom - 2)
    for index = 1, math.min(#rows, listBottom - top + 1) do
        local row = rows[index]
        local y = top + index - 1
        local name = tostring(row.rank or index) .. ". " .. tostring(row.name)
        writeAt(target, 2, y, name, index == 1 and colors.yellow or colors.cyan, colors.black, math.max(1, width - 15))
        local value = category == "fastest_prestige"
            and common.formatDuration(row.value) or common.formatNumber(row.value)
        writeAt(target, math.max(2, width - #value - 1), y, value, colors.white)
    end
    local half = math.floor(width / 2)
    button(target, display, "login_menu", 2, bottom - 1, half - 1, bottom, "LOG IN", colors.lime, connected)
    button(target, display, "create_menu", half + 1, bottom - 1, width - 1, bottom, "CREATE ACCOUNT", colors.cyan, connected)
    drawBanner(target, width, height)
end

local function drawLogin(target, display)
    local width, height, top, bottom = baseScreen(target, "LOG IN", false)
    writeAt(target, 2, top, "Choose how you want to access your account:", colors.lightGray, colors.black, width - 3)
    local each = math.max(3, math.floor((bottom - top - 2) / 3))
    button(target, display, "login_quick", 3, top + 2, width - 2, top + 1 + each, "QUICK CODE - 6 DIGITS", colors.yellow, true)
    button(target, display, "login_access", 3, top + 2 + each, width - 2, top + 1 + each * 2, "ACCESS CODE - 8 DIGITS", colors.cyan, true)
    button(target, display, "login_pin", 3, top + 2 + each * 2, width - 2, math.min(bottom - 1, top + 1 + each * 3), "HN ID + PIN", colors.purple, true)
    button(target, display, "public", 2, bottom, width - 1, bottom, "CANCEL", colors.red, true)
    drawBanner(target, width, height)
end

local function inputDescription()
    if inputMode == "quick" then
        return "ENTER QUICK LOGIN DIGITS", 6
    elseif inputMode == "access" or inputMode == "confirm_access" then
        return inputMode == "confirm_access"
            and "RE-ENTER THE ACCESS CODE YOU SAVED" or "ENTER COMMUNITY ACCESS CODE", 8
    elseif inputMode == "account_id" then
        return "ENTER SIX DIGITS FROM HN-######", 6
    elseif inputMode == "pin" then
        return "ENTER SIX-DIGIT PIN", 6
    end
    return "ENTER CODE", 8
end

local function drawKeypad(target, display)
    local title, required = inputDescription()
    local width, height, top, bottom = baseScreen(target, "SECURE INPUT", false)
    writeAt(target, centeredX(width, title), top, title, colors.cyan)
    local shown = inputMode == "pin" and string.rep("*", #inputValue) or inputValue
    writeAt(target, centeredX(width, shown .. "_"), top + 1, shown .. "_", colors.white)
    local digits = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "C", "0", "<" }
    local padTop = top + 3
    local padBottom = math.max(padTop + 3, bottom - 2)
    local rowHeight = math.max(1, math.floor((padBottom - padTop + 1) / 4))
    local columnWidth = math.max(3, math.floor((width - 4) / 3))
    for index, digit in ipairs(digits) do
        local row = math.floor((index - 1) / 3)
        local column = (index - 1) % 3
        local x1 = 2 + column * columnWidth
        local x2 = column == 2 and width - 1 or x1 + columnWidth - 2
        local y1 = padTop + row * rowHeight
        local action = digit == "C" and "input_cancel"
            or digit == "<" and "input_back" or "input_digit"
        button(
            target,
            display,
            action,
            x1,
            y1,
            x2,
            math.min(padBottom, y1 + rowHeight - 1),
            digit,
            digit == "C" and colors.red or digit == "<" and colors.orange or colors.blue,
            true,
            digit
        )
    end
    button(
        target,
        display,
        "input_submit",
        2,
        bottom - 1,
        width - 1,
        bottom,
        #inputValue == required and "CONTINUE" or ("ENTER " .. tostring(required) .. " DIGITS"),
        #inputValue == required and colors.lime or colors.gray,
        #inputValue == required
    )
    drawBanner(target, width, height)
end

local function drawCreate(target, display)
    local width, height, top, bottom = baseScreen(target, "CREATE ACCOUNT", false)
    writeAt(target, 2, top, "Display name:", colors.cyan)
    writeAt(target, 2, top + 1, inputValue .. "_", colors.white, colors.black, width - 3)
    writeAt(target, 2, top + 3, "Type your name on the computer keyboard.", colors.lightGray, colors.black, width - 3)
    writeAt(target, 2, top + 4, "No personal computer is required after creation.", colors.lightGray, colors.black, width - 3)
    button(target, display, "create_submit", 2, bottom - 2, width - 1, bottom - 1, "CREATE / CHECK HOST APPROVAL", colors.lime, #inputValue > 0)
    button(target, display, "public", 2, bottom, width - 1, bottom, "CANCEL", colors.red, true)
    drawBanner(target, width, height)
end

local function drawPlay(target, display)
    local width, height, top, bottom = baseScreen(target, "COMMUNITY HACK", true)
    writeAt(
        target,
        2,
        top,
        tostring(account.displayName) .. "  //  " .. tostring(account.id),
        colors.cyan,
        colors.black,
        width - 3
    )
    writeAt(
        target,
        2,
        top + 1,
        "OUTPUT " .. common.formatNumber(account.coreRate) .. "/s"
            .. "  //  CLICK +" .. common.formatNumber(account.clickValue),
        colors.lightGray,
        colors.black,
        width - 3
    )
    local buttonTop = top + 3
    button(
        target,
        display,
        "hack",
        3,
        buttonTop,
        width - 2,
        math.max(buttonTop, bottom - 1),
        queuedHacks > 0
            and ("EXECUTE HACK  //  QUEUED " .. common.formatNumber(queuedHacks))
            or ("EXECUTE HACK  +" .. common.formatNumber(account.clickValue)),
        colors.cyan,
        not server.paused
    )
    finish(target, display, width, height, true)
end

local function drawCores(target, display)
    local width, height, top, bottom = baseScreen(target, "CORE MARKET", true)
    local cores = account.cores or {}
    local perPage = math.max(1, math.floor((bottom - top - 1) / 2))
    local maxPage = math.max(1, math.ceil(#cores / perPage))
    corePage = common.clamp(corePage, 1, maxPage)
    local first = (corePage - 1) * perPage + 1
    local y = top
    for index = first, math.min(#cores, first + perPage - 1) do
        local core = cores[index]
        local playable = connected and not server.paused
        local quote = displayUtil.coreQuote(core, buyAmount, account.data, playable)
        writeAt(
            target,
            2,
            y,
            tostring(core.name) .. " x" .. tostring(core.owned),
            colorByName(core.color, colors.cyan),
            colors.black,
            math.max(1, width - 16)
        )
        local label
        if quote.state == "offline" then
            label = "HOST OFFLINE"
        elseif quote.state == "locked" then
            label = "LOCK " .. common.formatNumber(core.unlock)
        elseif buyAmount == "max" and quote.quantity > 0 then
            label = "BUY x" .. tostring(quote.quantity) .. " " .. common.formatNumber(quote.cost)
        elseif quote.state == "short" then
            label = "SHORT " .. common.formatNumber(quote.short)
        else
            label = "BUY x" .. tostring(quote.quantity) .. " " .. common.formatNumber(quote.cost)
        end
        local background = quote.state == "affordable" and colors.lime
            or quote.state == "short" and colors.red
            or colors.gray
        button(
            target,
            display,
            "buy_core",
            math.max(2, width - 14),
            y,
            width - 1,
            y + 1,
            label,
            background,
            playable and core.unlocked == true,
            core.id
        )
        if y + 1 <= bottom then
            local detail = quote.state == "locked"
                and ("UNLOCK " .. common.formatNumber(core.unlock) .. " LIFETIME")
                or (common.formatNumber(core.rate) .. "/s  //  COST " .. common.formatNumber(quote.cost))
            writeAt(
                target,
                2,
                y + 1,
                detail,
                quote.state == "locked" and colors.orange or colors.lightGray,
                colors.black,
                math.max(1, width - 17)
            )
        end
        y = y + 2
    end
    button(target, display, "cores_prev", 2, bottom, 9, bottom, "< PAGE", colors.blue, corePage > 1)
    button(target, display, "buy_amount", centeredX(width, "AMOUNT " .. tostring(buyAmount)), bottom, centeredX(width, "AMOUNT " .. tostring(buyAmount)) + 11, bottom, "AMOUNT " .. tostring(buyAmount):upper(), colors.purple, true)
    button(target, display, "cores_next", width - 8, bottom, width - 1, bottom, "PAGE >", colors.blue, corePage < maxPage)
    finish(target, display, width, height, true)
end

local function drawPower(target, display)
    local width, height, top, bottom = baseScreen(target, "POWER UPGRADES", true)
    local upgrades = account.upgrades or {}
    local perPage = math.max(1, math.floor((bottom - top) / 2))
    local maxPage = math.max(1, math.ceil(#upgrades / perPage))
    upgradePage = common.clamp(upgradePage, 1, maxPage)
    local first = (upgradePage - 1) * perPage + 1
    local y = top
    for index = first, math.min(#upgrades, first + perPage - 1) do
        local upgrade = upgrades[index]
        writeAt(
            target,
            2,
            y,
            tostring(upgrade.name) .. " LV " .. tostring(upgrade.level),
            colorByName(upgrade.color, colors.cyan),
            colors.black,
            math.max(1, width - 16)
        )
        local playable = connected and not server.paused
        local state
        local short = 0
        if upgrade.maxed then
            state = "maxed"
        elseif not upgrade.unlocked then
            state = "locked"
        else
            state, short = displayUtil.affordability(
                account.data,
                upgrade.cost,
                true,
                playable
            )
        end
        local label = state == "maxed" and "MAX LEVEL"
            or state == "locked" and ("LOCK " .. common.formatNumber(upgrade.unlock))
            or state == "offline" and "HOST OFFLINE"
            or state == "short" and ("SHORT " .. common.formatNumber(short))
            or ("BUY " .. common.formatNumber(upgrade.cost))
        local background = state == "affordable" and colors.lime
            or state == "short" and colors.red
            or colors.gray
        button(
            target,
            display,
            "buy_upgrade",
            math.max(2, width - 14),
            y,
            width - 1,
            y + 1,
            label,
            background,
            playable and upgrade.unlocked and not upgrade.maxed,
            upgrade.id
        )
        writeAt(target, 2, y + 1, tostring(upgrade.effect), colors.lightGray, colors.black, math.max(1, width - 17))
        y = y + 2
    end
    button(target, display, "power_prev", 2, bottom, 9, bottom, "< PAGE", colors.blue, upgradePage > 1)
    button(target, display, "power_next", width - 8, bottom, width - 1, bottom, "PAGE >", colors.blue, upgradePage < maxPage)
    finish(target, display, width, height, true)
end

local function drawReboot(target, display)
    local width, height, top, bottom = baseScreen(target, "SYSTEM REBOOT", true)
    writeAt(
        target,
        2,
        top,
        "PRESTIGE " .. tostring(account.prestigeCount or 0)
            .. "  //  OUTPUT x" .. string.format("%.2f", account.prestigeMultiplier or 1),
        colors.magenta,
        colors.black,
        width - 3
    )
    writeAt(
        target,
        2,
        top + 1,
        "RUN " .. common.formatNumber(account.runDataEarned)
            .. " / " .. common.formatNumber(account.prestigeRequirement),
        account.canPrestige and colors.lime or colors.lightGray,
        colors.black,
        width - 3
    )
    if dailyTask then
        writeAt(
            target,
            2,
            top + 3,
            "DAILY " .. tostring(dailyTask.name):upper()
                .. " " .. common.formatNumber(dailyTask.progress)
                .. "/" .. common.formatNumber(dailyTask.target),
            dailyTask.completed and colors.lime or colors.cyan,
            colors.black,
            width - 3
        )
        writeAt(target, 2, top + 4, "REWARD " .. common.formatNumber(dailyTask.reward) .. "  //  STREAK " .. tostring(dailyTask.streak), colors.lightGray, colors.black, width - 3)
    end
    button(
        target,
        display,
        "prestige",
        2,
        bottom - 1,
        width - 1,
        bottom,
        account.canPrestige
            and prestigeConfirmUntil and os.clock() < prestigeConfirmUntil
            and "TAP AGAIN: RESET CORES + UPGRADES"
            or account.canPrestige and "PREVIEW REBOOT"
            or "REBOOT LOCKED",
        account.canPrestige and colors.magenta or colors.red,
        true
    )
    finish(target, display, width, height, true)
end

local function drawRank(target, display)
    local category, rows = boardRows()
    local width, height, top, bottom = baseScreen(
        target,
        tostring(category):gsub("_", " "):upper(),
        true
    )
    button(target, display, "rank_prev", 2, top, 9, top, "< BOARD", colors.blue, #leaderboardCategories > 1)
    button(target, display, "rank_next", width - 8, top, width - 1, top, "BOARD >", colors.blue, #leaderboardCategories > 1)
    for index = 1, math.min(#rows, bottom - top - 1) do
        local row = rows[index]
        local y = top + index
        writeAt(target, 2, y, tostring(row.rank or index) .. ". " .. tostring(row.name), index == 1 and colors.yellow or colors.cyan, colors.black, math.max(1, width - 14))
        local value = category == "fastest_prestige"
            and common.formatDuration(row.value) or common.formatNumber(row.value)
        writeAt(target, math.max(2, width - #value - 1), y, value, colors.white)
    end
    local mine = placements[category]
    if mine then
        writeAt(target, 2, bottom, "YOUR RANK #" .. tostring(mine.rank), colors.lime, colors.black, width - 3)
    end
    finish(target, display, width, height, true)
end

local function drawProfile(target, display)
    local width, height, top, bottom = baseScreen(target, "COMMUNITY PROFILE", true)
    local remaining = sessionExpiresAt
        and math.max(0, math.floor((sessionExpiresAt - common.now()) / 1000)) or 0
    local lines = {
        "OPERATOR  " .. tostring(account.displayName),
        "ACCOUNT   " .. tostring(account.id),
        "TITLE     " .. tostring(achievements and achievements.selectedTitle or "NONE"),
        "POINTS    " .. common.formatNumber(account.achievementPoints or 0),
        "PRESTIGE  " .. tostring(account.prestigeCount or 0),
        "SESSION   " .. common.formatDuration(remaining),
        "PRIVACY   " .. (account.leaderboardAnonymous and "ANONYMOUS" or "VISIBLE"),
    }
    for index, line in ipairs(lines) do
        if top + index - 1 <= bottom - 2 then
            writeAt(target, 2, top + index - 1, line, index == 1 and colors.cyan or colors.lightGray, colors.black, width - 3)
        end
    end
    local each = math.max(6, math.floor((width - 2) / 3))
    button(target, display, "title_next", 2, bottom - 1, 1 + each, bottom, "NEXT TITLE", colors.blue, true)
    button(target, display, "privacy", 2 + each, bottom - 1, 1 + each * 2, bottom, "PRIVACY", colors.purple, true)
    button(target, display, "logout", 2 + each * 2, bottom - 1, width - 1, bottom, "LOG OUT", colors.red, true)
    finish(target, display, width, height, true)
end

local function drawScreen(target, display, forcedRole)
    if forcedRole == "leaderboard" or forcedRole == "public" then
        drawPublic(target, display)
    elseif forcedRole == "status" then
        local width, height, top = baseScreen(target, "NETWORK STATUS", false)
        writeAt(target, 2, top, "HOST " .. tostring(serverId and ("#" .. serverId) or "OFFLINE"), connected and colors.lime or colors.red)
        writeAt(target, 2, top + 1, "PLAYERS " .. tostring(server.accounts or 0), colors.lightGray)
        writeAt(target, 2, top + 2, "VERSION " .. version.version, colors.lightGray)
        drawBanner(target, width, height)
    elseif inputMode and inputMode ~= "name" then
        drawKeypad(target, display)
    elseif page == "login" then
        drawLogin(target, display)
    elseif page == "create" then
        drawCreate(target, display)
    elseif not account or page == "public" then
        drawPublic(target, display)
    elseif page == "cores" then
        drawCores(target, display)
    elseif page == "power" then
        drawPower(target, display)
    elseif page == "reboot" then
        drawReboot(target, display)
    elseif page == "rank" then
        drawRank(target, display)
    elseif page == "profile" then
        drawProfile(target, display)
    else
        drawPlay(target, display)
    end
end

local function renderOn(target, name, role)
    local previous = term.redirect(target)
    local ok, err = pcall(drawScreen, target, name, role)
    term.redirect(previous)
    if not ok then
        setNotice("Render error: " .. tostring(err), colors.red)
    end
end

local function refreshDisplays(forceName)
    local names = displayUtil.sortMonitorNames(common.findPeripheralNames("monitor"))
    local assignments, primary = displayUtil.resolveAssignments(config, names, "main", "leaderboard")
    local changed = false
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
    displayMonitors = {}
    for _, name in ipairs(names) do
        local role = assignments[name] or config.monitors[name]
        if role ~= "off" and peripheral.getType(name) == "monitor" then
            local monitor = peripheral.wrap(name)
            local desired = role == "main" and (page == "public" and "main" or "main") or role
            local runtime = displayUtil.applyMonitorScale(
                monitor,
                config.monitorScale[name] or "auto",
                desired
            )
            monitorRuntime[name] = runtime
            displayMonitors[name] = {
                target = monitor,
                role = role,
            }
        end
    end
    if forceName and displayMonitors[forceName] then
        displayMonitors[forceName].role = config.monitors[forceName] or displayMonitors[forceName].role
    end
end

local function renderAll()
    hitboxes = {}
    local monitorCount = 0
    for _ in pairs(displayMonitors) do
        monitorCount = monitorCount + 1
    end
    if monitorCount == 0 then
        renderOn(nativeTerm, "__terminal", "main")
    else
        local width, height = nativeTerm.getSize()
        nativeTerm.setBackgroundColor(colors.black)
        nativeTerm.setTextColor(colors.cyan)
        nativeTerm.clear()
        writeAt(nativeTerm, 2, 1, "HTP COMMUNITY TERMINAL", colors.cyan)
        writeAt(nativeTerm, 2, 3, terminalInfo and terminalInfo.name or config.terminalName, colors.white)
        writeAt(nativeTerm, 2, 4, connected and "ONLINE" or "CONNECTING", connected and colors.lime or colors.orange)
        writeAt(nativeTerm, 2, 6, "M = MONITORS   U = UPDATE   Q = QUIT", colors.lightGray, colors.black, width - 3)
        if account then
            writeAt(nativeTerm, 2, 8, account.displayName .. " // " .. account.id, colors.yellow, colors.black, width - 3)
        end
    end
    for name, entry in pairs(displayMonitors) do
        renderOn(entry.target, name, entry.role)
    end
end

local function submitInput()
    local mode = inputMode
    if mode == "quick" then
        send("community_login", { method = "quick", code = "QL-" .. inputValue })
        inputMode = nil
    elseif mode == "access" then
        send("community_login", { method = "access", code = inputValue })
        inputMode = nil
    elseif mode == "account_id" then
        inputExtra = "HN-" .. inputValue
        inputMode = "pin"
        inputValue = ""
    elseif mode == "pin" then
        send("community_login", {
            method = "pin",
            accountId = inputExtra,
            pin = inputValue,
        })
        inputMode = nil
        inputExtra = nil
    elseif mode == "confirm_access" then
        send("community_confirm_code", { code = inputValue })
        inputMode = nil
    end
    inputValue = ""
end

local function performAction(key, payload)
    local localActivity = key == "page"
        or key == "cores_prev"
        or key == "cores_next"
        or key == "power_prev"
        or key == "power_next"
        or key == "rank_prev"
        or key == "rank_next"
    if localActivity and account and sessionToken then
        send("community_activity", {})
    end
    if key == "public" then
        page = "public"
        inputMode = nil
        inputValue = ""
    elseif key == "login_menu" then
        page = "login"
    elseif key == "create_menu" then
        page = "create"
        inputMode = "name"
        inputValue = ""
    elseif key == "login_quick" then
        inputMode = "quick"
        inputValue = ""
    elseif key == "login_access" then
        inputMode = "access"
        inputValue = ""
    elseif key == "login_pin" then
        inputMode = "account_id"
        inputValue = ""
    elseif key == "input_digit" then
        local _, required = inputDescription()
        if #inputValue < required then
            inputValue = inputValue .. tostring(payload)
        end
    elseif key == "input_back" then
        inputValue = inputValue:sub(1, -2)
    elseif key == "input_cancel" then
        inputMode = nil
        inputValue = ""
        page = account and "play" or "login"
    elseif key == "input_submit" then
        submitInput()
    elseif key == "create_submit" then
        if #inputValue > 0 then
            send("community_create", { displayName = inputValue })
        end
    elseif key == "page" then
        page = payload
    elseif key == "hack" then
        queuedHacks = math.min(9000000000000000, queuedHacks + 1)
    elseif key == "buy_core" then
        send("community_buy_core", { coreId = payload, amount = buyAmount })
    elseif key == "buy_upgrade" then
        send("community_buy_upgrade", { upgradeId = payload })
    elseif key == "buy_amount" then
        buyAmount = buyAmount == 1 and 10 or buyAmount == 10 and "max" or 1
    elseif key == "cores_prev" then
        corePage = math.max(1, corePage - 1)
    elseif key == "cores_next" then
        corePage = corePage + 1
    elseif key == "power_prev" then
        upgradePage = math.max(1, upgradePage - 1)
    elseif key == "power_next" then
        upgradePage = upgradePage + 1
    elseif key == "rank_prev" then
        local count = math.max(1, #leaderboardCategories)
        leaderboardIndex = ((leaderboardIndex - 2) % count) + 1
    elseif key == "rank_next" then
        local count = math.max(1, #leaderboardCategories)
        leaderboardIndex = (leaderboardIndex % count) + 1
    elseif key == "prestige" and account.canPrestige then
        if prestigeConfirmUntil and os.clock() < prestigeConfirmUntil then
            prestigeConfirmUntil = nil
            send("community_prestige", {})
        else
            prestigeConfirmUntil = os.clock() + 6
            showBanner(
                "REBOOT PREVIEW",
                "RESETS DATA, CORES, AND UPGRADES. PERMANENT BONUS STAYS.",
                colors.magenta,
                6
            )
        end
    elseif key == "privacy" then
        send("community_toggle_privacy", {})
    elseif key == "title_next" then
        local titles = achievements and achievements.titles or {}
        if #titles > 0 then
            local current = 0
            for index, title in ipairs(titles) do
                if title == achievements.selectedTitle then
                    current = index
                    break
                end
            end
            send("community_set_title", {
                title = titles[(current % #titles) + 1],
            })
        else
            showBanner(
                "NO TITLES YET",
                "UNLOCK ACHIEVEMENTS TO EARN SHOWCASE TITLES",
                colors.gray,
                5
            )
        end
    elseif key == "logout" then
        send("community_logout", {})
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

local function flushHacks()
    if queuedHacks < 1 or not account or not sessionToken or pendingCount >= 32 then
        return
    end
    local count = math.min(100000, queuedHacks)
    if send("community_hack_batch", { count = count }) then
        queuedHacks = queuedHacks - count
    end
end

local function installUpdate()
    setNotice("Downloading update...", colors.cyan)
    renderAll()
    local ok, err = updater.install("community")
    if ok then
        rebootAfterExit = true
        running = false
    else
        showBanner("UPDATE FAILED", tostring(err), colors.red, 7)
    end
end

refreshDisplays()
hello()
local heartbeatTimer = os.startTimer(2)
local renderTimer = os.startTimer(0.25)
local boardTimer = os.startTimer(8)
renderAll()

while running do
    local event = { os.pullEventRaw() }
    if event[1] == "rednet_message" then
        handleMessage(event[2], event[3], event[4])
        renderAll()
    elseif event[1] == "timer" and event[2] == heartbeatTimer then
        expirePending()
        if os.clock() - lastHostSeen > 6 then
            connected = false
        end
        if os.clock() - lastHostSeen > 10 then
            serverId = nil
        end
        if account and sessionToken then
            send("community_sync", {})
        else
            hello()
        end
        heartbeatTimer = os.startTimer(2)
    elseif event[1] == "timer" and event[2] == renderTimer then
        flushHacks()
        renderAll()
        renderTimer = os.startTimer(0.25)
    elseif event[1] == "timer" and event[2] == boardTimer then
        if #leaderboardCategories > 0 and (not account or page == "public") then
            leaderboardIndex = (leaderboardIndex % #leaderboardCategories) + 1
        end
        boardTimer = os.startTimer(8)
        renderAll()
    elseif event[1] == "monitor_touch" then
        handleTouch(event[2], event[3], event[4])
        renderAll()
    elseif event[1] == "mouse_click" then
        handleTouch("__terminal", event[3], event[4])
        renderAll()
    elseif event[1] == "char" then
        local character = tostring(event[2] or "")
        if inputMode == "name" then
            if #inputValue < 20 and character:match("[%w _%-]") then
                inputValue = inputValue .. character
            end
        elseif inputMode then
            local digit = character:match("%d")
            local _, required = inputDescription()
            if digit and #inputValue < required then
                inputValue = inputValue .. digit
            end
        end
        renderAll()
    elseif event[1] == "paste" then
        if inputMode == "name" then
            inputValue = (inputValue .. common.sanitizeName(event[2], "")):sub(1, 20)
        elseif inputMode then
            local _, required = inputDescription()
            inputValue = (inputValue .. tostring(event[2] or ""):gsub("%D", "")):sub(1, required)
        end
        renderAll()
    elseif event[1] == "key" then
        local key = event[2]
        if key == keys.backspace and inputMode then
            inputValue = inputValue:sub(1, -2)
        elseif key == keys.enter and inputMode == "name" then
            performAction("create_submit")
        elseif key == keys.enter and inputMode then
            local _, required = inputDescription()
            if #inputValue == required then
                submitInput()
            end
        elseif (key == keys.space or key == keys.enter) and account then
            performAction("hack")
        elseif key == keys.m then
            configureAfterExit = true
            running = false
        elseif key == keys.u then
            installUpdate()
        elseif key == keys.q then
            running = false
        end
        renderAll()
    elseif event[1] == "peripheral" or event[1] == "peripheral_detach" then
        monitorRuntime[event[2]] = nil
        refreshDisplays(event[1] == "peripheral" and event[2] or nil)
        renderAll()
    elseif event[1] == "monitor_resize" then
        monitorRuntime[event[2]] = nil
        refreshDisplays(event[2])
        renderAll()
    elseif event[1] == "terminate" then
        running = false
    end
end

if sessionToken then
    send("community_logout", {})
end
nativeTerm.setBackgroundColor(colors.black)
nativeTerm.setTextColor(colors.white)
nativeTerm.clear()
nativeTerm.setCursorPos(1, 1)
if configureAfterExit then
    shell.run("/hacker_net/configure.lua", "community")
    sleep(0.5)
    os.reboot()
elseif rebootAfterExit then
    sleep(0.5)
    os.reboot()
else
    print("HTP Community Terminal closed.")
end
