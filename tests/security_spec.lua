local realDofile = dofile
local nowValue = 1000000
local tokenCounter = 0

local common = {
    now = function()
        return nowValue
    end,
    randomToken = function(length)
        tokenCounter = tokenCounter + 1
        local token = ("%x"):format(tokenCounter)
        return (token .. string.rep("a", tonumber(length) or 24)):sub(1, tonumber(length) or 24)
    end,
    sanitizeName = function(value, fallback)
        value = tostring(value or ""):gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if value == "" then
            value = fallback or "Operator"
        end
        return value:sub(1, 20)
    end,
}

dofile = function(path)
    if path == "/hacker_net/lib/common.lua" then
        return common
    end
    return realDofile(path)
end

os.getComputerID = function()
    return 99
end

local security = realDofile("hacker_net/lib/security.lua")

local function equal(actual, expected, label)
    if actual ~= expected then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

local fingerprint = security.hostFingerprint("host-secret")
equal(#fingerprint, 12, "host fingerprint length")
local clientProof = security.clientProof("client-secret", "nonce", 42, "HN-000001")
if clientProof == security.clientProof("other-secret", "nonce", 42, "HN-000001") then
    error("client proof ignored the client secret")
end
local hostProof = security.hostProof("client-secret", "nonce", 99, "HN-000001", fingerprint)
if hostProof == security.hostProof("client-secret", "nonce", 100, "HN-000001", fingerprint) then
    error("host proof ignored the host computer ID")
end
tokenCounter = 100
local sessionOne = security.issueSession("host-secret", "HN-000001", 42, "nonce")
tokenCounter = 100
local sessionTwo = security.issueSession("different-host-secret", "HN-000001", 42, "nonce")
if sessionOne == sessionTwo then
    error("session issuance ignored the saved host secret")
end

local account = {
    id = "HN-000001",
    computerId = 42,
    displayName = "Tester",
    lifetimeData = 500,
    data = 100,
    clientSecret = "old-secret",
}
local state = security.normalizeState({
    schema = 2,
    accounts = {
        ["42"] = account,
    },
})
equal(state.schema, 4, "schema migration")
equal(account.accessStatus, "active", "account access migration")
equal(account.computerHistory[1], 42, "computer history migration")
equal(account.data, 100, "schema migration preserves balance")

local invite = security.createInvite(state, "host-secret", nowValue)
if not invite.code:match("^JOIN%-%x%x%x%x%x%x%x%x$") then
    error("invite code format")
end
local inviteOk = security.consumeInvite(state, invite.code, nowValue + 1)
equal(inviteOk, true, "consume invite")
local reused = security.consumeInvite(state, invite.code, nowValue + 2)
equal(reused, false, "reject reused invite")

local join, created = security.queueJoin(state, 77, "New Player", nowValue)
equal(created, true, "create join request")
local sameJoin, createdAgain = security.queueJoin(state, 77, "New Player", nowValue + 100)
equal(createdAgain, false, "deduplicate join request")
equal(join, sameJoin, "reuse pending join request")

local audit = security.recordAudit(state, "test_action", account, "test detail", "HOST #99")
equal(audit.id, 1, "first audit id")
equal(state.auditLog[1].accountId, "HN-000001", "audit account ID")

security.recordPurchase(account, "core", "script", {
    quantity = 10,
    cost = 250,
    balance = 50,
})
equal(account.purchaseHistory[1].quantity, 10, "purchase quantity")
equal(account.purchaseHistory[1].item, "script", "purchase item")

local transfer = security.createTransferCode(state, account, "host-secret", nowValue)
if not transfer or not transfer.code:match("^MOVE%-%x%x%x%x%x%x%x%x$") then
    error("transfer code format")
end
local sameTransfer, sameTransferError, sameTransferDetails = security.createTransferCode(
    state,
    account,
    "host-secret",
    nowValue + 1
)
equal(sameTransferError, nil, "existing transfer code error")
equal(sameTransfer.code, transfer.code, "one pending transfer per account")
equal(sameTransferDetails.existing, true, "existing transfer marker")

local requested, requestError, requestDetails = security.requestTransfer(
    state,
    transfer.code,
    88,
    nowValue + 2
)
equal(requestError, nil, "request transfer error")
equal(requestDetails.approvalRequired, false, "normal transfer does not require approval")
equal(requested.requestedComputerId, 88, "requested transfer computer")

local transferred, transferError, oldComputerId = security.applyTransfer(
    state,
    account.id,
    88,
    "player code",
    nowValue + 3
)
equal(transferError, nil, "apply transfer error")
equal(oldComputerId, 42, "old transfer computer")
equal(state.accounts["42"], nil, "old account key removed")
equal(state.accounts["88"], transferred, "new account key assigned")
equal(transferred.computerId, 88, "account computer updated")
equal(transferred.clientSecret, nil, "client secret rotated for new computer")
equal(state.revokedComputers["42"], account.id, "old computer revoked")
equal(transferred.transferHistory[1].method, "player code", "transfer history")

local cooldownTransfer, _, cooldownDetails = security.createTransferCode(
    state,
    transferred,
    "host-secret",
    nowValue + 4
)
equal(cooldownTransfer, nil, "transfer cooldown blocks new code")
equal(cooldownDetails.code, "transfer_cooldown", "transfer cooldown code")

local highValue = security.normalizeAccount({
    id = "HN-000002",
    computerId = 55,
    displayName = "High Value",
    lifetimeData = security.SUSPICIOUS_LIFETIME,
    data = 0,
}, 55)
state.accounts["55"] = highValue
local highCode = security.createTransferCode(
    state,
    highValue,
    "host-secret",
    nowValue + security.TRANSFER_COOLDOWN_MS
)
local duplicateRequest, _, duplicateDetails = security.requestTransfer(
    state,
    highCode.code,
    88,
    nowValue + security.TRANSFER_COOLDOWN_MS + 1
)
equal(duplicateRequest, nil, "computer cannot own two profiles")
equal(duplicateDetails.code, "transfer_target_in_use", "duplicate profile rejection code")
local highRequest, _, highDetails = security.requestTransfer(
    state,
    highCode.code,
    66,
    nowValue + security.TRANSFER_COOLDOWN_MS + 1
)
equal(highRequest.approvalRequired, true, "high-value transfer approval")
equal(highDetails.code, "transfer_approval_required", "high-value transfer code")

local accessOk = security.setAccess(highValue, "banned", "Testing")
equal(accessOk, true, "set banned access")
equal(highValue.accessStatus, "banned", "banned state")
equal(highValue.accessReason, "Testing", "ban reason")

local communityCode = assert(security.issueCommunityCode(
    state,
    transferred,
    "host-secret",
    nowValue
))
if not communityCode:match("^%d%d%d%d%-%d%d%d%d$") then
    error("community access code format")
end
local communityAccount, communityError = security.findAccountByCommunityCode(
    state,
    "host-secret",
    communityCode
)
equal(communityError, nil, "community code lookup error")
equal(communityAccount, transferred, "community code account")
local wrongHostAccount = security.findAccountByCommunityCode(
    state,
    "different-host-secret",
    communityCode
)
equal(wrongHostAccount, nil, "community code is bound to host secret")

local pinOk, pinError = security.setPin(transferred, "host-secret", "123456")
equal(pinOk, true, "set community PIN")
equal(pinError, nil, "set community PIN error")
equal(security.verifyPin(transferred, "host-secret", "123456"), true, "verify community PIN")
equal(security.verifyPin(transferred, "host-secret", "654321"), false, "reject wrong community PIN")

local quick = assert(security.createQuickLogin(
    state,
    transferred,
    "host-secret",
    nowValue
))
if not quick.code:match("^QL%-%d%d%d%d%d%d$") then
    error("quick login code format")
end
local quickAccount = security.consumeQuickLogin(state, quick.code, nowValue + 1)
equal(quickAccount, transferred, "consume quick login")
local quickReuse = security.consumeQuickLogin(state, quick.code, nowValue + 2)
equal(quickReuse, nil, "quick login is one-use")

local terminalRequest, terminalCreated = security.queueCommunityTerminal(
    state,
    123,
    "Spawn Kiosk",
    nowValue
)
equal(terminalCreated, true, "create community terminal request")
equal(terminalRequest.computerId, 123, "community terminal computer")
local terminal = security.approveCommunityTerminal(
    state,
    123,
    "Spawn Kiosk",
    nowValue + 1
)
equal(terminal.status, "active", "approve community terminal")
equal(state.communityTerminalRequests["123"], nil, "clear terminal request")
equal(security.setCommunityTerminalStatus(state, 123, "revoked"), true, "revoke community terminal")
equal(terminal.status, "revoked", "community terminal revoked status")

print("security_spec.lua: all tests passed")
