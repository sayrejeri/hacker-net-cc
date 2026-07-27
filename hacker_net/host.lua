local common = dofile("/hacker_net/lib/common.lua")
local display = dofile("/hacker_net/lib/display.lua")
local economy = dofile("/hacker_net/game/economy.lua")
local security = dofile("/hacker_net/lib/security.lua")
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
        schema = 3,
        saveCounter = 0,
        nextAccountId = 1,
        accounts = {},
        paused = false,
        totalGenerated = 0,
        createdAt = common.now(),
    }
    loadedFrom = "new state"
end

state = security.normalizeState(state)
state.nextAccountId = tonumber(state.nextAccountId) or 1
state.paused = state.paused == true
state.totalGenerated = tonumber(state.totalGenerated) or 0
local configChangedForSecurity = false
if type(state.hostSecret) == "string" and state.hostSecret ~= "" then
    if config.hostSecret ~= state.hostSecret then
        config.hostSecret = state.hostSecret
        configChangedForSecurity = true
    end
else
    config.hostSecret = type(config.hostSecret) == "string"
        and config.hostSecret ~= "" and config.hostSecret or common.randomToken(32)
    state.hostSecret = config.hostSecret
end
if config.requireJoinApproval == nil then
    config.requireJoinApproval = true
    configChangedForSecurity = true
end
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
    security.normalizeAccount(account, id)
end
if configChangedForSecurity then
    local configSaved, configSaveError = common.saveConfig(config)
    if not configSaved then
        config.securityMigrationError = tostring(configSaveError)
    end
end

local hostname = config.hostname or common.DEFAULT_HOSTNAME
local hostFingerprint = security.hostFingerprint(state.hostSecret)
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
local selectedAccountId
local playerSection = "summary"
local playerSearch = ""
local selectedCoreIndex = 1
local selectedUpgradeIndex = 1
local securityPage = 1
local lastInviteCode
local displayPage = 1
local confirmation
local textInput
local activityLog = {}
local backupStatusCache = {}
local backupStatusCheckedAt = -100
local lastSaveStatus = {
    primary = "not saved yet",
    mirrored = #storage.backupMounts(),
    mirrorErrors = {},
}

local HOST_PAGE_ORDER = { "overview", "players", "security", "storage", "displays", "system" }
local HOST_PAGE_LABELS = {
    overview = "HOME",
    players = "PLAYERS",
    security = "SECURITY",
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
        local search = tostring(playerSearch or ""):lower()
        local matches = search == ""
            or tostring(account.displayName or ""):lower():find(search, 1, true) ~= nil
            or tostring(account.id or ""):lower():find(search, 1, true) ~= nil
            or tostring(account.computerId or ""):find(search, 1, true) ~= nil
        if matches then
            accounts[#accounts + 1] = account
        end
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

local function selectedAccount()
    if not selectedAccountId then
        return nil
    end
    return security.findAccount(state, selectedAccountId)
end

local function uniqueDisplayName(requested, senderId, excludeAccountId)
    local base = common.sanitizeName(requested, "Node " .. tostring(senderId))
    local lower = base:lower()
    for _, account in pairs(state.accounts) do
        if tostring(account.id) ~= tostring(excludeAccountId)
            and tostring(account.displayName):lower() == lower then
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
        hostFingerprint = hostFingerprint,
        joinApproval = config.requireJoinApproval ~= false,
    }
end

local function sendPacket(recipient, kind, payload, requestId)
    return rednet.send(recipient, common.packet(kind, payload, requestId, sessionTokens[recipient]), common.PROTOCOL)
end

local function sendSnapshot(recipient, requestId, notice, details, confirmedRequestIds, authentication)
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
        hostFingerprint = hostFingerprint,
        hostId = os.getComputerID(),
        authProof = authentication and authentication.hostProof or nil,
        authNonce = authentication and authentication.nonce or nil,
        clientSecret = authentication and authentication.clientSecret or nil,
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

local function mutate(recipient, requestId, mutation, purchaseType, itemId)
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
    if purchaseType then
        security.recordPurchase(account, purchaseType, itemId, details)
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

local function register(senderId, requestedName, method)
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
    security.normalizeAccount(state.accounts[key], senderId)
    security.recordAudit(
        state,
        "account_registered",
        state.accounts[key],
        "method=" .. tostring(method or "host approval")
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

local function rejectAccess(senderId, requestId, account)
    local status = tostring(account.accessStatus or "active")
    if status == "active" then
        return false
    end
    sessionTokens[senderId] = nil
    activeClients[senderId] = nil
    sendError(senderId, requestId, status == "banned" and "Account is banned" or "Account is suspended", {
        code = status == "banned" and "account_banned" or "account_suspended",
        accountId = account.id,
        reason = account.accessReason,
    })
    return true
end

local function applyRequestedTransfer(senderId, transfer, method)
    local before = common.deepCopy(state)
    local account, transferError, oldComputerId = security.applyTransfer(
        state,
        transfer.accountId,
        senderId,
        method,
        common.now()
    )
    if not account then
        state = before
        return nil, transferError
    end
    security.recordAudit(
        state,
        "account_transferred",
        account,
        "#" .. tostring(oldComputerId) .. " -> #" .. tostring(senderId) .. " via " .. tostring(method)
    )
    local saved, saveError = persist(true)
    if not saved then
        state = before
        return nil, saveError
    end
    if oldComputerId and oldComputerId ~= senderId then
        sendError(oldComputerId, nil, "Account transferred to computer #" .. tostring(senderId), {
            code = "terminal_revoked",
            accountId = account.id,
        })
        sessionTokens[oldComputerId] = nil
        activeClients[oldComputerId] = nil
        pendingClicks[oldComputerId] = nil
    end
    addActivity(
        account.displayName .. " transferred #" .. tostring(oldComputerId) .. " -> #" .. tostring(senderId),
        colors.orange
    )
    return account
end

local function authenticate(senderId, message, account)
    local payload = message.payload or {}
    local nonce = tostring(payload.authNonce or "")
    local clientVersion = tostring(payload.clientVersion or "0")
    local provisioned = false

    if not account.clientSecret then
        if common.compareVersions(clientVersion, "0.5.0") < 0 then
            return nil, "Client update required before secure access can be provisioned", {
                code = "client_update_required",
                requiredVersion = "0.5.0",
            }
        end
        account.clientSecret = security.issueClientSecret(state.hostSecret, account.id, senderId)
        account.authProvisionedAt = common.now()
        provisioned = true
        local saved, saveError = persist(true)
        if not saved then
            account.clientSecret = nil
            account.authProvisionedAt = nil
            return nil, "Could not provision terminal access: " .. tostring(saveError), {
                code = "auth_save_failed",
            }
        end
    else
        if tostring(payload.accountId or "") ~= tostring(account.id) then
            return nil, "Account identity did not match this computer", {
                code = "auth_failed",
                accountId = account.id,
            }
        end
        local expected = security.clientProof(account.clientSecret, nonce, senderId, account.id)
        if nonce == "" or tostring(payload.authProof or "") ~= expected then
            return nil, "Terminal authorization failed", {
                code = "auth_failed",
                accountId = account.id,
            }
        end
    end

    sessionTokens[senderId] = security.issueSession(state.hostSecret, account.id, senderId, nonce)
    account.lastSeenAt = common.now()
    activeClients[senderId] = {
        lastSeen = os.clock(),
        version = payload.clientVersion,
        accountId = account.id,
    }
    return {
        nonce = nonce,
        clientSecret = provisioned and account.clientSecret or nil,
        hostProof = security.hostProof(
            account.clientSecret,
            nonce,
            os.getComputerID(),
            account.id,
            hostFingerprint
        ),
    }
end

local function handleHello(senderId, message)
    local key = tostring(senderId)
    local payload = message.payload or {}
    security.cleanup(state, common.now())

    if state.revokedComputers[key] then
        sendError(senderId, message.requestId, "This computer was revoked from its Hacker Net account", {
            code = "terminal_revoked",
            accountId = state.revokedComputers[key],
        })
        return
    end
    if state.deniedTerminals[key] then
        sendError(senderId, message.requestId, "This terminal was denied by the host", {
            code = "join_denied",
            reason = state.deniedTerminals[key].reason,
        })
        return
    end

    local account = state.accounts[key]
    local wasKnown = account ~= nil
    local accessCode = security.normalizeCode(payload.accessCode)
    if not account and accessCode:sub(1, 5) == "MOVE-" then
        local beforeTransferRequest = common.deepCopy(state)
        local transfer, transferError, transferDetails = security.requestTransfer(
            state,
            accessCode,
            senderId,
            common.now()
        )
        if not transfer then
            sendError(senderId, message.requestId, transferError, transferDetails)
            return
        end
        if transfer.approvalRequired then
            if not transferDetails.alreadyPending then
                local saved, saveError = persist(true)
                if not saved then
                    state = beforeTransferRequest
                    sendError(senderId, message.requestId, "Could not save transfer request: " .. tostring(saveError), {
                        code = "transfer_save_failed",
                    })
                    return
                end
                addActivity("Transfer approval requested for " .. tostring(transfer.accountId), colors.orange)
            end
            sendError(senderId, message.requestId, "Transfer is waiting for host approval", {
                code = "transfer_approval_required",
                accountId = transfer.accountId,
                expiresAt = transfer.expiresAt,
            })
            return
        end
        account, transferError = applyRequestedTransfer(senderId, transfer, "player code")
        if not account then
            state = beforeTransferRequest
            sendError(senderId, message.requestId, "Could not transfer account: " .. tostring(transferError), {
                code = "transfer_failed",
            })
            return
        end
    elseif not account then
        local invited = false
        if accessCode:sub(1, 5) == "JOIN-" then
            local before = common.deepCopy(state)
            local inviteOk, inviteError = security.consumeInvite(state, accessCode, common.now())
            if inviteOk then
                local registered, registerError = register(senderId, payload.displayName, "one-use invite")
                if not registered then
                    state = before
                    sendError(senderId, message.requestId, "Could not create account: " .. tostring(registerError), {
                        code = "registration_failed",
                    })
                    return
                end
                account = state.accounts[key]
                invited = true
            else
                sendError(senderId, message.requestId, inviteError, { code = "invite_invalid" })
                return
            end
        end

        if not invited and config.requireJoinApproval ~= false then
            local _, created = security.queueJoin(state, senderId, payload.displayName, common.now())
            if created then
                local saved, saveError = persist(true)
                if not saved then
                    state.joinRequests[key] = nil
                    sendError(senderId, message.requestId, "Could not save join request: " .. tostring(saveError), {
                        code = "join_request_failed",
                    })
                    return
                end
                addActivity("Join approval requested by #" .. tostring(senderId), colors.orange)
            end
            sendError(senderId, message.requestId, "Waiting for host approval", {
                code = "join_pending",
                computerId = senderId,
            })
            return
        elseif not invited then
            local registered, registerError = register(senderId, payload.displayName, "open registration")
            if not registered then
                sendError(senderId, message.requestId, "Could not create account: " .. tostring(registerError), {
                    code = "registration_failed",
                })
                return
            end
            account = state.accounts[key]
        end
    end

    if rejectAccess(senderId, message.requestId, account) then
        return
    end
    local authentication, authenticationError, authenticationDetails = authenticate(senderId, message, account)
    if not authentication then
        sendError(senderId, message.requestId, authenticationError, authenticationDetails)
        return
    end
    state.joinRequests[key] = nil
    if wasKnown then
        addActivity(account.displayName .. " connected", colors.cyan)
    end
    sendSnapshot(
        senderId,
        message.requestId,
        wasKnown and "Secure session established" or "Account access approved",
        nil,
        nil,
        authentication
    )
end

local function handleMessage(senderId, message, protocol)
    if protocol ~= common.PROTOCOL or not common.isPacket(message) then
        return
    end

    if message.kind == "hello" then
        handleHello(senderId, message)
        return
    end

    local account = state.accounts[tostring(senderId)]
    if not account then
        sendError(senderId, message.requestId, "Send hello before making requests")
        return
    end
    if rejectAccess(senderId, message.requestId, account) then
        return
    end
    if not sessionTokens[senderId] or message.sessionToken ~= sessionTokens[senderId] then
        sendError(senderId, message.requestId, "Session expired; reconnecting")
        return
    end
    account.lastSeenAt = common.now()
    activeClients[senderId] = {
        lastSeen = os.clock(),
        version = message.payload.clientVersion,
        accountId = account.id,
    }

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
        end, "core", message.payload.coreId)
    elseif message.kind == "buy_upgrade" then
        mutate(senderId, message.requestId, function(target)
            return economy.buyUpgrade(target, message.payload.upgradeId)
        end, "upgrade", message.payload.upgradeId)
    elseif message.kind == "create_transfer" then
        local before = common.deepCopy(state)
        local transfer, transferError, transferDetails = security.createTransferCode(
            state,
            account,
            state.hostSecret,
            common.now()
        )
        if not transfer then
            sendError(senderId, message.requestId, transferError, transferDetails)
            return
        end
        local saved, saveError = persist(true)
        if not saved then
            state = before
            sendError(senderId, message.requestId, "Could not save transfer code: " .. tostring(saveError), {
                code = "transfer_save_failed",
            })
            return
        end
        sendSnapshot(senderId, message.requestId, "Transfer code ready", {
            code = "transfer_code",
            transferCode = transfer.code,
            expiresAt = transfer.expiresAt,
            existing = transferDetails and transferDetails.existing == true,
        })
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
        if account.accessStatus == "active" then
            generated = generated + economy.applyProduction(account, seconds)
        end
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

local function adminMutate(action, account, detail, mutation)
    local before = common.deepCopy(state)
    local ok, mutationError = mutation()
    if ok == false then
        return false, mutationError
    end
    security.recordAudit(state, action, account, detail)
    local saved, saveError = persist(true)
    if not saved then
        state = before
        state.paused = true
        statusMessage = "ADMIN SAVE FAILED - NETWORK PAUSED"
        addActivity(statusMessage, colors.red)
        return false, saveError
    end
    statusMessage = tostring(detail or action)
    addActivity(statusMessage, colors.orange)
    if account and account.accessStatus == "active" and sessionTokens[tonumber(account.computerId)] then
        sendSnapshot(tonumber(account.computerId), nil, "Account updated by host")
    end
    return true
end

local function resetProgress(account)
    account.data = 0
    account.lifetimeData = 0
    account.totalClicks = 0
    account.clickLevel = 0
    account.criticalLevel = 0
    account.criticalHits = 0
    account.chainLevel = 0
    account.chainProgress = 0
    account.chainBursts = 0
    account.overclockLevel = 0
    account.coolingLevel = 0
    account.fabricationLevel = 0
    account.cores = {}
    account.recentRequests = {}
    account.recentRequestOrder = {}
end

local function revokeSession(computerId, message)
    computerId = tonumber(computerId)
    if not computerId then
        return
    end
    sendError(computerId, nil, message or "Session revoked by host", { code = "session_revoked" })
    sessionTokens[computerId] = nil
    activeClients[computerId] = nil
    pendingClicks[computerId] = nil
end

local function pendingSecurityItems()
    security.cleanup(state, common.now())
    local items = {}
    for key, request in pairs(state.joinRequests) do
        items[#items + 1] = {
            kind = "join",
            key = key,
            requestedAt = tonumber(request.requestedAt) or 0,
            request = request,
        }
    end
    for code, transfer in pairs(state.transferCodes) do
        if transfer.approvalRequired and transfer.requestedComputerId then
            items[#items + 1] = {
                kind = "transfer",
                key = code,
                requestedAt = tonumber(transfer.requestedAt) or tonumber(transfer.createdAt) or 0,
                transfer = transfer,
            }
        end
    end
    table.sort(items, function(left, right)
        if left.requestedAt == right.requestedAt then
            return tostring(left.key) < tostring(right.key)
        end
        return left.requestedAt < right.requestedAt
    end)
    return items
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
    if config.securityMigrationError then
        return "SECURITY CONFIG SAVE ERROR"
    end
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
    local pending = #pendingSecurityItems()
    if pending > 0 then
        return tostring(pending) .. " SECURITY APPROVAL(S) WAITING"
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

local function drawPlayerList(target, displayName, width, top, bottom)
    local accounts = sortedAccounts()
    local searchText = playerSearch ~= "" and ("FILTER: " .. playerSearch) or "FILTER: ALL PLAYERS"
    writeAt(target, 2, top, searchText, playerSearch ~= "" and colors.yellow or colors.gray, colors.black, width - 12)
    button(target, displayName, "player_search", width - 9, top, width - 1, top, "SEARCH", colors.purple, true)
    writeAt(target, 2, top + 1, "PLAYER", colors.lightGray)
    writeAt(target, 15, top + 1, "ACCOUNT", colors.lightGray)
    writeAt(target, 25, top + 1, "PC", colors.lightGray)
    writeAt(target, 31, top + 1, "ST", colors.lightGray)
    writeAt(target, 35, top + 1, "DATA / OUTPUT", colors.lightGray)

    local footerY = bottom
    local rows = math.max(1, footerY - top - 2)
    local maxPage = math.max(1, math.ceil(#accounts / rows))
    playerPage = common.clamp(playerPage, 1, maxPage)
    local first = (playerPage - 1) * rows + 1
    local last = math.min(#accounts, first + rows - 1)
    local y = top + 2
    for index = first, last do
        local account = accounts[index]
        local online = isClientOnline(account.computerId)
        if y % 2 == 0 then
            paintutils.drawFilledBox(1, y, width, y, colors.gray)
        end
        local rowBackground = y % 2 == 0 and colors.gray or colors.black
        writeAt(target, 2, y, account.displayName, online and colors.cyan or colors.lightGray, rowBackground, 12)
        writeAt(target, 15, y, account.id, colors.white, rowBackground, 9)
        writeAt(target, 25, y, "#" .. tostring(account.computerId or "?"), colors.white, rowBackground, 5)
        local status = account.accessStatus ~= "active"
            and account.accessStatus:sub(1, 3):upper()
            or online and "ON" or "OFF"
        local statusColor = account.accessStatus == "banned" and colors.red
            or account.accessStatus == "suspended" and colors.orange
            or online and colors.lime or colors.lightGray
        writeAt(target, 31, y, status, statusColor, rowBackground, 3)
        writeAt(
            target,
            35,
            y,
            common.formatNumber(account.data) .. " " .. common.formatNumber(economy.coreRate(account)) .. "/s",
            colors.white,
            rowBackground,
            math.max(1, width - 35)
        )
        setHitbox(displayName, "select_player", 1, y, width, y, account.id)
        y = y + 1
    end
    if #accounts == 0 then
        writeAt(
            target,
            2,
            top + 3,
            playerSearch ~= "" and "No accounts match that search." or "No player accounts have connected yet.",
            colors.lightGray,
            colors.black,
            width - 3
        )
    end

    button(target, displayName, "players_prev", 2, footerY, 9, footerY, "< PREV", colors.blue, playerPage > 1)
    local pageText = "PAGE " .. playerPage .. "/" .. maxPage .. " // " .. tostring(#accounts) .. " SHOWN // TAP A PLAYER"
    writeAt(target, centeredX(width, pageText), footerY, pageText, colors.lightGray)
    button(target, displayName, "players_next", width - 8, footerY, width - 1, footerY, "NEXT >", colors.blue, playerPage < maxPage)
end

local function playerSectionTabs(target, displayName, width, y)
    local sections = {
        { "summary", "SUMMARY" },
        { "cores", "CORES" },
        { "upgrades", "UPGRADES" },
        { "access", "ACCESS" },
        { "history", "HISTORY" },
    }
    local each = math.max(6, math.floor(width / #sections))
    for index, entry in ipairs(sections) do
        local x1 = (index - 1) * each + 1
        local x2 = index == #sections and width or x1 + each - 1
        button(
            target,
            displayName,
            "player_section",
            x1,
            y,
            x2,
            y,
            entry[2],
            playerSection == entry[1] and colors.cyan or colors.blue,
            true,
            entry[1]
        )
    end
end

local function drawPlayerSummary(target, displayName, account, width, top, bottom)
    local latestPurchase = account.purchaseHistory[#account.purchaseHistory]
    local latestAudit
    for index = #state.auditLog, 1, -1 do
        if state.auditLog[index].accountId == account.id then
            latestAudit = state.auditLog[index]
            break
        end
    end
    local lines = {
        "DATA " .. common.formatNumber(account.data)
            .. "  //  LIFETIME " .. common.formatNumber(account.lifetimeData),
        "OUTPUT " .. common.formatNumber(economy.coreRate(account)) .. "/s"
            .. "  //  CLICKS " .. common.formatNumber(account.totalClicks),
        "LAST PURCHASE  " .. (latestPurchase
            and (tostring(latestPurchase.type):upper() .. " " .. tostring(latestPurchase.item)
                .. " -" .. common.formatNumber(latestPurchase.cost))
            or "NONE"),
        "LAST ADMIN     " .. (latestAudit and (latestAudit.action .. " // " .. latestAudit.detail) or "NONE"),
    }
    for index, line in ipairs(lines) do
        if top + index - 1 < bottom - 1 then
            writeAt(target, 2, top + index - 1, line, index <= 2 and colors.white or colors.lightGray, colors.black, width - 3)
        end
    end
    local each = math.max(6, math.floor((width - 2) / 4))
    button(target, displayName, "player_rename", 2, bottom - 1, 1 + each, bottom, "RENAME", colors.purple, true)
    button(target, displayName, "player_set_data", 2 + each, bottom - 1, 1 + each * 2, bottom, "SET DATA", colors.lightBlue, true)
    button(target, displayName, "player_set_lifetime", 2 + each * 2, bottom - 1, 1 + each * 3, bottom, "SET LIFE", colors.cyan, true)
    button(target, displayName, "request_player_reset", 2 + each * 3, bottom - 1, width - 1, bottom, "RESET", colors.red, true)
end

local function drawPlayerHistory(target, account, width, top, bottom)
    local entries = {}
    for _, purchase in ipairs(account.purchaseHistory or {}) do
        entries[#entries + 1] = {
            at = tonumber(purchase.at) or 0,
            color = colors.lime,
            text = "BUY " .. tostring(purchase.type):upper() .. " " .. tostring(purchase.item)
                .. " x" .. tostring(purchase.quantity or 1)
                .. "  -" .. common.formatNumber(purchase.cost),
        }
    end
    for _, audit in ipairs(state.auditLog or {}) do
        if audit.accountId == account.id then
            entries[#entries + 1] = {
                at = tonumber(audit.at) or 0,
                color = colors.orange,
                text = "ADMIN #" .. tostring(audit.id) .. " " .. tostring(audit.action)
                    .. "  " .. tostring(audit.detail or ""),
            }
        end
    end
    table.sort(entries, function(left, right)
        return left.at > right.at
    end)
    writeAt(target, 2, top, "SAVED PURCHASE + ADMIN HISTORY", colors.cyan, colors.black, width - 3)
    local y = top + 1
    for index = 1, math.min(#entries, math.max(0, bottom - top)) do
        local entry = entries[index]
        local age = common.formatDuration(math.max(0, (common.now() - entry.at) / 1000))
        writeAt(
            target,
            2,
            y,
            age .. " AGO  " .. entry.text,
            entry.color,
            colors.black,
            width - 3
        )
        y = y + 1
    end
    if #entries == 0 then
        writeAt(target, 2, top + 2, "No saved purchases or admin actions yet.", colors.lightGray, colors.black, width - 3)
    end
end

local function drawPlayerCores(target, displayName, account, width, top, bottom)
    selectedCoreIndex = common.clamp(selectedCoreIndex, 1, #economy.CORE_TIERS)
    local core = economy.CORE_TIERS[selectedCoreIndex]
    local owned = math.floor(tonumber(account.cores[core.id]) or 0)
    writeAt(target, 2, top, core.name .. "  //  OWNED " .. tostring(owned), colors.cyan, colors.black, width - 3)
    writeAt(
        target,
        2,
        top + 1,
        "BASE OUTPUT " .. common.formatNumber(core.rate) .. "/s EACH"
            .. "  //  TOTAL " .. common.formatNumber(owned * core.rate) .. "/s",
        colors.lightGray,
        colors.black,
        width - 3
    )
    local half = math.floor(width / 2)
    button(target, displayName, "player_core_prev", 2, top + 3, half - 1, top + 4, "< PREVIOUS CORE", colors.blue, selectedCoreIndex > 1)
    button(target, displayName, "player_core_next", half + 1, top + 3, width - 1, top + 4, "NEXT CORE >", colors.blue, selectedCoreIndex < #economy.CORE_TIERS)
    local each = math.max(5, math.floor((width - 2) / 5))
    button(target, displayName, "player_core_adjust", 2, bottom - 1, 1 + each, bottom, "-10", colors.orange, owned >= 10, -10)
    button(target, displayName, "player_core_adjust", 2 + each, bottom - 1, 1 + each * 2, bottom, "-1", colors.orange, owned >= 1, -1)
    button(target, displayName, "player_core_set", 2 + each * 2, bottom - 1, 1 + each * 3, bottom, "SET", colors.purple, true)
    button(target, displayName, "player_core_adjust", 2 + each * 3, bottom - 1, 1 + each * 4, bottom, "+1", colors.lime, true, 1)
    button(target, displayName, "player_core_adjust", 2 + each * 4, bottom - 1, width - 1, bottom, "+10", colors.lime, true, 10)
end

local function drawPlayerUpgrades(target, displayName, account, width, top, bottom)
    selectedUpgradeIndex = common.clamp(selectedUpgradeIndex, 1, #economy.UPGRADES)
    local upgrade = economy.UPGRADES[selectedUpgradeIndex]
    local level = economy.upgradeLevel(account, upgrade.id)
    local maxText = upgrade.maxLevel and ("/" .. tostring(upgrade.maxLevel)) or ""
    writeAt(target, 2, top, upgrade.name .. "  //  LEVEL " .. tostring(level) .. maxText, colors.cyan, colors.black, width - 3)
    writeAt(target, 2, top + 1, economy.upgradeEffect(account, upgrade.id), colors.lightGray, colors.black, width - 3)
    local half = math.floor(width / 2)
    button(target, displayName, "player_upgrade_prev", 2, top + 3, half - 1, top + 4, "< PREVIOUS", colors.blue, selectedUpgradeIndex > 1)
    button(target, displayName, "player_upgrade_next", half + 1, top + 3, width - 1, top + 4, "NEXT >", colors.blue, selectedUpgradeIndex < #economy.UPGRADES)
    local each = math.max(6, math.floor((width - 2) / 4))
    button(target, displayName, "player_upgrade_adjust", 2, bottom - 1, 1 + each, bottom, "-1", colors.orange, level > 0, -1)
    button(target, displayName, "player_upgrade_set", 2 + each, bottom - 1, 1 + each * 2, bottom, "SET", colors.purple, true)
    button(
        target,
        displayName,
        "player_upgrade_adjust",
        2 + each * 2,
        bottom - 1,
        1 + each * 3,
        bottom,
        "+1",
        colors.lime,
        not upgrade.maxLevel or level < upgrade.maxLevel,
        1
    )
    button(
        target,
        displayName,
        "player_upgrade_max",
        2 + each * 3,
        bottom - 1,
        width - 1,
        bottom,
        "MAX",
        colors.cyan,
        upgrade.maxLevel ~= nil and level < upgrade.maxLevel
    )
end

local function drawPlayerAccess(target, displayName, account, width, top, bottom)
    local statusColor = account.accessStatus == "active" and colors.lime
        or account.accessStatus == "suspended" and colors.orange or colors.red
    writeAt(target, 2, top, "ACCESS " .. account.accessStatus:upper(), statusColor)
    writeAt(
        target,
        20,
        top,
        "CURRENT COMPUTER #" .. tostring(account.computerId),
        colors.white,
        colors.black,
        width - 20
    )
    writeAt(target, 2, top + 1, "REASON " .. (account.accessReason ~= "" and account.accessReason or "NONE"), colors.lightGray, colors.black, width - 3)
    local history = {}
    for _, computerId in ipairs(account.computerHistory or {}) do
        history[#history + 1] = "#" .. tostring(computerId)
    end
    writeAt(
        target,
        2,
        top + 2,
        "COMPUTER HISTORY " .. (#history > 0 and table.concat(history, ", ") or "NONE"),
        colors.lightGray,
        colors.black,
        width - 3
    )
    local eachTop = math.max(6, math.floor((width - 2) / 3))
    button(target, displayName, "player_access_active", 2, top + 4, 1 + eachTop, top + 5, "RESTORE", colors.lime, account.accessStatus ~= "active")
    button(target, displayName, "request_player_suspend", 2 + eachTop, top + 4, 1 + eachTop * 2, top + 5, "SUSPEND", colors.orange, account.accessStatus ~= "suspended")
    button(target, displayName, "player_ban", 2 + eachTop * 2, top + 4, width - 1, top + 5, "BAN", colors.red, account.accessStatus ~= "banned")
    local each = math.max(6, math.floor((width - 2) / 3))
    button(target, displayName, "player_revoke_session", 2, bottom - 1, 1 + each, bottom, "REVOKE SESSION", colors.purple, true)
    button(target, displayName, "player_revoke_old", 2 + each, bottom - 1, 1 + each * 2, bottom, "REVOKE OLD", colors.orange, #(account.computerHistory or {}) > 1)
    button(target, displayName, "player_admin_transfer", 2 + each * 2, bottom - 1, width - 1, bottom, "ADMIN MOVE", colors.cyan, true)
end

local function drawPlayerDetail(target, displayName, account, width, top, bottom)
    local online = isClientOnline(account.computerId)
    local status = account.accessStatus ~= "active" and account.accessStatus:upper() or online and "ONLINE" or "OFFLINE"
    local statusColor = account.accessStatus == "banned" and colors.red
        or account.accessStatus == "suspended" and colors.orange
        or online and colors.lime or colors.gray
    writeAt(target, 2, top, account.displayName, colors.cyan, colors.black, math.max(1, width - #status - 4))
    writeAt(target, math.max(2, width - #status - 1), top, status, statusColor)
    writeAt(
        target,
        2,
        top + 1,
        account.id .. "  //  COMPUTER #" .. tostring(account.computerId)
            .. "  //  LAST SEEN " .. common.formatDuration(math.max(0, (common.now() - (account.lastSeenAt or 0)) / 1000)) .. " AGO",
        colors.lightGray,
        colors.black,
        width - 3
    )
    playerSectionTabs(target, displayName, width, top + 3)
    local contentTop = top + 5
    if playerSection == "cores" then
        drawPlayerCores(target, displayName, account, width, contentTop, bottom)
    elseif playerSection == "upgrades" then
        drawPlayerUpgrades(target, displayName, account, width, contentTop, bottom)
    elseif playerSection == "access" then
        drawPlayerAccess(target, displayName, account, width, contentTop, bottom)
    elseif playerSection == "history" then
        drawPlayerHistory(target, account, width, contentTop, bottom)
    else
        drawPlayerSummary(target, displayName, account, width, contentTop, bottom)
    end
    button(target, displayName, "player_back", width - 8, top, width - 1, top, "BACK", colors.blue, true)
end

local function drawPlayers(target, displayName, width, top, bottom)
    local account = selectedAccount()
    if account then
        drawPlayerDetail(target, displayName, account, width, top, bottom)
    else
        selectedAccountId = nil
        drawPlayerList(target, displayName, width, top, bottom)
    end
end

local function activeInvite()
    security.cleanup(state, common.now())
    if lastInviteCode and state.inviteCodes[lastInviteCode] then
        return state.inviteCodes[lastInviteCode]
    end
    for code, invite in pairs(state.inviteCodes) do
        lastInviteCode = code
        return invite
    end
end

local function deniedTerminalCount()
    local count = 0
    for _ in pairs(state.deniedTerminals) do
        count = count + 1
    end
    return count
end

local function drawSecurity(target, displayName, width, top, bottom)
    local items = pendingSecurityItems()
    securityPage = common.clamp(securityPage, 1, math.max(1, #items))
    local current = items[securityPage]
    local approvalText = config.requireJoinApproval ~= false and "REQUIRED" or "OPEN"
    local approvalColor = config.requireJoinApproval ~= false and colors.lime or colors.orange
    writeAt(target, 2, top, "NEW PLAYER APPROVAL  " .. approvalText, approvalColor, colors.black, width - 3)
    writeAt(
        target,
        2,
        top + 1,
        "HOST FINGERPRINT " .. hostFingerprint
            .. "  //  DENIED TERMINALS " .. tostring(deniedTerminalCount()),
        colors.lightGray,
        colors.black,
        width - 3
    )
    if deniedTerminalCount() > 0 then
        button(
            target,
            displayName,
            "request_clear_denied",
            math.max(2, width - 15),
            top + 2,
            width - 1,
            top + 2,
            "CLEAR DENIED",
            colors.orange,
            true
        )
    end

    local invite = activeInvite()
    local inviteText = "NO ACTIVE INVITE"
    if invite then
        local remaining = math.max(0, math.ceil(((invite.expiresAt or 0) - common.now()) / 60000))
        inviteText = invite.code .. "  //  " .. tostring(remaining) .. " MIN LEFT"
    end
    writeAt(target, 2, top + 3, "ONE-USE INVITE  " .. inviteText, invite and colors.yellow or colors.gray, colors.black, width - 3)

    if current and current.kind == "join" then
        local request = current.request
        writeAt(target, 2, top + 5, "PENDING JOIN REQUEST", colors.orange)
        writeAt(
            target,
            2,
            top + 6,
            tostring(request.displayName) .. "  //  COMPUTER #" .. tostring(request.computerId),
            colors.white,
            colors.black,
            width - 3
        )
        writeAt(
            target,
            2,
            top + 7,
            "REQUEST " .. tostring(securityPage) .. "/" .. tostring(#items) .. "  //  WAITING "
                .. common.formatDuration(math.max(0, (common.now() - request.requestedAt) / 1000)),
            colors.lightGray,
            colors.black,
            width - 3
        )
    elseif current and current.kind == "transfer" then
        local transfer = current.transfer
        local account = security.findAccount(state, transfer.accountId)
        writeAt(target, 2, top + 5, "HIGH-VALUE TRANSFER APPROVAL", colors.orange)
        writeAt(
            target,
            2,
            top + 6,
            tostring(transfer.accountId) .. " " .. tostring(account and account.displayName or "UNKNOWN")
                .. "  //  #" .. tostring(transfer.fromComputerId)
                .. " -> #" .. tostring(transfer.requestedComputerId),
            colors.white,
            colors.black,
            width - 3
        )
        writeAt(
            target,
            2,
            top + 7,
            "CODE " .. tostring(transfer.code) .. "  //  REQUEST " .. tostring(securityPage) .. "/" .. tostring(#items),
            colors.lightGray,
            colors.black,
            width - 3
        )
    else
        writeAt(target, 2, top + 6, "No join or transfer approvals are waiting.", colors.lime, colors.black, width - 3)
    end

    if #items > 1 then
        button(
            target,
            displayName,
            "security_next",
            math.max(2, width - 17),
            bottom - 2,
            width - 1,
            bottom - 2,
            "NEXT REQUEST >",
            colors.blue,
            true
        )
    end
    local each = math.max(6, math.floor((width - 2) / 4))
    button(
        target,
        displayName,
        "security_toggle_approval",
        2,
        bottom - 1,
        1 + each,
        bottom,
        config.requireJoinApproval ~= false and "APPROVAL ON" or "APPROVAL OFF",
        config.requireJoinApproval ~= false and colors.lime or colors.orange,
        true
    )
    button(target, displayName, "security_new_invite", 2 + each, bottom - 1, 1 + each * 2, bottom, "NEW INVITE", colors.yellow, true)
    button(
        target,
        displayName,
        "security_approve",
        2 + each * 2,
        bottom - 1,
        1 + each * 3,
        bottom,
        #items > 1 and ("APPROVE " .. securityPage .. "/" .. #items) or "APPROVE",
        colors.lime,
        current ~= nil
    )
    button(
        target,
        displayName,
        "security_deny",
        2 + each * 3,
        bottom - 1,
        width - 1,
        bottom,
        "DENY",
        colors.red,
        current ~= nil
    )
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
        "FINGERPRINT  " .. hostFingerprint,
        "JOIN POLICY  " .. (config.requireJoinApproval ~= false and "APPROVAL / INVITE" or "OPEN"),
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
        writeAt(target, 2, y, "SAVED ADMIN AUDIT", colors.cyan, colors.black, width - 3)
        y = y + 1
    end
    for index = #state.auditLog, 1, -1 do
        if y > bottom then
            break
        end
        local entry = state.auditLog[index]
        writeAt(
            target,
            3,
            y,
            "#" .. tostring(entry.id) .. " " .. tostring(entry.action) .. " " .. tostring(entry.accountId or ""),
            colors.lightGray,
            colors.black,
            width - 4
        )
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

local function drawTextInput(target, displayName, width, height)
    if not textInput then
        return
    end
    hitboxes[displayName] = {}
    local y1 = math.max(3, math.floor(height / 2) - 4)
    local y2 = math.min(height - 1, y1 + 8)
    paintutils.drawFilledBox(1, y1, width, y2, colors.gray)
    writeAt(target, centeredX(width, textInput.title), y1 + 1, textInput.title, colors.white, colors.gray, width)
    writeAt(
        target,
        centeredX(width, textInput.detail or "TYPE ON THE HOST COMPUTER"),
        y1 + 2,
        textInput.detail or "TYPE ON THE HOST COMPUTER",
        colors.lightGray,
        colors.gray,
        width
    )
    paintutils.drawFilledBox(3, y1 + 4, width - 2, y1 + 5, colors.black)
    local shown = tostring(textInput.value or "")
    if #shown > width - 7 then
        shown = shown:sub(-(width - 7))
    end
    writeAt(target, 4, y1 + 4, shown .. "_", colors.cyan, colors.black, width - 7)
    local middle = math.floor(width / 2)
    button(target, displayName, "confirm_text", 2, y2 - 1, middle - 1, y2, "SAVE", colors.lime, true)
    button(target, displayName, "cancel_text", middle + 1, y2 - 1, width - 1, y2, "CANCEL", colors.blue, true)
end

local function drawHost(target, displayName)
    local title = HOST_PAGE_LABELS[hostPage] or "CONTROL"
    local width, height, top, bottom = baseScreen(target, title, true)
    if hostPage == "players" then
        drawPlayers(target, displayName, width, top, bottom)
    elseif hostPage == "security" then
        drawSecurity(target, displayName, width, top, bottom)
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
    drawTextInput(target, displayName, width, height)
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

local function beginTextInput(action, title, detail, value, numeric, accountId, maxLength)
    textInput = {
        action = action,
        title = title,
        detail = detail,
        value = tostring(value or ""),
        numeric = numeric == true,
        accountId = accountId,
        maxLength = tonumber(maxLength) or 32,
    }
    confirmation = nil
end

local function numericInput(value)
    value = tostring(value or ""):gsub(",", ""):gsub("%s+", "")
    local suffix = value:sub(-1):lower()
    local multiplier = suffix == "k" and 1e3
        or suffix == "m" and 1e6
        or suffix == "b" and 1e9
        or suffix == "t" and 1e12
        or 1
    if multiplier ~= 1 then
        value = value:sub(1, -2)
    end
    local number = tonumber(value)
    if not number or number < 0 then
        return nil
    end
    return math.min(common.MAX_VALUE, math.floor(number * multiplier))
end

local function submitTextInput()
    local input = textInput
    textInput = nil
    if not input then
        return
    end
    if input.action == "search" then
        playerSearch = tostring(input.value or ""):gsub("[%c]", ""):sub(1, 24)
        playerPage = 1
        statusMessage = playerSearch ~= "" and ("Player filter: " .. playerSearch) or "Player filter cleared"
        return
    end

    local account = input.accountId and security.findAccount(state, input.accountId) or nil
    if not account then
        statusMessage = "Selected account no longer exists"
        selectedAccountId = nil
        return
    end

    if input.action == "rename" then
        local previous = account.displayName
        local updated = uniqueDisplayName(input.value, account.computerId, account.id)
        if updated == previous then
            statusMessage = "Display name was unchanged"
            return
        end
        adminMutate("account_renamed", account, previous .. " -> " .. updated, function()
            account.displayName = updated
            return true
        end)
    elseif input.action == "set_data" or input.action == "set_lifetime" then
        local amount = numericInput(input.value)
        if not amount then
            statusMessage = "Enter a valid non-negative amount"
            return
        end
        local field = input.action == "set_data" and "data" or "lifetimeData"
        local previous = tonumber(account[field]) or 0
        adminMutate(
            input.action == "set_data" and "balance_set" or "lifetime_set",
            account,
            field .. " " .. tostring(previous) .. " -> " .. tostring(amount),
            function()
                account[field] = amount
                return true
            end
        )
    elseif input.action == "set_core" then
        local amount = numericInput(input.value)
        local core = economy.CORE_TIERS[selectedCoreIndex]
        if not amount or not core then
            statusMessage = "Enter a valid core count"
            return
        end
        amount = math.min(1000000000, amount)
        local previous = tonumber(account.cores[core.id]) or 0
        adminMutate("core_count_set", account, core.id .. " " .. previous .. " -> " .. amount, function()
            account.cores[core.id] = amount
            return true
        end)
    elseif input.action == "set_upgrade" then
        local amount = numericInput(input.value)
        local upgrade = economy.UPGRADES[selectedUpgradeIndex]
        if not amount or not upgrade then
            statusMessage = "Enter a valid upgrade level"
            return
        end
        local limit = upgrade.maxLevel or 100
        amount = math.min(limit, amount)
        local previous = economy.upgradeLevel(account, upgrade.id)
        adminMutate("upgrade_level_set", account, upgrade.id .. " " .. previous .. " -> " .. amount, function()
            account[upgrade.field] = amount
            return true
        end)
    elseif input.action == "ban_reason" then
        local reason = tostring(input.value or ""):gsub("[%c]", ""):sub(1, 80)
        if reason == "" then
            reason = "Banned by host"
        end
        confirmation = {
            action = "player_ban_confirm",
            payload = { accountId = account.id, reason = reason },
            title = "BAN " .. account.id .. "?",
            detail = account.displayName .. " // COMPUTER #" .. tostring(account.computerId) .. " // " .. reason,
        }
    elseif input.action == "admin_transfer" then
        local newComputerId = numericInput(input.value)
        if not newComputerId then
            statusMessage = "Enter a valid CC:Tweaked computer ID"
            return
        end
        confirmation = {
            action = "player_admin_transfer_confirm",
            payload = { accountId = account.id, newComputerId = newComputerId },
            title = "ADMIN TRANSFER " .. account.id .. "?",
            detail = "#" .. tostring(account.computerId) .. " -> #" .. tostring(newComputerId)
                .. " // " .. account.displayName,
        }
    end
end

local function performAction(action, payload)
    if action == "confirm_text" then
        submitTextInput()
    elseif action == "cancel_text" then
        textInput = nil
        statusMessage = "Edit cancelled"
    elseif action == "host_page" then
        hostPage = payload
        confirmation = nil
        textInput = nil
    elseif action == "players_prev" then
        playerPage = math.max(1, playerPage - 1)
    elseif action == "players_next" then
        playerPage = playerPage + 1
    elseif action == "player_search" then
        beginTextInput("search", "SEARCH PLAYERS", "NAME, HN-ID, OR COMPUTER ID", playerSearch, false, nil, 24)
    elseif action == "select_player" then
        selectedAccountId = payload
        playerSection = "summary"
        selectedCoreIndex = 1
        selectedUpgradeIndex = 1
    elseif action == "player_back" then
        selectedAccountId = nil
        playerSection = "summary"
    elseif action == "player_section" then
        playerSection = payload
    elseif action == "player_rename" then
        local account = selectedAccount()
        if account then
            beginTextInput("rename", "RENAME " .. account.id, "TYPE A NEW DISPLAY NAME", account.displayName, false, account.id, 20)
        end
    elseif action == "player_set_data" then
        local account = selectedAccount()
        if account then
            beginTextInput("set_data", "SET CURRENT DATA", "SUPPORTS K, M, B, AND T", account.data, true, account.id, 18)
        end
    elseif action == "player_set_lifetime" then
        local account = selectedAccount()
        if account then
            beginTextInput("set_lifetime", "SET LIFETIME DATA", "SUPPORTS K, M, B, AND T", account.lifetimeData, true, account.id, 18)
        end
    elseif action == "request_player_reset" then
        local account = selectedAccount()
        if account then
            confirmation = {
                action = "player_reset_confirm",
                payload = account.id,
                title = "RESET " .. account.id .. "?",
                detail = account.displayName .. " // COMPUTER #" .. tostring(account.computerId)
                    .. " // ALL PROGRESS RETURNS TO ZERO",
            }
        end
    elseif action == "player_reset_confirm" then
        local account = security.findAccount(state, payload)
        if account then
            local ok = adminMutate("account_reset", account, account.displayName .. " progress reset", function()
                resetProgress(account)
                return true
            end)
            if ok then
                revokeSession(account.computerId, "Account reset by host; reconnecting")
            end
        end
    elseif action == "player_core_prev" then
        selectedCoreIndex = math.max(1, selectedCoreIndex - 1)
    elseif action == "player_core_next" then
        selectedCoreIndex = math.min(#economy.CORE_TIERS, selectedCoreIndex + 1)
    elseif action == "player_core_adjust" then
        local account = selectedAccount()
        local core = economy.CORE_TIERS[selectedCoreIndex]
        if account and core then
            local previous = math.floor(tonumber(account.cores[core.id]) or 0)
            local updated = math.max(0, math.min(1000000000, previous + (tonumber(payload) or 0)))
            adminMutate("core_count_adjusted", account, core.id .. " " .. previous .. " -> " .. updated, function()
                account.cores[core.id] = updated
                return true
            end)
        end
    elseif action == "player_core_set" then
        local account = selectedAccount()
        local core = economy.CORE_TIERS[selectedCoreIndex]
        if account and core then
            beginTextInput("set_core", "SET " .. core.name:upper(), "ENTER OWNED CORE COUNT", account.cores[core.id] or 0, true, account.id, 12)
        end
    elseif action == "player_upgrade_prev" then
        selectedUpgradeIndex = math.max(1, selectedUpgradeIndex - 1)
    elseif action == "player_upgrade_next" then
        selectedUpgradeIndex = math.min(#economy.UPGRADES, selectedUpgradeIndex + 1)
    elseif action == "player_upgrade_adjust" then
        local account = selectedAccount()
        local upgrade = economy.UPGRADES[selectedUpgradeIndex]
        if account and upgrade then
            local previous = economy.upgradeLevel(account, upgrade.id)
            local limit = upgrade.maxLevel or 100
            local updated = math.max(0, math.min(limit, previous + (tonumber(payload) or 0)))
            adminMutate("upgrade_level_adjusted", account, upgrade.id .. " " .. previous .. " -> " .. updated, function()
                account[upgrade.field] = updated
                return true
            end)
        end
    elseif action == "player_upgrade_set" then
        local account = selectedAccount()
        local upgrade = economy.UPGRADES[selectedUpgradeIndex]
        if account and upgrade then
            beginTextInput(
                "set_upgrade",
                "SET " .. upgrade.name:upper(),
                "ENTER LEVEL (SAFE LIMIT " .. tostring(upgrade.maxLevel or 100) .. ")",
                economy.upgradeLevel(account, upgrade.id),
                true,
                account.id,
                4
            )
        end
    elseif action == "player_upgrade_max" then
        local account = selectedAccount()
        local upgrade = economy.UPGRADES[selectedUpgradeIndex]
        if account and upgrade and upgrade.maxLevel then
            local previous = economy.upgradeLevel(account, upgrade.id)
            adminMutate("upgrade_level_set", account, upgrade.id .. " " .. previous .. " -> " .. upgrade.maxLevel, function()
                account[upgrade.field] = upgrade.maxLevel
                return true
            end)
        end
    elseif action == "player_access_active" then
        local account = selectedAccount()
        if account then
            adminMutate("account_access_restored", account, account.displayName .. " access restored", function()
                return security.setAccess(account, "active", "")
            end)
        end
    elseif action == "request_player_suspend" then
        local account = selectedAccount()
        if account then
            confirmation = {
                action = "player_suspend_confirm",
                payload = account.id,
                title = "SUSPEND " .. account.id .. "?",
                detail = account.displayName .. " // COMPUTER #" .. tostring(account.computerId)
                    .. " // PROGRESS IS PRESERVED",
            }
        end
    elseif action == "player_suspend_confirm" then
        local account = security.findAccount(state, payload)
        if account then
            local ok = adminMutate("account_suspended", account, account.displayName .. " suspended", function()
                return security.setAccess(account, "suspended", "Suspended by host")
            end)
            if ok then
                revokeSession(account.computerId, "Account suspended by host")
            end
        end
    elseif action == "player_ban" then
        local account = selectedAccount()
        if account then
            beginTextInput("ban_reason", "BAN " .. account.id, "ENTER THE SAVED BAN REASON", account.accessReason, false, account.id, 80)
        end
    elseif action == "player_ban_confirm" then
        local account = security.findAccount(state, payload and payload.accountId)
        if account then
            local reason = payload.reason or "Banned by host"
            local ok = adminMutate("account_banned", account, account.displayName .. " banned: " .. reason, function()
                return security.setAccess(account, "banned", reason)
            end)
            if ok then
                revokeSession(account.computerId, "Account banned: " .. reason)
            end
        end
    elseif action == "player_revoke_session" then
        local account = selectedAccount()
        if account then
            local ok = adminMutate("session_revoked", account, account.displayName .. " session revoked", function()
                return true
            end)
            if ok then
                revokeSession(account.computerId, "Session revoked by host")
            end
        end
    elseif action == "player_revoke_old" then
        local account = selectedAccount()
        if account then
            adminMutate("old_computers_revoked", account, account.displayName .. " old computers revoked", function()
                for _, computerId in ipairs(account.computerHistory or {}) do
                    if tonumber(computerId) ~= tonumber(account.computerId) then
                        account.revokedComputers[tostring(computerId)] = true
                        state.revokedComputers[tostring(computerId)] = account.id
                    end
                end
                return true
            end)
        end
    elseif action == "player_admin_transfer" then
        local account = selectedAccount()
        if account then
            beginTextInput(
                "admin_transfer",
                "ADMIN TRANSFER " .. account.id,
                "ENTER THE NEW COMPUTER ID",
                "",
                true,
                account.id,
                12
            )
        end
    elseif action == "player_admin_transfer_confirm" then
        local account = security.findAccount(state, payload and payload.accountId)
        if account then
            local transferred, transferError = applyRequestedTransfer(
                payload.newComputerId,
                { accountId = account.id },
                "admin recovery"
            )
            if not transferred then
                statusMessage = "Admin transfer failed: " .. tostring(transferError)
                addActivity(statusMessage, colors.red)
            end
        end
    elseif action == "security_next" then
        local items = pendingSecurityItems()
        securityPage = #items > 0 and ((securityPage % #items) + 1) or 1
    elseif action == "request_clear_denied" then
        confirmation = {
            action = "clear_denied_confirm",
            title = "CLEAR DENIED TERMINALS?",
            detail = tostring(deniedTerminalCount()) .. " computer(s) may request access again.",
        }
    elseif action == "clear_denied_confirm" then
        adminMutate("denied_terminals_cleared", nil, "Cleared all denied terminals", function()
            state.deniedTerminals = {}
            return true
        end)
    elseif action == "security_toggle_approval" then
        local previous = config.requireJoinApproval ~= false
        config.requireJoinApproval = not previous
        local configSaved, configSaveError = common.saveConfig(config)
        if not configSaved then
            config.requireJoinApproval = previous
            statusMessage = "Could not change join approval: " .. tostring(configSaveError)
        else
            local saved, saveError = adminMutate(
                "join_policy_changed",
                nil,
                "New player approval " .. (config.requireJoinApproval and "required" or "disabled"),
                function()
                    return true
                end
            )
            if not saved then
                config.requireJoinApproval = previous
                common.saveConfig(config)
                statusMessage = "Could not save join policy audit: " .. tostring(saveError)
            end
        end
    elseif action == "security_new_invite" then
        local invite
        local saved, saveError = adminMutate("invite_created", nil, "One-use invite created", function()
            invite = security.createInvite(state, state.hostSecret, common.now())
            return true
        end)
        if saved and invite then
            lastInviteCode = invite.code
            statusMessage = "Invite " .. invite.code .. " expires in 10 minutes"
        elseif not saved then
            statusMessage = "Could not create invite: " .. tostring(saveError)
        end
    elseif action == "security_approve" or action == "security_deny" then
        local items = pendingSecurityItems()
        local item = items[common.clamp(securityPage, 1, math.max(1, #items))]
        if item and item.kind == "join" and action == "security_approve" then
            local before = common.deepCopy(state)
            state.joinRequests[item.key] = nil
            state.deniedTerminals[item.key] = nil
            local ok, approveError = register(
                item.request.computerId,
                item.request.displayName,
                "host approval"
            )
            if not ok then
                state = before
                statusMessage = "Could not approve join: " .. tostring(approveError)
            else
                statusMessage = item.request.displayName .. " approved"
            end
        elseif item and item.kind == "join" then
            local computerId = item.request.computerId
            local denied = adminMutate("join_denied", nil, "Denied computer #" .. tostring(computerId), function()
                state.joinRequests[item.key] = nil
                state.deniedTerminals[item.key] = {
                    at = common.now(),
                    reason = "Denied by host",
                }
                return true
            end)
            if denied then
                sendError(computerId, nil, "This terminal was denied by the host", { code = "join_denied" })
            end
        elseif item and item.kind == "transfer" and action == "security_approve" then
            local transferred, transferError = applyRequestedTransfer(
                item.transfer.requestedComputerId,
                item.transfer,
                "host-approved code"
            )
            if not transferred then
                statusMessage = "Transfer approval failed: " .. tostring(transferError)
            end
        elseif item and item.kind == "transfer" then
            local account = security.findAccount(state, item.transfer.accountId)
            local denied = adminMutate("transfer_denied", account, "Denied transfer to #" .. tostring(item.transfer.requestedComputerId), function()
                state.transferCodes[item.key] = nil
                return true
            end)
            if denied then
                sendError(item.transfer.requestedComputerId, nil, "Transfer was denied by the host", {
                    code = "transfer_denied",
                    accountId = item.transfer.accountId,
                })
            end
        end
        local remaining = pendingSecurityItems()
        securityPage = common.clamp(securityPage, 1, math.max(1, #remaining))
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
        local confirmedPayload = confirmation and confirmation.payload
        confirmation = nil
        if confirmedAction then
            performAction(confirmedAction, confirmedPayload)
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
    elseif event[1] == "char" and textInput then
        local character = tostring(event[2] or "")
        local allowed = not textInput.numeric or character:match("[%d%.kKmMbBtT]") ~= nil
        if allowed and #textInput.value < textInput.maxLength then
            textInput.value = textInput.value .. character
        end
        renderAll()
    elseif event[1] == "paste" and textInput then
        local pasted = tostring(event[2] or ""):gsub("[%c]", "")
        if textInput.numeric then
            pasted = pasted:gsub("[^%d%.kKmMbBtT]", "")
        end
        textInput.value = (textInput.value .. pasted):sub(1, textInput.maxLength)
        renderAll()
    elseif event[1] == "key" then
        if textInput then
            if event[2] == keys.backspace then
                textInput.value = textInput.value:sub(1, -2)
            elseif event[2] == keys.enter then
                submitTextInput()
            elseif event[2] == keys.escape then
                textInput = nil
                statusMessage = "Edit cancelled"
            end
        elseif event[2] == keys.p then
            performAction("request_pause")
        elseif event[2] == keys.s then
            performAction("save")
        elseif event[2] == keys.u then
            performAction("request_update")
        elseif event[2] == keys.q then
            performAction("request_shutdown")
        end
        renderAll()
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
