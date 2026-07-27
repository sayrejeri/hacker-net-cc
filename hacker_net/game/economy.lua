local economy = {}

economy.MAX_VALUE = 9000000000000000

economy.CORE_TIERS = {
    {
        id = "script",
        name = "Script Core",
        baseCost = 25,
        growth = 1.17,
        rate = 1,
        unlock = 0,
        color = "lime",
    },
    {
        id = "copper",
        name = "Copper Core",
        baseCost = 350,
        growth = 1.18,
        rate = 8,
        unlock = 250,
        color = "orange",
    },
    {
        id = "redstone",
        name = "Redstone Core",
        baseCost = 5000,
        growth = 1.19,
        rate = 65,
        unlock = 4000,
        color = "red",
    },
    {
        id = "diamond",
        name = "Diamond Core",
        baseCost = 75000,
        growth = 1.20,
        rate = 600,
        unlock = 50000,
        color = "lightBlue",
    },
    {
        id = "allthemodium",
        name = "Allthemodium Core",
        baseCost = 1500000,
        growth = 1.21,
        rate = 7500,
        unlock = 1000000,
        color = "yellow",
    },
    {
        id = "vibranium",
        name = "Vibranium Core",
        baseCost = 35000000,
        growth = 1.22,
        rate = 100000,
        unlock = 25000000,
        color = "cyan",
    },
    {
        id = "unobtainium",
        name = "Unobtainium Core",
        baseCost = 900000000,
        growth = 1.23,
        rate = 1500000,
        unlock = 600000000,
        color = "magenta",
    },
}

economy.RANKS = {
    { name = "LOCALHOST", unlock = 0 },
    { name = "SCRIPT KIDDIE", unlock = 250 },
    { name = "PACKET SNIFFER", unlock = 5000 },
    { name = "ROOT ACCESS", unlock = 100000 },
    { name = "MAINFRAME", unlock = 5000000 },
    { name = "QUANTUM NODE", unlock = 250000000 },
}

local coreById = {}
for _, core in ipairs(economy.CORE_TIERS) do
    coreById[core.id] = core
end

local function safeNumber(value, fallback)
    value = tonumber(value)
    if not value or value ~= value or value < 0 then
        return fallback or 0
    end
    return math.min(value, economy.MAX_VALUE)
end

function economy.newAccount(id, displayName, now, computerId)
    return {
        id = tostring(id),
        computerId = tonumber(computerId) or tonumber(id),
        computerHistory = { tonumber(computerId) or tonumber(id) },
        displayName = tostring(displayName or ("Node " .. tostring(id))):sub(1, 20),
        data = 0,
        lifetimeData = 0,
        totalClicks = 0,
        clickLevel = 0,
        overclockLevel = 0,
        cores = {},
        recentRequests = {},
        recentRequestOrder = {},
        createdAt = now or 0,
        lastSeenAt = now or 0,
    }
end

function economy.normalizeAccount(account)
    account.id = tostring(account.id or "unknown")
    account.computerId = tonumber(account.computerId) or tonumber(account.id)
    account.computerHistory = type(account.computerHistory) == "table"
        and account.computerHistory or { account.computerId }
    account.displayName = tostring(account.displayName or ("Node " .. account.id)):sub(1, 20)
    account.data = safeNumber(account.data)
    account.lifetimeData = safeNumber(account.lifetimeData)
    account.totalClicks = math.floor(safeNumber(account.totalClicks))
    account.clickLevel = math.floor(safeNumber(account.clickLevel))
    account.overclockLevel = math.floor(safeNumber(account.overclockLevel))
    account.cores = type(account.cores) == "table" and account.cores or {}
    account.recentRequests = type(account.recentRequests) == "table" and account.recentRequests or {}
    account.recentRequestOrder = type(account.recentRequestOrder) == "table" and account.recentRequestOrder or {}
    for id in pairs(account.cores) do
        if not coreById[id] then
            account.cores[id] = nil
        else
            account.cores[id] = math.floor(safeNumber(account.cores[id]))
        end
    end
    return account
end

function economy.getCore(id)
    return coreById[id]
end

function economy.clickValue(account)
    return 1 + (account.clickLevel or 0)
end

function economy.clickUpgradeCost(account)
    return math.floor(20 * (1.72 ^ (account.clickLevel or 0)))
end

function economy.overclockMultiplier(account)
    return 1 + ((account.overclockLevel or 0) * 0.25)
end

function economy.overclockCost(account)
    return math.floor(750 * (2.55 ^ (account.overclockLevel or 0)))
end

function economy.coreCost(account, coreId)
    local core = coreById[coreId]
    if not core then
        return nil
    end
    local owned = account.cores[coreId] or 0
    return math.floor(core.baseCost * (core.growth ^ owned))
end

function economy.coreBulkCost(account, coreId, amount)
    local core = coreById[coreId]
    if not core then
        return nil, 0
    end
    amount = math.max(0, math.floor(tonumber(amount) or 0))
    local owned = account.cores[coreId] or 0
    local total = 0
    local affordable = 0
    for index = 0, amount - 1 do
        local cost = math.floor(core.baseCost * (core.growth ^ (owned + index)))
        if total + cost > economy.MAX_VALUE then
            break
        end
        total = total + cost
        affordable = affordable + 1
    end
    return total, affordable
end

function economy.maxAffordableCore(account, coreId)
    local core = coreById[coreId]
    if not core then
        return 0, 0
    end
    local total, amount = 0, 0
    local owned = account.cores[coreId] or 0
    while amount < 100000 do
        local cost = math.floor(core.baseCost * (core.growth ^ (owned + amount)))
        if cost < 1 or total + cost > account.data then
            break
        end
        total = total + cost
        amount = amount + 1
    end
    return amount, total
end

function economy.coreRate(account)
    local rate = 0
    for _, core in ipairs(economy.CORE_TIERS) do
        rate = rate + ((account.cores[core.id] or 0) * core.rate)
    end
    return rate * economy.overclockMultiplier(account)
end

function economy.rank(account)
    local selected = economy.RANKS[1]
    for _, rank in ipairs(economy.RANKS) do
        if account.lifetimeData >= rank.unlock then
            selected = rank
        else
            break
        end
    end
    return selected.name
end

function economy.applyClick(account)
    local amount = economy.clickValue(account)
    account.data = math.min(economy.MAX_VALUE, account.data + amount)
    account.lifetimeData = math.min(economy.MAX_VALUE, account.lifetimeData + amount)
    account.totalClicks = account.totalClicks + 1
    return amount
end

function economy.applyProduction(account, seconds)
    seconds = math.max(0, tonumber(seconds) or 0)
    local amount = economy.coreRate(account) * seconds
    if amount <= 0 then
        return 0
    end
    account.data = math.min(economy.MAX_VALUE, account.data + amount)
    account.lifetimeData = math.min(economy.MAX_VALUE, account.lifetimeData + amount)
    return amount
end

local function notEnoughData(account, cost)
    cost = math.max(0, tonumber(cost) or 0)
    local balance = math.max(0, tonumber(account.data) or 0)
    return {
        code = "not_enough_data",
        need = cost,
        balance = balance,
        short = math.max(0, cost - balance),
    }
end

function economy.buyCore(account, coreId, requestedAmount)
    local core = coreById[coreId]
    if not core then
        return false, "Unknown core", { code = "unknown_core" }
    end
    if account.lifetimeData < core.unlock then
        return false, "Core is still locked", {
            code = "core_locked",
            needLifetime = core.unlock,
            lifetime = account.lifetimeData,
            short = math.max(0, core.unlock - account.lifetimeData),
        }
    end
    local amount
    if requestedAmount == "max" then
        amount = economy.maxAffordableCore(account, coreId)
    else
        amount = math.max(1, math.min(1000, math.floor(tonumber(requestedAmount) or 1)))
    end
    local cost, purchasable = economy.coreBulkCost(account, coreId, amount)
    amount = purchasable
    if amount < 1 then
        return false, "Not enough data", notEnoughData(account, economy.coreCost(account, coreId))
    end
    if account.data < cost then
        return false, "Not enough data", notEnoughData(account, cost)
    end
    account.data = account.data - cost
    account.cores[coreId] = (account.cores[coreId] or 0) + amount
    return true, core.name .. " x" .. amount .. " acquired", {
        code = "purchase_complete",
        cost = cost,
        quantity = amount,
        balance = account.data,
    }
end

function economy.buyUpgrade(account, upgradeId)
    if upgradeId == "click" then
        local cost = economy.clickUpgradeCost(account)
        if account.data < cost then
            return false, "Not enough data", notEnoughData(account, cost)
        end
        account.data = account.data - cost
        account.clickLevel = account.clickLevel + 1
        return true, "Click payload upgraded", {
            code = "purchase_complete",
            cost = cost,
            balance = account.data,
        }
    elseif upgradeId == "overclock" then
        local cost = economy.overclockCost(account)
        if account.data < cost then
            return false, "Not enough data", notEnoughData(account, cost)
        end
        account.data = account.data - cost
        account.overclockLevel = account.overclockLevel + 1
        return true, "Core network overclocked", {
            code = "purchase_complete",
            cost = cost,
            balance = account.data,
        }
    end
    return false, "Unknown upgrade", { code = "unknown_upgrade" }
end

function economy.snapshot(account)
    local cores = {}
    for _, core in ipairs(economy.CORE_TIERS) do
        local cost10, cost10Amount = economy.coreBulkCost(account, core.id, 10)
        local maxAmount, maxCost = economy.maxAffordableCore(account, core.id)
        cores[#cores + 1] = {
            id = core.id,
            name = core.name,
            owned = account.cores[core.id] or 0,
            rate = core.rate,
            cost = economy.coreCost(account, core.id),
            cost10 = cost10,
            cost10Amount = cost10Amount,
            maxAmount = maxAmount,
            maxCost = maxCost,
            unlock = core.unlock,
            unlocked = account.lifetimeData >= core.unlock,
            color = core.color,
        }
    end
    return {
        id = account.id,
        computerId = account.computerId,
        displayName = account.displayName,
        data = account.data,
        lifetimeData = account.lifetimeData,
        totalClicks = account.totalClicks,
        clickLevel = account.clickLevel,
        clickValue = economy.clickValue(account),
        clickUpgradeCost = economy.clickUpgradeCost(account),
        overclockLevel = account.overclockLevel,
        overclockMultiplier = economy.overclockMultiplier(account),
        overclockCost = economy.overclockCost(account),
        coreRate = economy.coreRate(account),
        rank = economy.rank(account),
        cores = cores,
    }
end

function economy.leaderboard(accounts, limit)
    local board = {}
    for _, account in pairs(accounts) do
        board[#board + 1] = {
            id = account.id,
            name = account.displayName,
            lifetimeData = account.lifetimeData,
            rate = economy.coreRate(account),
            rank = economy.rank(account),
        }
    end
    table.sort(board, function(left, right)
        if left.lifetimeData == right.lifetimeData then
            return left.name:lower() < right.name:lower()
        end
        return left.lifetimeData > right.lifetimeData
    end)
    while #board > (limit or 10) do
        table.remove(board)
    end
    return board
end

return economy
