local common = dofile("/hacker_net/lib/common.lua")

local security = {}

security.SCHEMA = 3
security.INVITE_TTL_MS = 10 * 60 * 1000
security.TRANSFER_TTL_MS = 10 * 60 * 1000
security.TRANSFER_COOLDOWN_MS = 30 * 60 * 1000
security.SUSPICIOUS_LIFETIME = 1000000000

local function numericId(value)
    value = tonumber(value)
    if value and value >= 0 then
        return math.floor(value)
    end
end

local function appendUnique(values, expected)
    expected = numericId(expected)
    if expected == nil then
        return
    end
    for _, value in ipairs(values) do
        if numericId(value) == expected then
            return
        end
    end
    values[#values + 1] = expected
end

local function trim(value)
    return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

function security.normalizeCode(value)
    value = trim(value):upper()
    value = value:gsub("[^A-Z0-9%-]", "")
    return value:sub(1, 24)
end

-- CC:Tweaked Rednet is not encrypted, so this digest is intentionally described
-- as a keyed integrity check rather than cryptography. It prevents accidental or
-- casual host/session impersonation without ever sending the host secret itself.
function security.keyedDigest(secret, message)
    local input = tostring(secret or "") .. "\31" .. tostring(message or "")
    local seeds = { 216613626, 131542391, 97531, 104729 }
    local output = {}
    for round, seed in ipairs(seeds) do
        local value = seed + (round * 8191)
        for index = 1, #input do
            value = (value * (131 + round * 2) + input:byte(index) + index * round) % 2147483647
        end
        output[#output + 1] = ("%08x"):format(value)
    end
    return table.concat(output)
end

function security.hostFingerprint(hostSecret)
    return security.keyedDigest(hostSecret, "HTP-HOST-IDENTITY"):sub(1, 12):upper()
end

function security.issueClientSecret(hostSecret, accountId, computerId)
    return common.randomToken(24)
        .. security.keyedDigest(
            hostSecret,
            "CLIENT|" .. tostring(accountId) .. "|" .. tostring(computerId) .. "|" .. tostring(common.now())
        ):sub(1, 16)
end

function security.clientProof(clientSecret, nonce, computerId, accountId)
    return security.keyedDigest(
        clientSecret,
        table.concat({ "CLIENT", tostring(nonce), tostring(computerId), tostring(accountId) }, "|")
    )
end

function security.hostProof(clientSecret, nonce, hostId, accountId, fingerprint)
    return security.keyedDigest(
        clientSecret,
        table.concat({
            "HOST",
            tostring(nonce),
            tostring(hostId),
            tostring(accountId),
            tostring(fingerprint),
        }, "|")
    )
end

function security.issueSession(hostSecret, accountId, computerId, nonce)
    return common.randomToken(24)
        .. security.keyedDigest(
            hostSecret,
            table.concat({ "SESSION", tostring(accountId), tostring(computerId), tostring(nonce), tostring(common.now()) }, "|")
        ):sub(1, 16)
end

function security.normalizeAccount(account, key)
    account.computerId = numericId(account.computerId) or numericId(key)
    account.computerHistory = type(account.computerHistory) == "table" and account.computerHistory or {}
    appendUnique(account.computerHistory, account.computerId)
    account.revokedComputers = type(account.revokedComputers) == "table" and account.revokedComputers or {}
    account.purchaseHistory = type(account.purchaseHistory) == "table" and account.purchaseHistory or {}
    account.transferHistory = type(account.transferHistory) == "table" and account.transferHistory or {}
    account.accessStatus = tostring(account.accessStatus or "active")
    if account.accessStatus ~= "active"
        and account.accessStatus ~= "suspended"
        and account.accessStatus ~= "banned" then
        account.accessStatus = "active"
    end
    account.accessReason = trim(account.accessReason):sub(1, 80)
    account.clientSecret = type(account.clientSecret) == "string"
        and account.clientSecret ~= "" and account.clientSecret or nil
    account.lastTransferAt = tonumber(account.lastTransferAt)
    return account
end

function security.normalizeState(state)
    state = type(state) == "table" and state or {}
    state.schema = security.SCHEMA
    state.accounts = type(state.accounts) == "table" and state.accounts or {}
    state.auditLog = type(state.auditLog) == "table" and state.auditLog or {}
    state.joinRequests = type(state.joinRequests) == "table" and state.joinRequests or {}
    state.inviteCodes = type(state.inviteCodes) == "table" and state.inviteCodes or {}
    state.transferCodes = type(state.transferCodes) == "table" and state.transferCodes or {}
    state.deniedTerminals = type(state.deniedTerminals) == "table" and state.deniedTerminals or {}
    state.revokedComputers = type(state.revokedComputers) == "table" and state.revokedComputers or {}
    state.nextAuditId = math.max(1, math.floor(tonumber(state.nextAuditId) or (#state.auditLog + 1)))
    for key, account in pairs(state.accounts) do
        security.normalizeAccount(account, key)
    end
    return state
end

function security.findAccount(state, accountId)
    accountId = tostring(accountId or ""):upper()
    for key, account in pairs(state.accounts or {}) do
        if tostring(account.id or ""):upper() == accountId then
            return account, tostring(key)
        end
    end
end

function security.findAccountByComputer(state, computerId)
    local key = tostring(numericId(computerId) or "")
    return state.accounts and state.accounts[key], key
end

function security.recordAudit(state, action, account, detail, actor)
    state.auditLog = type(state.auditLog) == "table" and state.auditLog or {}
    state.nextAuditId = math.max(1, math.floor(tonumber(state.nextAuditId) or (#state.auditLog + 1)))
    local entry = {
        id = state.nextAuditId,
        at = common.now(),
        actor = tostring(actor or ("HOST #" .. tostring(os.getComputerID()))),
        action = tostring(action or "unknown"),
        accountId = account and tostring(account.id) or nil,
        computerId = account and numericId(account.computerId) or nil,
        detail = trim(detail):sub(1, 160),
    }
    state.nextAuditId = state.nextAuditId + 1
    state.auditLog[#state.auditLog + 1] = entry
    return entry
end

function security.recordPurchase(account, purchaseType, itemId, details)
    account.purchaseHistory = type(account.purchaseHistory) == "table" and account.purchaseHistory or {}
    details = type(details) == "table" and details or {}
    account.purchaseHistory[#account.purchaseHistory + 1] = {
        at = common.now(),
        type = tostring(purchaseType or "purchase"),
        item = tostring(itemId or "unknown"),
        quantity = math.max(1, math.floor(tonumber(details.quantity) or 1)),
        level = tonumber(details.level),
        cost = math.max(0, tonumber(details.cost) or 0),
        balance = math.max(0, tonumber(details.balance) or 0),
    }
    while #account.purchaseHistory > 200 do
        table.remove(account.purchaseHistory, 1)
    end
end

local function codeExists(state, code)
    return state.inviteCodes[code] ~= nil or state.transferCodes[code] ~= nil
end

local function newCode(state, prefix, hostSecret)
    for attempt = 1, 20 do
        local source = common.randomToken(12)
            .. security.keyedDigest(hostSecret, prefix .. "|" .. tostring(common.now()) .. "|" .. tostring(attempt))
        local code = prefix .. "-" .. source:sub(1, 8):upper()
        if not codeExists(state, code) then
            return code
        end
    end
    return prefix .. "-" .. tostring(common.now()):sub(-8)
end

function security.cleanup(state, now)
    now = tonumber(now) or common.now()
    for code, invite in pairs(state.inviteCodes or {}) do
        if tonumber(invite.expiresAt) and tonumber(invite.expiresAt) <= now then
            state.inviteCodes[code] = nil
        end
    end
    for code, transfer in pairs(state.transferCodes or {}) do
        if tonumber(transfer.expiresAt) and tonumber(transfer.expiresAt) <= now then
            state.transferCodes[code] = nil
        end
    end
end

function security.createInvite(state, hostSecret, now)
    now = tonumber(now) or common.now()
    security.cleanup(state, now)
    -- Keep the host UI unambiguous: generating a new invite revokes any older
    -- unused invite instead of leaving hidden valid codes behind.
    state.inviteCodes = {}
    local code = newCode(state, "JOIN", hostSecret)
    state.inviteCodes[code] = {
        code = code,
        createdAt = now,
        expiresAt = now + security.INVITE_TTL_MS,
        usesRemaining = 1,
    }
    return state.inviteCodes[code]
end

function security.consumeInvite(state, requestedCode, now)
    now = tonumber(now) or common.now()
    local code = security.normalizeCode(requestedCode)
    local invite = state.inviteCodes and state.inviteCodes[code]
    if not invite then
        return false, "Invite code was not found"
    end
    if (tonumber(invite.expiresAt) or 0) <= now then
        state.inviteCodes[code] = nil
        return false, "Invite code expired"
    end
    if (tonumber(invite.usesRemaining) or 0) < 1 then
        state.inviteCodes[code] = nil
        return false, "Invite code was already used"
    end
    state.inviteCodes[code] = nil
    return true, invite
end

function security.queueJoin(state, computerId, displayName, now)
    now = tonumber(now) or common.now()
    local key = tostring(numericId(computerId) or computerId)
    local existing = state.joinRequests[key]
    if existing then
        existing.lastSeenAt = now
        existing.displayName = common.sanitizeName(displayName, existing.displayName)
        return existing, false
    end
    local request = {
        computerId = numericId(computerId),
        displayName = common.sanitizeName(displayName, "Node " .. key),
        requestedAt = now,
        lastSeenAt = now,
    }
    state.joinRequests[key] = request
    return request, true
end

function security.createTransferCode(state, account, hostSecret, now)
    now = tonumber(now) or common.now()
    security.cleanup(state, now)
    if account.accessStatus ~= "active" then
        return nil, "Account access is not active", { code = "access_blocked" }
    end
    if account.lastTransferAt
        and now - account.lastTransferAt < security.TRANSFER_COOLDOWN_MS then
        return nil, "Transfer cooldown is active", {
            code = "transfer_cooldown",
            remainingMs = security.TRANSFER_COOLDOWN_MS - (now - account.lastTransferAt),
        }
    end
    for _, transfer in pairs(state.transferCodes) do
        if transfer.accountId == account.id and (tonumber(transfer.expiresAt) or 0) > now then
            return transfer, nil, { existing = true }
        end
    end
    local code = newCode(state, "MOVE", hostSecret)
    local entry = {
        code = code,
        accountId = account.id,
        fromComputerId = numericId(account.computerId),
        createdAt = now,
        expiresAt = now + security.TRANSFER_TTL_MS,
        approvalRequired = false,
    }
    state.transferCodes[code] = entry
    return entry
end

function security.requestTransfer(state, requestedCode, newComputerId, now)
    now = tonumber(now) or common.now()
    security.cleanup(state, now)
    local code = security.normalizeCode(requestedCode)
    local transfer = state.transferCodes and state.transferCodes[code]
    if not transfer then
        return nil, "Transfer code is invalid or expired", { code = "transfer_invalid" }
    end
    newComputerId = numericId(newComputerId)
    if not newComputerId then
        return nil, "New computer ID is invalid", { code = "transfer_target_invalid" }
    end
    if state.accounts[tostring(newComputerId)] then
        return nil, "This computer already owns an account", { code = "transfer_target_in_use" }
    end
    local account = security.findAccount(state, transfer.accountId)
    if not account then
        state.transferCodes[code] = nil
        return nil, "Transfer account no longer exists", { code = "transfer_invalid" }
    end
    local alreadyPending = transfer.requestedComputerId == newComputerId
        and transfer.approvalRequired == true
    transfer.requestedComputerId = newComputerId
    transfer.requestedAt = alreadyPending and transfer.requestedAt or now
    transfer.approvalRequired = (tonumber(account.lifetimeData) or 0) >= security.SUSPICIOUS_LIFETIME
        or #(account.transferHistory or {}) >= 2
    return transfer, nil, {
        code = transfer.approvalRequired and "transfer_approval_required" or "transfer_ready",
        approvalRequired = transfer.approvalRequired,
        alreadyPending = alreadyPending,
    }
end

function security.applyTransfer(state, accountId, newComputerId, method, now)
    now = tonumber(now) or common.now()
    newComputerId = numericId(newComputerId)
    if not newComputerId then
        return nil, "New computer ID is invalid"
    end
    local account, oldKey = security.findAccount(state, accountId)
    if not account then
        return nil, "Account was not found"
    end
    local newKey = tostring(newComputerId)
    if state.accounts[newKey] and state.accounts[newKey] ~= account then
        return nil, "New computer already owns an account"
    end

    local oldComputerId = numericId(account.computerId) or numericId(oldKey)
    state.accounts[oldKey] = nil
    state.accounts[newKey] = account
    account.computerId = newComputerId
    appendUnique(account.computerHistory, oldComputerId)
    appendUnique(account.computerHistory, newComputerId)
    if oldComputerId and oldComputerId ~= newComputerId then
        account.revokedComputers[tostring(oldComputerId)] = true
        state.revokedComputers[tostring(oldComputerId)] = account.id
    end
    state.revokedComputers[newKey] = nil
    state.deniedTerminals[newKey] = nil
    state.joinRequests[newKey] = nil
    account.clientSecret = nil
    account.lastTransferAt = now
    account.lastSeenAt = now
    account.transferHistory[#account.transferHistory + 1] = {
        at = now,
        fromComputerId = oldComputerId,
        toComputerId = newComputerId,
        method = tostring(method or "transfer"),
    }
    for code, transfer in pairs(state.transferCodes) do
        if transfer.accountId == account.id then
            state.transferCodes[code] = nil
        end
    end
    return account, nil, oldComputerId
end

function security.setAccess(account, accessStatus, reason)
    if accessStatus ~= "active" and accessStatus ~= "suspended" and accessStatus ~= "banned" then
        return false, "Invalid access state"
    end
    account.accessStatus = accessStatus
    account.accessReason = accessStatus == "active" and "" or trim(reason):sub(1, 80)
    account.accessChangedAt = common.now()
    return true
end

return security
