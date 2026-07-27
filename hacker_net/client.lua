local common = dofile("/hacker_net/lib/common.lua")
local displayUtil = dofile("/hacker_net/lib/display.lua")
local security = dofile("/hacker_net/lib/security.lua")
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
local replacementCandidate
local sessionToken
local account
local leaderboard = {}
local leaderboards = {}
local leaderboardCategories = {}
local leaderboardPlacements = {}
local leaderboardCategoryIndex = 1
local server = {}
local dailyTask
local achievements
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
local upgradeCategory = "active"
local upgradePage = 1
local startupStage = "OPENING MODEMS"
local accessState = "connecting"
local transferCode
local transferExpiresAt
local quickLoginCode
local quickLoginExpiresAt
local communityAccessCode
local pinEntry
local queuedHackClicks = 0
local prestigeConfirmUntil

local PAGE_ORDER = { "main", "cores", "power", "progress", "rank", "access", "net" }
local PAGE_LABELS = {
    main = "HACK",
    cores = "CORES",
    power = "POWER",
    progress = "REBOOT",
    rank = "RANK",
    access = "ACCESS",
    net = "NET",
}

local UPGRADE_CATEGORIES = {
    { id = "active", name = "ACTIVE" },
    { id = "core", name = "CORE" },
    { id = "utility", name = "UTILITY" },
}

local TERMINAL_MODES = { "companion", "full", "profile", "network" }
local validTerminalMode = false
for _, mode in ipairs(TERMINAL_MODES) do
    if config.terminalMode == mode then
        validTerminalMode = true
        break
    end
end
if not validTerminalMode then
    config.terminalMode = config.useTerminal == true and "full" or "companion"
    config.useTerminal = config.terminalMode == "full"
    common.saveConfig(config)
end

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
            if config.clientSecret and config.accountId and config.hostFingerprint then
                replacementCandidate = found
                serverId = found
                setNotice("Verifying replacement host #" .. tostring(found) .. "...", colors.orange)
                return true
            end
            serverId = config.hostId
            setNotice("Different host rejected; pinned to #" .. tostring(config.hostId), colors.red)
            return false
        end
        serverId = found
        replacementCandidate = nil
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
    local nonce = common.randomToken(16)
    local proof
    if config.clientSecret and config.accountId then
        proof = security.clientProof(config.clientSecret, nonce, os.getComputerID(), config.accountId)
    end
    send("hello", {
        displayName = config.playerName,
        clientVersion = version.version,
        accountId = config.accountId,
        authNonce = nonce,
        authProof = proof,
        accessCode = config.accessCode,
    }, true)
end

local function heartbeat()
    if connected and sessionToken then
        send("sync", { clientVersion = version.version })
    elseif accessState == "banned"
        or accessState == "suspended"
        or accessState == "denied"
        or accessState == "revoked"
        or accessState == "auth_failed"
        or accessState == "code_error" then
        return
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
        local payload = message.payload
        if (request and request.kind == "hello") or payload.authProof or payload.clientSecret then
            local incomingAccount = payload.account
            local accountId = incomingAccount and incomingAccount.id or config.accountId
            local nonce = payload.authNonce
                or (request and request.payload and request.payload.authNonce)
                or ""
            local clientSecret = config.clientSecret or payload.clientSecret
            local fingerprint = payload.hostFingerprint
                or (payload.server and payload.server.hostFingerprint)
            if not incomingAccount or not accountId or not clientSecret or not fingerprint then
                connected = false
                accessState = "auth_failed"
                setNotice("Host authentication response was incomplete", colors.red)
                return
            end
            if config.hostFingerprint and config.hostFingerprint ~= fingerprint then
                connected = false
                accessState = "auth_failed"
                serverId = tonumber(config.hostId)
                replacementCandidate = nil
                showBanner("HOST REJECTED", "SAVED HTP FINGERPRINT DID NOT MATCH", colors.red, 6)
                return
            end
            local expectedProof = security.hostProof(
                clientSecret,
                nonce,
                senderId,
                accountId,
                fingerprint
            )
            if tostring(payload.authProof or "") ~= expectedProof then
                connected = false
                accessState = "auth_failed"
                serverId = tonumber(config.hostId)
                replacementCandidate = nil
                showBanner("HOST REJECTED", "TERMINAL AUTHENTICATION PROOF FAILED", colors.red, 6)
                return
            end

            local replacedHost = config.hostId and tonumber(config.hostId) ~= senderId
            config.hostId = senderId
            config.hostPinned = true
            config.hostFingerprint = fingerprint
            config.accountId = accountId
            config.clientSecret = clientSecret
            config.accessCode = nil
            local configSaved, configSaveError = common.saveConfig(config)
            if not configSaved then
                setNotice("Connected, but could not save terminal credentials: " .. tostring(configSaveError), colors.red)
            elseif replacedHost then
                showBanner(
                    "TRUSTED HOST REPLACED",
                    "VERIFIED " .. fingerprint .. "  |  NOW HOST #" .. tostring(senderId),
                    colors.lime,
                    5
                )
            end
            replacementCandidate = nil
        elseif config.hostId and tonumber(config.hostId) ~= senderId then
            return
        end

        connected = true
        accessState = "active"
        sessionToken = message.payload.sessionToken or sessionToken
        startupStage = "NETWORK READY"
        account = message.payload.account or account
        leaderboard = message.payload.leaderboard or leaderboard
        leaderboards = message.payload.leaderboards or leaderboards
        leaderboardCategories = message.payload.leaderboardCategories or leaderboardCategories
        leaderboardPlacements = message.payload.placements or leaderboardPlacements
        dailyTask = message.payload.task or dailyTask
        achievements = message.payload.achievements or achievements
        server = message.payload.server or server
        if message.payload.notice then
            if request and request.kind == "create_transfer"
                and message.payload.details
                and message.payload.details.transferCode then
                transferCode = message.payload.details.transferCode
                transferExpiresAt = message.payload.details.expiresAt
                showBanner(
                    "TRANSFER CODE",
                    transferCode .. "  |  EXPIRES IN 10 MINUTES",
                    colors.yellow,
                    10
                )
            elseif request and request.kind == "create_quick_login"
                and message.payload.details
                and message.payload.details.quickCode then
                quickLoginCode = message.payload.details.quickCode
                quickLoginExpiresAt = message.payload.details.expiresAt
                showBanner(
                    "QUICK LOGIN",
                    quickLoginCode .. "  |  ONE USE  |  TWO MINUTES",
                    colors.yellow,
                    10
                )
            elseif request and request.kind == "regenerate_community_code"
                and message.payload.details
                and message.payload.details.accessCode then
                communityAccessCode = message.payload.details.accessCode
                showBanner(
                    "COMMUNITY ACCESS CODE",
                    communityAccessCode .. "  |  SAVE THIS CODE",
                    colors.yellow,
                    12
                )
            elseif request and request.kind == "set_pin" then
                pinEntry = nil
                showBanner("COMMUNITY PIN", "SIX-DIGIT PIN UPDATED", colors.lime, 4)
            elseif request and request.kind == "prestige" then
                local details = message.payload.details or {}
                showBanner(
                    "SYSTEM REBOOT COMPLETE",
                    "PRESTIGE " .. tostring(details.prestige or account.prestigeCount)
                        .. "  |  PERMANENT x"
                        .. string.format("%.2f", tonumber(details.multiplier) or 1),
                    colors.magenta,
                    7
                )
            elseif request and (request.kind == "buy_core" or request.kind == "buy_upgrade") then
                local details = message.payload.details or {}
                local detail = message.payload.notice
                if details.balance ~= nil then
                    detail = detail .. "  |  BALANCE " .. common.formatNumber(details.balance)
                end
                showBanner("PURCHASE COMPLETE", detail, colors.lime, 3.5)
            elseif request and (request.kind == "click" or request.kind == "hack_batch") then
                setNotice(message.payload.notice, colors.lime)
            elseif request and request.kind == "hello" then
                setNotice("Secure link established with host #" .. tostring(senderId), colors.lime)
            else
                setNotice(message.payload.notice, colors.lime)
            end
            local details = message.payload.details or {}
            local unlocked = details.achievements
            if type(unlocked) == "table" and unlocked[1] then
                showBanner(
                    "ACHIEVEMENT UNLOCKED",
                    tostring(unlocked[1].name) .. "  |  TITLE " .. tostring(unlocked[1].title),
                    colors.yellow,
                    6
                )
            elseif type(details.taskCompleted) == "table" then
                showBanner(
                    "DAILY TASK COMPLETE",
                    "+" .. common.formatNumber(details.taskCompleted.reward)
                        .. " DATA  |  STREAK " .. tostring(details.taskCompleted.streak),
                    colors.lime,
                    6
                )
            elseif type(details.taskCompletions) == "table" and details.taskCompletions[1] then
                showBanner(
                    "DAILY TASK COMPLETE",
                    "+" .. common.formatNumber(details.taskCompletions[1].reward)
                        .. " DATA  |  STREAK " .. tostring(details.taskCompletions[1].streak),
                    colors.lime,
                    6
                )
            end
        elseif server.paused then
            setNotice("Host paused the network", colors.orange)
        end
    elseif message.kind == "error" then
        server = message.payload.server or server
        local errorMessage = message.payload.message or "Host rejected the request"
        local details = message.payload.details or {}
        if not config.hostPinned and not replacementCandidate then
            config.hostId = senderId
            config.hostPinned = true
            if server.hostFingerprint then
                config.hostFingerprint = server.hostFingerprint
            end
            common.saveConfig(config)
        end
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
        elseif details.code == "upgrade_locked" then
            showBanner(
                "UPGRADE LOCKED",
                "EARN " .. common.formatNumber(details.short) .. " MORE LIFETIME DATA",
                colors.gray,
                4
            )
        elseif details.code == "upgrade_maxed" then
            showBanner("MAX LEVEL", "THIS UPGRADE IS ALREADY COMPLETE", colors.gray, 3.5)
        elseif details.code == "prestige_locked" then
            showBanner(
                "REBOOT NOT READY",
                "NEED " .. common.formatNumber(details.need)
                    .. " RUN DATA  |  SHORT " .. common.formatNumber(details.short),
                colors.red,
                5
            )
        elseif details.code == "account_active_elsewhere" then
            showBanner(
                "ACCOUNT ACTIVE ELSEWHERE",
                "LOG OUT OF THE OTHER COMMUNITY OR PERSONAL TERMINAL",
                colors.orange,
                6
            )
        elseif details.code == "community_pin_invalid" then
            showBanner("INVALID PIN", "ENTER EXACTLY SIX DIGITS", colors.red, 4)
        elseif details.code == "join_pending" then
            connected = false
            accessState = "pending"
            showBanner(
                "WAITING FOR HOST APPROVAL",
                "COMPUTER #" .. tostring(os.getComputerID()) .. " IS IN THE SECURITY QUEUE",
                colors.orange,
                5
            )
        elseif details.code == "join_denied" then
            connected = false
            accessState = "denied"
            showBanner("ACCESS DENIED", tostring(details.reason or "THE HOST DENIED THIS TERMINAL"), colors.red, 8)
        elseif details.code == "account_suspended" then
            connected = false
            accessState = "suspended"
            showBanner("ACCOUNT SUSPENDED", tostring(details.reason or "CONTACT THE HOST"), colors.orange, 8)
        elseif details.code == "account_banned" then
            connected = false
            accessState = "banned"
            showBanner("ACCOUNT BANNED", tostring(details.reason or "CONTACT THE HOST"), colors.red, 8)
        elseif details.code == "terminal_revoked" then
            connected = false
            accessState = "revoked"
            showBanner("COMPUTER REVOKED", "USE A TRANSFER CODE OR CONTACT THE HOST", colors.red, 8)
        elseif details.code == "transfer_approval_required" then
            connected = false
            accessState = "pending"
            showBanner("TRANSFER PENDING", "WAITING FOR HOST APPROVAL", colors.orange, 6)
        elseif details.code == "transfer_cooldown" then
            local remaining = math.ceil((tonumber(details.remainingMs) or 0) / 60000)
            showBanner("TRANSFER COOLDOWN", tostring(remaining) .. " MINUTES REMAINING", colors.orange, 6)
        elseif details.code == "transfer_invalid"
            or details.code == "transfer_target_in_use"
            or details.code == "invite_invalid" then
            if request and request.kind == "hello" then
                connected = false
                accessState = "code_error"
            end
            showBanner("ACCESS CODE REJECTED", errorMessage .. "  |  PRESS M TO CHANGE IT", colors.red, 8)
        elseif details.code == "auth_failed" then
            connected = false
            accessState = "auth_failed"
            showBanner("AUTHORIZATION FAILED", "CONTACT THE HOST OR USE ACCOUNT RECOVERY", colors.red, 8)
        elseif details.code == "client_update_required" then
            connected = false
            accessState = "code_error"
            showBanner("CLIENT UPDATE REQUIRED", "PRESS U TO INSTALL v" .. tostring(details.requiredVersion or "0.5.0"), colors.orange, 8)
        elseif request and (request.kind == "buy_core"
            or request.kind == "buy_upgrade"
            or request.kind == "prestige") then
            showBanner("PURCHASE REJECTED", errorMessage, colors.red, 4)
        else
            setNotice(errorMessage, colors.red)
        end
        if tostring(errorMessage):find("Session expired", 1, true)
            or details.code == "session_revoked" then
            connected = false
            sessionToken = nil
            accessState = "connecting"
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

local function framedPanel(target, x1, y1, x2, y2, border, background, accent)
    local screenWidth, screenHeight = target.getSize()
    x1 = common.clamp(math.floor(x1), 1, screenWidth)
    x2 = common.clamp(math.floor(x2), x1, screenWidth)
    y1 = common.clamp(math.floor(y1), 1, screenHeight)
    y2 = common.clamp(math.floor(y2), y1, screenHeight)
    border = border or colors.gray
    background = background or colors.black

    paintutils.drawFilledBox(x1, y1, x2, y2, border)
    if x2 - x1 >= 2 and y2 - y1 >= 2 then
        paintutils.drawFilledBox(x1 + 1, y1 + 1, x2 - 1, y2 - 1, background)
    end
    if accent then
        paintutils.drawFilledBox(x1, y1, x1, y2, accent)
    end
end

local function connectionStatus()
    if not connected then
        if accessState == "pending" then
            return "PENDING", colors.orange
        elseif accessState ~= "connecting" then
            return accessState:upper(), colors.red
        end
        return "OFFLINE", colors.red
    elseif server.paused then
        return "PAUSED", colors.orange
    end
    return "ONLINE #" .. tostring(serverId or "?"), colors.lime
end

local function navigationTop(height)
    return height >= 16 and height - 2 or height
end

local function noticeArea(height)
    local bottom = navigationTop(height) - 1
    if bottom < 4 then
        return bottom, bottom
    end
    local rows = height >= 13 and 2 or 1
    return math.max(4, bottom - rows + 1), bottom
end

local function baseScreen(target, title, showBalance)
    local width, height = target.getSize()
    target.setBackgroundColor(colors.black)
    target.setTextColor(colors.white)
    target.clear()
    paintutils.drawFilledBox(1, 1, width, 1, colors.blue)
    local status, statusColor = connectionStatus()
    local header = common.NETWORK_LABEL .. " // " .. title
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
    local footerTop = noticeArea(height)
    return width, height, math.min(height, 4), math.max(4, footerTop - 1)
end

local function drawNavigation(target, display, width, height)
    local y1 = navigationTop(height)
    local y2 = height
    local each = math.max(4, math.floor(width / #PAGE_ORDER))
    paintutils.drawFilledBox(1, y1, width, y2, colors.black)
    for index, pageName in ipairs(PAGE_ORDER) do
        local x1 = (index - 1) * each + 1
        local x2 = index == #PAGE_ORDER and width or math.min(width, x1 + each - 1)
        if index < #PAGE_ORDER then
            x2 = math.max(x1, x2 - 1)
        end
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
    local y1, y2 = noticeArea(height)
    if y1 < 1 or y2 < y1 then
        return
    end

    local panelColor = current and current.color or colors.blue
    local title = current and current.title or "SYSTEM STATUS"
    local detail = current and current.detail or notice
    local titleForeground = panelColor == colors.gray and colors.white or colors.black
    paintutils.drawFilledBox(1, y1, width, y1, panelColor)
    writeAt(target, centeredX(width, title), y1, title, titleForeground, panelColor, width)

    if y2 > y1 then
        paintutils.drawFilledBox(1, y1 + 1, width, y2, colors.black)
        paintutils.drawFilledBox(1, y1 + 1, 1, y2, panelColor)
        paintutils.drawFilledBox(width, y1 + 1, width, y2, panelColor)
        detail = tostring(detail or ""):gsub("^%s+", ""):gsub("%s+$", "")
        local available = math.max(1, width - 4)
        if #detail > available then
            detail = detail:sub(1, math.max(1, available - 3)) .. "..."
        end
        writeAt(
            target,
            centeredX(width, detail),
            y1 + 1,
            detail,
            current and colors.white or noticeColor,
            colors.black,
            available
        )
    end
end

local function finishScreen(target, display, width, height)
    drawNavigation(target, display, width, height)
    drawBanner(target, width, height)
end

local function drawNoAccount(target, display, title)
    local width, height, top, bottom = baseScreen(target, title, false)
    local line = accessState == "pending" and "WAITING FOR HOST APPROVAL"
        or accessState == "banned" and "ACCOUNT BANNED"
        or accessState == "suspended" and "ACCOUNT SUSPENDED"
        or accessState == "denied" and "TERMINAL DENIED"
        or accessState == "revoked" and "COMPUTER REVOKED"
        or accessState == "auth_failed" and "AUTHORIZATION FAILED"
        or serverId and "INITIALIZING NETWORK..."
        or "HOST OFFLINE"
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
    if top + 2 <= bottom then
        local critical = math.floor(((tonumber(account.criticalChance) or 0) * 100) + 0.5)
        local chainText = "OFF"
        if tonumber(account.chainInterval) and tonumber(account.chainInterval) > 0 then
            chainText = tostring(account.chainProgress or 0) .. "/" .. tostring(account.chainInterval)
        end
        writeAt(
            target,
            2,
            top + 2,
            "CRIT " .. tostring(critical) .. "% x4  //  CHAIN " .. chainText,
            colors.purple,
            colors.black,
            width - 3
        )
    end
    if queuedHackClicks > 0 and top + 3 <= bottom then
        writeAt(
            target,
            2,
            top + 3,
            "LOCAL CLICK QUEUE  " .. common.formatNumber(queuedHackClicks),
            colors.yellow,
            colors.black,
            width - 3
        )
    end

    local enabled = isPlayable()
    local label = not connected and "HOST OFFLINE"
        or server.paused and "HOST PAUSED"
        or "EXECUTE HACK  +" .. common.formatNumber(account.clickValue)
    local buttonTop = math.min(bottom, top + 4)
    local buttonBottom = math.max(buttonTop, bottom - 1)
    button(target, display, "click", 3, buttonTop, width - 2, buttonBottom, label, colors.cyan, enabled)
    finishScreen(target, display, width, height)
end

local function drawCores(target, display)
    if not account then
        drawNoAccount(target, display, "CORE MARKET")
        return
    end
    local width, height, top, bottom = baseScreen(target, "CORE MARKET", true)
    local cores = account.cores or {}
    local listTop = math.min(bottom, top + 2)
    local listBottom = math.max(listTop, bottom)
    local availableRows = math.max(1, listBottom - listTop + 1)
    local columns = width >= 48 and 2 or 1
    local cardRows = availableRows >= 8 and 4 or math.max(3, math.min(4, availableRows))
    local gridRows = math.max(1, math.floor(availableRows / cardRows))
    local perPage = math.max(1, columns * gridRows)
    local maxPage = math.max(1, math.ceil(#cores / perPage))
    corePage = common.clamp(corePage, 1, maxPage)
    local first = (corePage - 1) * perPage + 1
    local last = math.min(#cores, first + perPage - 1)
    local visibleCount = math.max(0, last - first + 1)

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

    local pagerY = math.min(bottom, top + 1)
    if maxPage > 1 then
        button(target, display, "core_prev", 2, pagerY, 9, pagerY, "< PREV", colors.blue, corePage > 1)
        local pageText = "CORE CATALOG  //  PAGE " .. corePage .. "/" .. maxPage
        writeAt(target, centeredX(width, pageText), pagerY, pageText, colors.lightGray)
        button(target, display, "core_next", width - 8, pagerY, width - 1, pagerY, "NEXT >", colors.blue, corePage < maxPage)
    else
        local catalogText = tostring(#cores) .. " CORE TYPES  //  SELECT A FRAMED BUY CONTROL"
        writeAt(target, centeredX(width, catalogText), pagerY, catalogText, colors.gray, colors.black, width - 2)
    end

    local contentLeft = 2
    local contentRight = width - 1
    local horizontalGap = columns > 1 and 1 or 0
    local contentWidth = math.max(1, contentRight - contentLeft + 1)
    local cardWidth = math.max(8, math.floor((contentWidth - horizontalGap * (columns - 1)) / columns))
    local usedRows = math.max(1, math.ceil(math.max(1, visibleCount) / columns))
    local spareRows = math.max(0, availableRows - usedRows * cardRows)
    local verticalGap = math.floor(spareRows / (usedRows + 1))
    local startY = listTop + verticalGap

    for index = first, last do
        local core = cores[index]
        local position = index - first
        local row = math.floor(position / columns)
        local column = position % columns
        local itemsBeforeRow = row * columns
        local itemsInRow = math.min(columns, visibleCount - itemsBeforeRow)
        local rowWidth = itemsInRow * cardWidth + math.max(0, itemsInRow - 1) * horizontalGap
        local rowStart = contentLeft + math.floor((contentWidth - rowWidth) / 2)
        local x1 = rowStart + column * (cardWidth + horizontalGap)
        local x2 = math.min(contentRight, x1 + cardWidth - 1)
        local y1 = startY + row * (cardRows + verticalGap)
        local y2 = math.min(listBottom, y1 + cardRows - 1)
        local owned = "x" .. tostring(core.owned)
        local rate = "+" .. common.formatNumber(core.rate) .. "/S EACH"
        local accent = colorByName(core.color, colors.cyan)
        framedPanel(target, x1, y1, x2, y2, colors.gray, colors.black, accent)
        writeAt(
            target,
            x1 + 2,
            y1,
            core.name,
            accent,
            colors.gray,
            math.max(1, x2 - x1 - #owned - 3)
        )
        writeAt(target, math.max(x1 + 2, x2 - #owned), y1, owned, colors.white, colors.gray, #owned)

        local quote = displayUtil.coreQuote(core, buyAmount, account.data, isPlayable())
        local background = quote.state == "affordable" and colors.lime
            or quote.state == "short" and colors.red
            or colors.gray
        local label
        if quote.state == "offline" then
            label = "HOST OFFLINE"
        elseif quote.state == "locked" then
            label = "LOCK " .. common.formatNumber(core.unlock) .. " LIFETIME"
        elseif buyAmount == "max" and quote.quantity > 0 then
            label = "BUY x" .. tostring(quote.quantity) .. "  " .. common.formatNumber(quote.cost)
        elseif quote.state == "short" then
            label = "SHORT " .. common.formatNumber(quote.short)
        else
            label = "BUY x" .. tostring(quote.quantity) .. "  " .. common.formatNumber(quote.cost)
        end

        local purchaseY = math.max(y1, y2 - 1)
        if y1 + 1 < purchaseY then
            local detail = quote.state == "locked"
                and ("UNLOCK AT " .. common.formatNumber(core.unlock) .. " LIFETIME")
                or (rate .. "  //  COST " .. common.formatNumber(quote.cost))
            writeAt(
                target,
                x1 + 2,
                y1 + 1,
                detail,
                quote.state == "locked" and colors.orange or colors.lightGray,
                colors.black,
                math.max(1, x2 - x1 - 2)
            )
        end
        button(
            target,
            display,
            "buy_core",
            x1 + 1,
            purchaseY,
            x2 - 1,
            purchaseY,
            label,
            background,
            isPlayable() and core.unlocked == true,
            core.id
        )
    end

    if #cores == 0 then
        writeAt(target, 2, math.floor((listTop + listBottom) / 2), "Waiting for the host core catalog...", colors.orange)
    end
    finishScreen(target, display, width, height)
end

local UPGRADE_SHORT_NAMES = {
    click = "CLICK PAYLOAD",
    critical = "CRITICAL EXPLOIT",
    chain = "EXPLOIT CHAIN",
    overclock = "CORE OVERCLOCK",
    cooling = "COOLING ARRAY",
    fabrication = "FAB OPTIMIZER",
}

local function drawPower(target, display)
    if not account then
        drawNoAccount(target, display, "UPGRADES")
        return
    end
    local width, height, top, bottom = baseScreen(target, "UPGRADES", true)
    local each = math.max(5, math.floor(width / #UPGRADE_CATEGORIES))
    paintutils.drawFilledBox(1, top, width, top, colors.black)
    for index, category in ipairs(UPGRADE_CATEGORIES) do
        local x1 = (index - 1) * each + 1
        local x2 = index == #UPGRADE_CATEGORIES and width or math.min(width, x1 + each - 1)
        if index < #UPGRADE_CATEGORIES then
            x2 = math.max(x1, x2 - 1)
        end
        button(
            target,
            display,
            "upgrade_category",
            x1,
            top,
            x2,
            top,
            category.name,
            upgradeCategory == category.id and colors.purple or colors.blue,
            true,
            category.id
        )
    end

    local categoryUpgrades = {}
    for _, upgrade in ipairs(account.upgrades or {}) do
        if upgrade.category == upgradeCategory then
            categoryUpgrades[#categoryUpgrades + 1] = upgrade
        end
    end

    local listTop = math.min(bottom, top + 1)
    local listBottom = math.max(listTop, bottom)
    local columns = width >= 48 and 2 or 1
    local cardRows = columns > 1 and 5 or 4
    local availableRows = math.max(1, listBottom - listTop + 1)
    local gridRows = math.max(1, math.floor(availableRows / cardRows))
    local perPage = math.max(1, columns * gridRows)
    local maxPage = math.max(1, math.ceil(#categoryUpgrades / perPage))
    local footerY
    if maxPage > 1 and availableRows > cardRows then
        footerY = listBottom
        listBottom = listBottom - 1
        availableRows = math.max(1, listBottom - listTop + 1)
        gridRows = math.max(1, math.floor(availableRows / cardRows))
        perPage = math.max(1, columns * gridRows)
        maxPage = math.max(1, math.ceil(#categoryUpgrades / perPage))
    end
    upgradePage = common.clamp(upgradePage, 1, maxPage)
    local first = (upgradePage - 1) * perPage + 1
    local last = math.min(#categoryUpgrades, first + perPage - 1)
    local visibleCount = math.max(0, last - first + 1)

    local contentLeft = 2
    local contentRight = width - 1
    local horizontalGap = columns > 1 and 1 or 0
    local contentWidth = math.max(1, contentRight - contentLeft + 1)
    local cardWidth = math.max(8, math.floor((contentWidth - horizontalGap * (columns - 1)) / columns))
    local usedRows = math.max(1, math.ceil(math.max(1, visibleCount) / columns))
    local spareRows = math.max(0, availableRows - usedRows * cardRows)
    local verticalGap = math.floor(spareRows / (usedRows + 1))
    local startY = listTop + verticalGap

    local function upgradeCard(x1, y1, x2, y2, upgrade)
        local levelText = "LV." .. tostring(upgrade.level)
        if upgrade.maxLevel then
            levelText = levelText .. "/" .. tostring(upgrade.maxLevel)
        end
        local accent = colorByName(upgrade.color, colors.cyan)
        framedPanel(target, x1, y1, x2, y2, colors.gray, colors.black, accent)
        local upgradeName = tostring(upgrade.name):upper()
        if x2 - x1 + 1 < 30 then
            upgradeName = UPGRADE_SHORT_NAMES[upgrade.id] or upgradeName
        end
        writeAt(
            target,
            x1 + 2,
            y1,
            upgradeName,
            accent,
            colors.gray,
            math.max(1, x2 - x1 - #levelText - 3)
        )
        writeAt(target, math.max(x1 + 2, x2 - #levelText), y1, levelText, colors.white, colors.gray, #levelText)

        local purchaseY = math.max(y1, y2 - 1)
        if y1 + 1 < purchaseY then
            local currentText = "NOW  " .. tostring(upgrade.effect)
            if y1 + 2 >= purchaseY then
                currentText = upgrade.maxed
                    and ("MAX  " .. tostring(upgrade.effect))
                    or (tostring(upgrade.effect) .. "  >  " .. tostring(upgrade.nextEffect))
            end
            writeAt(
                target,
                x1 + 2,
                y1 + 1,
                currentText,
                colors.lightGray,
                colors.black,
                math.max(1, x2 - x1 - 2)
            )
        end
        if y1 + 2 < purchaseY then
            local nextText = upgrade.maxed and "MAXIMUM EFFECT REACHED"
                or "NEXT " .. tostring(upgrade.nextEffect)
            writeAt(
                target,
                x1 + 2,
                y1 + 2,
                nextText,
                upgrade.maxed and colors.lime or colors.cyan,
                colors.black,
                math.max(1, x2 - x1 - 2)
            )
        end

        local state, short
        if upgrade.maxed then
            state, short = "maxed", 0
        elseif not upgrade.unlocked then
            state, short = "locked", math.max(0, (upgrade.unlock or 0) - (account.lifetimeData or 0))
        else
            state, short = displayUtil.affordability(account.data, upgrade.cost, true, isPlayable())
        end
        local background = state == "affordable" and colors.lime
            or state == "short" and colors.red
            or colors.gray
        local label
        if state == "maxed" then
            label = "MAX LEVEL"
        elseif state == "locked" then
            label = "LOCK " .. common.formatNumber(upgrade.unlock) .. " LIFETIME"
        elseif state == "offline" then
            label = "HOST OFFLINE"
        elseif state == "short" then
            label = "SHORT " .. common.formatNumber(short)
        else
            label = "BUY  " .. common.formatNumber(upgrade.cost) .. " DATA"
        end
        button(
            target,
            display,
            "buy_upgrade",
            x1 + 1,
            purchaseY,
            x2 - 1,
            purchaseY,
            label,
            background,
            isPlayable() and upgrade.unlocked and not upgrade.maxed,
            upgrade.id
        )
    end

    for index = first, last do
        local position = index - first
        local row = math.floor(position / columns)
        local column = position % columns
        local itemsBeforeRow = row * columns
        local itemsInRow = math.min(columns, visibleCount - itemsBeforeRow)
        local rowWidth = itemsInRow * cardWidth + math.max(0, itemsInRow - 1) * horizontalGap
        local rowStart = contentLeft + math.floor((contentWidth - rowWidth) / 2)
        local x1 = rowStart + column * (cardWidth + horizontalGap)
        local x2 = math.min(contentRight, x1 + cardWidth - 1)
        local y1 = startY + row * (cardRows + verticalGap)
        local y2 = math.min(listBottom, y1 + cardRows - 1)
        upgradeCard(x1, y1, x2, y2, categoryUpgrades[index])
    end

    if #categoryUpgrades == 0 then
        writeAt(target, 2, listTop, "Host update required for this upgrade category.", colors.orange, colors.black, width - 3)
    end
    if maxPage > 1 then
        footerY = footerY or listBottom
        button(target, display, "upgrade_prev", 2, footerY, 9, footerY, "< PREV", colors.blue, upgradePage > 1)
        local pageText = "PAGE " .. upgradePage .. "/" .. maxPage
        writeAt(target, centeredX(width, pageText), footerY, pageText, colors.lightGray)
        button(target, display, "upgrade_next", width - 8, footerY, width - 1, footerY, "NEXT >", colors.blue, upgradePage < maxPage)
    end
    finishScreen(target, display, width, height)
end

local function drawProgress(target, display)
    if not account then
        drawNoAccount(target, display, "SYSTEM REBOOT")
        return
    end
    local width, height, top, bottom = baseScreen(target, "SYSTEM REBOOT", true)
    local requirement = tonumber(account.prestigeRequirement) or 0
    local earned = tonumber(account.runDataEarned) or 0
    local ready = account.canPrestige == true
    writeAt(
        target,
        2,
        top,
        "PRESTIGE " .. tostring(account.prestigeCount or 0)
            .. "  //  PERMANENT OUTPUT x"
            .. string.format("%.2f", tonumber(account.prestigeMultiplier) or 1),
        colors.magenta,
        colors.black,
        width - 3
    )
    if top + 1 <= bottom then
        writeAt(
            target,
            2,
            top + 1,
            "RUN DATA " .. common.formatNumber(earned)
                .. " / " .. common.formatNumber(requirement),
            ready and colors.lime or colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if top + 2 <= bottom then
        writeAt(
            target,
            2,
            top + 2,
            "RUN TIME " .. common.formatDuration(account.runActiveSeconds or 0)
                .. "  //  BEST "
                .. (account.fastestPrestigeSeconds
                    and common.formatDuration(account.fastestPrestigeSeconds) or "NONE"),
            colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if dailyTask and top + 4 <= bottom then
        writeAt(
            target,
            2,
            top + 4,
            "DAILY: " .. tostring(dailyTask.name):upper()
                .. "  " .. common.formatNumber(dailyTask.progress)
                .. "/" .. common.formatNumber(dailyTask.target),
            dailyTask.completed and colors.lime or colors.cyan,
            colors.black,
            width - 3
        )
        if top + 5 <= bottom then
            writeAt(
                target,
                2,
                top + 5,
                "REWARD " .. common.formatNumber(dailyTask.reward)
                    .. "  //  STREAK " .. tostring(dailyTask.streak or 0),
                colors.lightGray,
                colors.black,
                width - 3
            )
        end
    end
    if achievements and top + 7 <= bottom then
        writeAt(
            target,
            2,
            top + 7,
            "ACHIEVEMENT POINTS " .. common.formatNumber(achievements.points or 0)
                .. "  //  TITLE " .. tostring(achievements.selectedTitle or "NONE"),
            colors.yellow,
            colors.black,
            width - 3
        )
    end
    button(
        target,
        display,
        "prestige",
        2,
        math.max(top, bottom - 1),
        width - 1,
        bottom,
        ready and prestigeConfirmUntil and os.clock() < prestigeConfirmUntil
            and "TAP AGAIN: RESET CORES + UPGRADES"
            or ready and "PREVIEW SYSTEM REBOOT"
            or ("SHORT " .. common.formatNumber(math.max(0, requirement - earned)) .. " RUN DATA"),
        ready and colors.magenta or colors.red,
        isPlayable(),
        nil
    )
    finishScreen(target, display, width, height)
end

local function leaderboardValue(categoryId, value)
    if categoryId == "fastest_prestige" then
        return common.formatDuration(value)
    end
    return common.formatNumber(value)
end

local function drawLeaderboard(target, display)
    local categories = leaderboardCategories
    if #categories == 0 then
        categories = { "lifetime" }
    end
    leaderboardCategoryIndex = common.clamp(
        leaderboardCategoryIndex,
        1,
        #categories
    )
    local categoryId = categories[leaderboardCategoryIndex]
    local rows = leaderboards[categoryId]
    if type(rows) ~= "table" and categoryId == "lifetime" then
        rows = {}
        for index, oldRow in ipairs(leaderboard) do
            rows[index] = {
                rank = index,
                name = oldRow.name,
                value = oldRow.lifetimeData,
                movement = 0,
            }
        end
    end
    rows = type(rows) == "table" and rows or {}
    local categoryName = categoryId:gsub("_", " "):upper()
    local width, height, top, bottom = baseScreen(target, categoryName, account ~= nil)
    button(target, display, "rank_prev", 2, top, 9, top, "< BOARD", colors.blue, #categories > 1)
    local pageText = tostring(leaderboardCategoryIndex) .. "/" .. tostring(#categories)
    writeAt(target, centeredX(width, pageText), top, pageText, colors.lightGray)
    button(target, display, "rank_next", width - 8, top, width - 1, top, "BOARD >", colors.blue, #categories > 1)
    local maxRows = math.max(1, bottom - top - 1)
    for index = 1, math.min(#rows, maxRows) do
        local row = rows[index]
        local y = top + index
        local movement = tonumber(row.movement) or 0
        local moveText = movement > 0 and (" UP" .. movement)
            or movement < 0 and (" DN" .. math.abs(movement)) or ""
        local name = tostring(row.rank or index) .. ". " .. tostring(row.name) .. moveText
        writeAt(target, 2, y, name, index == 1 and colors.yellow or colors.cyan, colors.black, math.max(1, width - 15))
        local amount = leaderboardValue(categoryId, row.value)
        writeAt(target, math.max(2, width - #amount - 1), y, amount, colors.white)
    end
    local placement = leaderboardPlacements[categoryId]
    if placement and bottom > top + 1 then
        local text = "YOUR RANK #" .. tostring(placement.rank)
            .. "  //  " .. leaderboardValue(categoryId, placement.value)
        writeAt(target, 2, bottom, text, colors.lime, colors.black, width - 3)
    elseif #rows == 0 then
        writeAt(target, 2, math.min(bottom, top + 2), connected and "No ranked nodes yet" or "Host offline", connected and colors.lightGray or colors.red)
    end
    finishScreen(target, display, width, height)
end

local function drawPinPad(target, display, width, height, top, bottom)
    writeAt(
        target,
        centeredX(width, "ENTER NEW SIX-DIGIT PIN"),
        top,
        "ENTER NEW SIX-DIGIT PIN",
        colors.cyan
    )
    local shown = string.rep("*", #(pinEntry or ""))
    writeAt(target, centeredX(width, shown .. "_"), top + 1, shown .. "_", colors.white)
    local digits = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "C", "0", "<" }
    local keypadTop = top + 3
    local keypadBottom = math.max(keypadTop + 3, bottom - 2)
    local rowHeight = math.max(1, math.floor((keypadBottom - keypadTop + 1) / 4))
    local columnWidth = math.max(3, math.floor((width - 4) / 3))
    for index, digit in ipairs(digits) do
        local row = math.floor((index - 1) / 3)
        local column = (index - 1) % 3
        local x1 = 2 + column * columnWidth
        local x2 = column == 2 and width - 1 or x1 + columnWidth - 2
        local y1 = keypadTop + row * rowHeight
        local y2 = math.min(keypadBottom, y1 + rowHeight - 1)
        local action = digit == "C" and "pin_cancel"
            or digit == "<" and "pin_back"
            or "pin_digit"
        button(
            target,
            display,
            action,
            x1,
            y1,
            x2,
            y2,
            digit,
            digit == "C" and colors.red or digit == "<" and colors.orange or colors.blue,
            true,
            digit
        )
    end
    button(
        target,
        display,
        "pin_save",
        2,
        bottom - 1,
        width - 1,
        bottom,
        #(pinEntry or "") == 6 and "SAVE COMMUNITY PIN" or "ENTER SIX DIGITS",
        #(pinEntry or "") == 6 and colors.lime or colors.gray,
        #(pinEntry or "") == 6
    )
    finishScreen(target, display, width, height)
end

local function drawAccess(target, display)
    if not account then
        drawNoAccount(target, display, "COMMUNITY ACCESS")
        return
    end
    local width, height, top, bottom = baseScreen(target, "COMMUNITY ACCESS", true)
    if pinEntry ~= nil then
        drawPinPad(target, display, width, height, top, bottom)
        return
    end
    if quickLoginExpiresAt and common.now() >= quickLoginExpiresAt then
        quickLoginCode = nil
        quickLoginExpiresAt = nil
    end
    writeAt(target, 2, top, "ACCOUNT ID  " .. tostring(account.id), colors.cyan, colors.black, width - 3)
    if top + 1 <= bottom then
        writeAt(
            target,
            2,
            top + 1,
            "PERMANENT CODE  " .. tostring(communityAccessCode
                or (account.communityCodeSet and "ACTIVE - REGENERATE TO VIEW" or "NOT CREATED")),
            communityAccessCode and colors.yellow or colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if top + 2 <= bottom then
        writeAt(
            target,
            2,
            top + 2,
            "QUICK LOGIN  " .. tostring(quickLoginCode or "NONE"),
            quickLoginCode and colors.yellow or colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if top + 3 <= bottom then
        writeAt(
            target,
            2,
            top + 3,
            "PIN " .. (account.pinSet and "SET" or "NOT SET")
                .. "  //  PUBLIC NAME "
                .. (account.leaderboardAnonymous and "ANONYMOUS" or "VISIBLE"),
            colors.lightGray,
            colors.black,
            width - 3
        )
    end
    if achievements and top + 4 <= bottom then
        writeAt(
            target,
            2,
            top + 4,
            "SHOWCASE TITLE  " .. tostring(achievements.selectedTitle or "NONE"),
            colors.yellow,
            colors.black,
            width - 3
        )
    end
    local firstY = math.max(top + 5, bottom - 3)
    local half = math.floor(width / 2)
    button(target, display, "quick_login", 2, firstY, half - 1, firstY + 1, "NEW QUICK CODE", colors.yellow, isPlayable())
    button(target, display, "community_code", half + 1, firstY, width - 1, firstY + 1, "NEW ACCESS CODE", colors.orange, isPlayable())
    button(target, display, "pin_begin", 2, firstY + 2, math.floor(width / 3), bottom, "SET PIN", colors.cyan, isPlayable())
    button(target, display, "privacy", math.floor(width / 3) + 2, firstY + 2, math.floor(width * 2 / 3), bottom, "PRIVACY", colors.purple, isPlayable())
    button(target, display, "title_next", math.floor(width * 2 / 3) + 2, firstY + 2, width - 1, bottom, "NEXT TITLE", colors.blue, isPlayable())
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
        { "PRESTIGE", tostring(account.prestigeCount or 0) .. "  x" .. string.format("%.2f", account.prestigeMultiplier or 1) },
        { "CURRENT DATA", common.formatNumber(account.data) },
        { "LIFETIME DATA", common.formatNumber(account.lifetimeData) },
        { "TOTAL CLICKS", common.formatNumber(account.totalClicks) },
        { "CLICK POWER", common.formatNumber(account.clickValue) },
        { "CRITICAL", tostring(math.floor(((account.criticalChance or 0) * 100) + 0.5)) .. "% x4" },
        { "CRITICAL HITS", common.formatNumber(account.criticalHits or 0) },
        { "CHAIN BURSTS", common.formatNumber(account.chainBursts or 0) },
        { "CORE OUTPUT", common.formatNumber(account.coreRate) .. "/s" },
        { "OVERCLOCK", "x" .. tostring(account.overclockMultiplier) },
        { "CORE DISCOUNT", tostring(math.floor(((account.fabricationDiscount or 0) * 100) + 0.5)) .. "%" },
        { "NETWORK WORTH", common.formatNumber(account.networkWorth or 0) },
        { "ACHIEVEMENTS", common.formatNumber(account.achievementPoints or 0) .. " PTS" },
        { "TASK STREAK", tostring(account.taskStreak or 0) },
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
    if transferExpiresAt and common.now() >= transferExpiresAt then
        transferCode = nil
        transferExpiresAt = nil
    end
    local width, height, top, bottom = baseScreen(target, "NETWORK", account ~= nil)
    local status = connected and (server.paused and "PAUSED" or "ONLINE")
        or accessState == "pending" and "PENDING"
        or accessState:upper()
    local statusColor = connected and (server.paused and colors.orange or colors.lime)
        or accessState == "pending" and colors.orange or colors.red
    local fingerprint = config.hostFingerprint or server.hostFingerprint or "UNVERIFIED"
    local lines = {
        { "STATUS", status, statusColor },
        { "ACCOUNT", account and account.id or "PENDING", colors.white },
        { "COMPUTER", "#" .. tostring(os.getComputerID()), colors.white },
        { "HOST", serverId and ("#" .. serverId) or "NOT FOUND", colors.white },
        { "FINGERPRINT", fingerprint, colors.white },
        { "PLAYERS", tostring(server.accounts or 0), colors.white },
        { "JOIN POLICY", server.joinApproval == false and "OPEN" or "APPROVAL / INVITE", colors.white },
        { "MOVE CODE", transferCode or "NONE", transferCode and colors.yellow or colors.gray },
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
    local each = math.max(6, math.floor((width - 2) / 4))
    button(target, display, "reconnect", 2, buttonY, 1 + each, buttonBottom, "RECONNECT", colors.lightBlue, true)
    button(
        target,
        display,
        "create_transfer",
        2 + each,
        buttonY,
        1 + each * 2,
        buttonBottom,
        "TRANSFER",
        colors.yellow,
        connected and account ~= nil
    )
    button(target, display, "configure", 2 + each * 2, buttonY, 1 + each * 3, buttonBottom, "MONITORS", colors.purple, true)
    button(target, display, "update", 2 + each * 3, buttonY, width - 1, buttonBottom, "UPDATE", colors.cyan, true)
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
    elseif page == "progress" then
        drawProgress(target, display)
    elseif page == "rank" then
        drawLeaderboard(target, display)
    elseif page == "access" then
        drawAccess(target, display)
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
    local status = connected and (server.paused and "PAUSED" or "ONLINE")
        or accessState == "pending" and "PENDING"
        or accessState:upper()
    local statusColor = connected and (server.paused and colors.orange or colors.lime)
        or accessState == "pending" and colors.orange or colors.red
    local mainMonitor = config.primaryMonitor or "NONE"

    nativeTerm.setBackgroundColor(colors.black)
    nativeTerm.setTextColor(colors.white)
    nativeTerm.clear()
    writeAt(nativeTerm, 1, 1, string.rep(" ", width), colors.white, colors.blue)
    writeAt(nativeTerm, 2, 1, common.NETWORK_LABEL .. " // CLIENT", colors.cyan, colors.blue, math.max(1, width - #status - 5))
    writeAt(nativeTerm, math.max(2, width - #status), 1, status, statusColor, colors.blue)

    writeAt(nativeTerm, 2, 3, account and account.displayName or config.playerName, colors.cyan, colors.black, math.max(1, width - 18))
    writeAt(
        nativeTerm,
        math.max(2, width - #(account and account.rank or "CONNECTING") - 1),
        3,
        account and account.rank or "CONNECTING",
        colors.lightGray
    )
    writeAt(nativeTerm, 2, 5, "DATA", colors.lightGray)
    writeAt(nativeTerm, 12, 5, account and common.formatNumber(account.data) or "--", colors.white)
    writeAt(nativeTerm, math.max(25, math.floor(width / 2)), 5, "OUTPUT", colors.lightGray)
    writeAt(
        nativeTerm,
        math.max(34, math.floor(width / 2) + 9),
        5,
        account and (common.formatNumber(account.coreRate) .. "/s") or "--",
        colors.cyan,
        colors.black,
        math.max(1, width - 34)
    )
    writeAt(nativeTerm, 2, 6, "HACK POWER", colors.lightGray)
    writeAt(nativeTerm, 12, 6, account and ("+" .. common.formatNumber(account.clickValue)) or "--", colors.white)
    writeAt(nativeTerm, math.max(25, math.floor(width / 2)), 6, "COMPUTER", colors.lightGray)
    writeAt(nativeTerm, math.max(34, math.floor(width / 2) + 9), 6, "#" .. tostring(os.getComputerID()), colors.white)
    writeAt(nativeTerm, 2, 7, "HOST", colors.lightGray)
    writeAt(nativeTerm, 12, 7, serverId and ("#" .. tostring(serverId)) or "SEARCHING", colors.white)
    writeAt(nativeTerm, math.max(25, math.floor(width / 2)), 7, "MAIN", colors.lightGray)
    writeAt(
        nativeTerm,
        math.max(34, math.floor(width / 2) + 9),
        7,
        mainMonitor,
        colors.white,
        colors.black,
        math.max(1, width - 34)
    )

    local quickTop = math.min(height, 9)
    local quickBottom = math.min(height, 11)
    button(
        nativeTerm,
        "__terminal",
        "click",
        2,
        quickTop,
        width - 1,
        quickBottom,
        isPlayable() and ("QUICK HACK  +" .. common.formatNumber(account.clickValue)) or "HOST OFFLINE",
        colors.cyan,
        isPlayable()
    )

    local controlsTop = math.min(height, 13)
    local controlsBottom = math.min(height, 15)
    local each = math.max(6, math.floor((width - 2) / 4))
    button(nativeTerm, "__terminal", "terminal_mode", 2, controlsTop, 1 + each, controlsBottom, "MODE", colors.purple, true)
    button(nativeTerm, "__terminal", "configure", 2 + each, controlsTop, 1 + each * 2, controlsBottom, "MONITORS", colors.blue, true)
    button(nativeTerm, "__terminal", "reconnect", 2 + each * 2, controlsTop, 1 + each * 3, controlsBottom, "RECONNECT", colors.lightBlue, true)
    button(nativeTerm, "__terminal", "update", 2 + each * 3, controlsTop, width - 1, controlsBottom, "UPDATE", colors.lime, true)

    if height >= 17 then
        writeAt(
            nativeTerm,
            2,
            17,
            "MODE " .. tostring(config.terminalMode):upper()
                .. "  //  " .. tostring(monitorCount) .. " MONITOR(S)  //  T CYCLES MODE",
            colors.cyan,
            colors.black,
            width - 2
        )
    end
end

local function renderAll()
    hitboxes = {}
    local monitorCount = activeMonitorCount()
    if monitorCount == 0 or config.terminalMode == "full" then
        renderOn(nativeTerm, "__terminal", "mirror")
    elseif config.terminalMode == "profile" then
        renderOn(nativeTerm, "__terminal", "stats")
    elseif config.terminalMode == "network" then
        renderOn(nativeTerm, "__terminal", "status")
    else
        renderTerminalStatus(monitorCount)
    end
    if monitorCount > 0 and config.terminalMode ~= "companion" then
        local width = nativeTerm.getSize()
        button(
            nativeTerm,
            "__terminal",
            "terminal_mode",
            math.max(2, width - 8),
            2,
            width - 1,
            2,
            "MODE",
            colors.purple,
            true
        )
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

local function flushHackQueue()
    if queuedHackClicks < 1 or not isPlayable() or pendingCount >= 32 then
        return
    end
    local count = math.min(100000, queuedHackClicks)
    local requestId = send("hack_batch", { count = count })
    if requestId then
        queuedHackClicks = queuedHackClicks - count
    end
end

local function performAction(key, payload)
    if key == "page" then
        page = payload
    elseif key == "click" then
        if isPlayable() then
            queuedHackClicks = math.min(9000000000000000, queuedHackClicks + 1)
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
    elseif key == "create_transfer" then
        if connected and account then
            send("create_transfer", {})
        end
    elseif key == "prestige" then
        if isPlayable() and account and account.canPrestige then
            if prestigeConfirmUntil and os.clock() < prestigeConfirmUntil then
                prestigeConfirmUntil = nil
                send("prestige", {})
            else
                prestigeConfirmUntil = os.clock() + 6
                showBanner(
                    "REBOOT PREVIEW",
                    "RESETS DATA, CORES, AND UPGRADES. KEEPS ID, LIFETIME, TITLES, AND +" ..
                        tostring(math.floor(((account.prestigeMultiplier or 1.25) - 0.75) * 100)) .. "% BONUS.",
                    colors.magenta,
                    6
                )
            end
        end
    elseif key == "quick_login" then
        if isPlayable() then
            send("create_quick_login", {})
        end
    elseif key == "community_code" then
        if isPlayable() then
            send("regenerate_community_code", {})
        end
    elseif key == "pin_begin" then
        pinEntry = ""
    elseif key == "pin_digit" then
        if pinEntry ~= nil and #pinEntry < 6 then
            pinEntry = pinEntry .. tostring(payload)
        end
    elseif key == "pin_back" then
        if pinEntry ~= nil then
            pinEntry = pinEntry:sub(1, -2)
        end
    elseif key == "pin_cancel" then
        pinEntry = nil
    elseif key == "pin_save" then
        if pinEntry and #pinEntry == 6 then
            send("set_pin", { pin = pinEntry })
        end
    elseif key == "privacy" then
        if isPlayable() then
            send("toggle_privacy", {})
        end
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
            send("set_title", { title = titles[(current % #titles) + 1] })
        else
            showBanner("NO TITLES YET", "UNLOCK ACHIEVEMENTS TO EARN SHOWCASE TITLES", colors.gray, 4)
        end
    elseif key == "rank_prev" then
        local count = math.max(1, #leaderboardCategories)
        leaderboardCategoryIndex = ((leaderboardCategoryIndex - 2) % count) + 1
    elseif key == "rank_next" then
        local count = math.max(1, #leaderboardCategories)
        leaderboardCategoryIndex = (leaderboardCategoryIndex % count) + 1
    elseif key == "upgrade_category" then
        upgradeCategory = payload
        upgradePage = 1
    elseif key == "upgrade_prev" then
        upgradePage = math.max(1, upgradePage - 1)
    elseif key == "upgrade_next" then
        upgradePage = upgradePage + 1
    elseif key == "terminal_mode" then
        local current = 1
        for index, mode in ipairs(TERMINAL_MODES) do
            if config.terminalMode == mode then
                current = index
                break
            end
        end
        local oldMode = config.terminalMode
        local oldUseTerminal = config.useTerminal
        config.terminalMode = TERMINAL_MODES[(current % #TERMINAL_MODES) + 1]
        config.useTerminal = config.terminalMode == "full"
        local saved, saveError = common.saveConfig(config)
        if not saved then
            config.terminalMode = oldMode
            config.useTerminal = oldUseTerminal
            setNotice("Could not save terminal mode: " .. tostring(saveError), colors.red)
        end
    elseif key == "core_prev" then
        corePage = math.max(1, corePage - 1)
    elseif key == "core_next" then
        corePage = corePage + 1
    elseif key == "reconnect" then
        connected = false
        sessionToken = nil
        serverId = config.hostId
        accessState = "connecting"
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
        flushHackQueue()
        renderAll()
        renderTimer = os.startTimer(0.25)
    elseif event[1] == "monitor_touch" then
        handleTouch(event[2], event[3], event[4])
        renderAll()
    elseif event[1] == "mouse_click" then
        handleTouch("__terminal", event[3], event[4])
        renderAll()
    elseif event[1] == "char" and pinEntry ~= nil then
        local digit = tostring(event[2] or ""):match("%d")
        if digit and #pinEntry < 6 then
            pinEntry = pinEntry .. digit
        end
        renderAll()
    elseif event[1] == "paste" and pinEntry ~= nil then
        pinEntry = (pinEntry .. tostring(event[2] or ""):gsub("%D", "")):sub(1, 6)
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
            page = "progress"
        elseif key == keys.five then
            page = "rank"
        elseif key == keys.six then
            page = "access"
        elseif key == keys.seven then
            page = "net"
        elseif key == keys.backspace and pinEntry ~= nil then
            pinEntry = pinEntry:sub(1, -2)
        elseif key == keys.enter and pinEntry ~= nil then
            if #pinEntry == 6 then
                performAction("pin_save")
            end
        elseif key == keys.space or (key == keys.enter and pinEntry == nil) then
            performAction("click")
        elseif key == keys.r then
            performAction("reconnect")
        elseif key == keys.m then
            performAction("configure")
        elseif key == keys.u then
            performAction("update")
        elseif key == keys.t then
            performAction("terminal_mode")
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
