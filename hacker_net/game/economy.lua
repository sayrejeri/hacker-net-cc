local economy = {}

economy.MAX_VALUE = 9000000000000000
economy.PRESTIGE_BASE = 5000000000
economy.PRESTIGE_GROWTH = 8
economy.PRESTIGE_BONUS = 0.25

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

economy.UPGRADE_CATEGORIES = {
    { id = "active", name = "ACTIVE" },
    { id = "core", name = "CORE" },
    { id = "utility", name = "UTILITY" },
}

economy.UPGRADES = {
    {
        id = "click",
        category = "active",
        name = "Click Payload",
        field = "clickLevel",
        baseCost = 20,
        growth = 1.72,
        unlock = 0,
        color = "cyan",
        purchaseMessage = "Click payload upgraded",
    },
    {
        id = "critical",
        category = "active",
        name = "Critical Exploit",
        field = "criticalLevel",
        baseCost = 500,
        growth = 2.20,
        unlock = 250,
        maxLevel = 10,
        color = "magenta",
        purchaseMessage = "Critical exploit tuned",
    },
    {
        id = "chain",
        category = "active",
        name = "Exploit Chain",
        field = "chainLevel",
        baseCost = 4000,
        growth = 2.25,
        unlock = 4000,
        maxLevel = 10,
        color = "purple",
        purchaseMessage = "Exploit chain extended",
    },
    {
        id = "overclock",
        category = "core",
        name = "Core Overclock",
        field = "overclockLevel",
        baseCost = 750,
        growth = 2.55,
        unlock = 0,
        color = "orange",
        purchaseMessage = "Core network overclocked",
    },
    {
        id = "cooling",
        category = "core",
        name = "Cooling Array",
        field = "coolingLevel",
        baseCost = 50000,
        growth = 2.40,
        unlock = 50000,
        maxLevel = 10,
        color = "lightBlue",
        purchaseMessage = "Cooling array expanded",
    },
    {
        id = "fabrication",
        category = "utility",
        name = "Fabrication Optimizer",
        field = "fabricationLevel",
        baseCost = 100000,
        growth = 2.35,
        unlock = 100000,
        maxLevel = 15,
        color = "yellow",
        purchaseMessage = "Core fabrication optimized",
    },
}

economy.CRITICAL_MULTIPLIER = 4

local coreById = {}
for _, core in ipairs(economy.CORE_TIERS) do
    coreById[core.id] = core
end

local upgradeById = {}
for _, upgrade in ipairs(economy.UPGRADES) do
    upgradeById[upgrade.id] = upgrade
end

local function safeNumber(value, fallback)
    value = tonumber(value)
    if not value or value ~= value or value < 0 then
        return fallback or 0
    end
    return math.min(value, economy.MAX_VALUE)
end

local function boundedCost(value)
    value = tonumber(value)
    if not value or value ~= value or value >= economy.MAX_VALUE then
        return economy.MAX_VALUE
    end
    return math.max(1, math.floor(value))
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
        runClicks = 0,
        clickLevel = 0,
        criticalLevel = 0,
        criticalHits = 0,
        chainLevel = 0,
        chainProgress = 0,
        chainBursts = 0,
        overclockLevel = 0,
        coolingLevel = 0,
        fabricationLevel = 0,
        prestigeCount = 0,
        runDataEarned = 0,
        runActiveSeconds = 0,
        runStartedAt = now or 0,
        fastestPrestigeSeconds = nil,
        prestigeHistory = {},
        cores = {},
        recentRequests = {},
        recentRequestOrder = {},
        purchaseHistory = {},
        transferHistory = {},
        revokedComputers = {},
        accessStatus = "active",
        accessReason = "",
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
    account.runClicks = math.floor(safeNumber(account.runClicks))
    account.clickLevel = math.floor(safeNumber(account.clickLevel))
    account.criticalLevel = math.min(10, math.floor(safeNumber(account.criticalLevel)))
    account.criticalHits = math.floor(safeNumber(account.criticalHits))
    account.chainLevel = math.min(10, math.floor(safeNumber(account.chainLevel)))
    account.chainProgress = math.floor(safeNumber(account.chainProgress))
    account.chainBursts = math.floor(safeNumber(account.chainBursts))
    account.overclockLevel = math.floor(safeNumber(account.overclockLevel))
    account.coolingLevel = math.min(10, math.floor(safeNumber(account.coolingLevel)))
    account.fabricationLevel = math.min(15, math.floor(safeNumber(account.fabricationLevel)))
    account.prestigeCount = math.floor(safeNumber(account.prestigeCount))
    account.runDataEarned = safeNumber(account.runDataEarned, account.lifetimeData)
    account.runActiveSeconds = safeNumber(account.runActiveSeconds)
    account.runStartedAt = tonumber(account.runStartedAt) or tonumber(account.createdAt) or 0
    account.fastestPrestigeSeconds = tonumber(account.fastestPrestigeSeconds)
    account.prestigeHistory = type(account.prestigeHistory) == "table"
        and account.prestigeHistory or {}
    account.cores = type(account.cores) == "table" and account.cores or {}
    account.recentRequests = type(account.recentRequests) == "table" and account.recentRequests or {}
    account.recentRequestOrder = type(account.recentRequestOrder) == "table" and account.recentRequestOrder or {}
    account.purchaseHistory = type(account.purchaseHistory) == "table" and account.purchaseHistory or {}
    account.transferHistory = type(account.transferHistory) == "table" and account.transferHistory or {}
    account.revokedComputers = type(account.revokedComputers) == "table" and account.revokedComputers or {}
    account.accessStatus = tostring(account.accessStatus or "active")
    if account.accessStatus ~= "active"
        and account.accessStatus ~= "suspended"
        and account.accessStatus ~= "banned" then
        account.accessStatus = "active"
    end
    account.accessReason = tostring(account.accessReason or ""):sub(1, 80)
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

function economy.getUpgrade(id)
    return upgradeById[id]
end

function economy.clickValue(account)
    return math.max(1, math.floor((1 + (account.clickLevel or 0)) * economy.prestigeMultiplier(account)))
end

function economy.prestigeMultiplier(account)
    return 1 + (math.floor(safeNumber(account.prestigeCount)) * economy.PRESTIGE_BONUS)
end

function economy.prestigeRequirement(account)
    local count = math.floor(safeNumber(account.prestigeCount))
    return boundedCost(economy.PRESTIGE_BASE * (economy.PRESTIGE_GROWTH ^ count))
end

function economy.upgradeLevel(account, upgradeId)
    local upgrade = upgradeById[upgradeId]
    if not upgrade then
        return nil
    end
    return math.floor(safeNumber(account[upgrade.field]))
end

function economy.upgradeCost(account, upgradeId)
    local upgrade = upgradeById[upgradeId]
    if not upgrade then
        return nil
    end
    local level = economy.upgradeLevel(account, upgradeId)
    if upgrade.maxLevel and level >= upgrade.maxLevel then
        return nil
    end
    return boundedCost(upgrade.baseCost * (upgrade.growth ^ level))
end

function economy.clickUpgradeCost(account)
    return economy.upgradeCost(account, "click")
end

function economy.criticalChance(account)
    return math.min(0.20, (account.criticalLevel or 0) * 0.02)
end

function economy.chainInterval(account, levelOverride)
    local level = tonumber(levelOverride) or account.chainLevel or 0
    if level < 1 then
        return nil
    end
    return math.max(16, 26 - level)
end

function economy.chainBonusMultiplier(account, levelOverride)
    local level = tonumber(levelOverride) or account.chainLevel or 0
    if level < 1 then
        return 0
    end
    return 2 + level
end

function economy.coolingBonusPerLevel(account)
    return (account.coolingLevel or 0) * 0.025
end

function economy.overclockMultiplier(account)
    local overclockStep = 0.25 + economy.coolingBonusPerLevel(account)
    return 1 + ((account.overclockLevel or 0) * overclockStep)
end

function economy.overclockCost(account)
    return economy.upgradeCost(account, "overclock")
end

function economy.fabricationDiscount(account)
    return math.min(0.30, (account.fabricationLevel or 0) * 0.02)
end

local function discountedCoreCost(account, rawCost)
    local discounted = math.floor(rawCost * (1 - economy.fabricationDiscount(account)))
    return math.max(1, discounted)
end

function economy.coreCost(account, coreId)
    local core = coreById[coreId]
    if not core then
        return nil
    end
    local owned = account.cores[coreId] or 0
    local rawCost = boundedCost(core.baseCost * (core.growth ^ owned))
    return discountedCoreCost(account, rawCost)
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
        local rawCost = boundedCost(core.baseCost * (core.growth ^ (owned + index)))
        local cost = discountedCoreCost(account, rawCost)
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
        local rawCost = boundedCost(core.baseCost * (core.growth ^ (owned + amount)))
        local cost = discountedCoreCost(account, rawCost)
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
    return rate * economy.overclockMultiplier(account) * economy.prestigeMultiplier(account)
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

function economy.applyClick(account, randomRoll)
    local clickValue = economy.clickValue(account)
    local amount = clickValue
    local critical = false
    local chain = false
    local chainBonus = 0

    local criticalChance = economy.criticalChance(account)
    if criticalChance > 0 then
        local roll = tonumber(randomRoll)
        if roll == nil then
            roll = math.random()
        end
        if roll < criticalChance then
            critical = true
            amount = clickValue * economy.CRITICAL_MULTIPLIER
            account.criticalHits = (account.criticalHits or 0) + 1
        end
    end

    if (account.chainLevel or 0) > 0 then
        local interval = economy.chainInterval(account)
        account.chainProgress = (account.chainProgress or 0) + 1
        if account.chainProgress >= interval then
            account.chainProgress = 0
            chain = true
            chainBonus = clickValue * economy.chainBonusMultiplier(account)
            amount = amount + chainBonus
            account.chainBursts = (account.chainBursts or 0) + 1
        end
    else
        account.chainProgress = 0
    end

    account.data = math.min(economy.MAX_VALUE, account.data + amount)
    account.lifetimeData = math.min(economy.MAX_VALUE, account.lifetimeData + amount)
    account.runDataEarned = math.min(economy.MAX_VALUE, (account.runDataEarned or 0) + amount)
    account.totalClicks = account.totalClicks + 1
    account.runClicks = (account.runClicks or 0) + 1
    return amount, {
        critical = critical,
        chain = chain,
        chainBonus = chainBonus,
        criticalAmount = critical and amount - chainBonus or 0,
    }
end

function economy.applyClicks(account, count, randomSource)
    count = math.max(0, math.min(100000, math.floor(tonumber(count) or 0)))
    local total = 0
    local criticals = 0
    local chains = 0
    local highestCritical = 0
    local longestChain = 0
    for index = 1, count do
        local roll
        if type(randomSource) == "function" then
            roll = randomSource(index)
        end
        local amount, result = economy.applyClick(account, roll)
        total = total + amount
        if result.critical then
            criticals = criticals + 1
            highestCritical = math.max(highestCritical, result.criticalAmount or amount)
        end
        if result.chain then
            chains = chains + 1
            longestChain = math.max(longestChain, economy.chainInterval(account) or 0)
        end
    end
    return total, {
        count = count,
        criticals = criticals,
        chains = chains,
        highestCritical = highestCritical,
        longestChain = longestChain,
    }
end

function economy.applyProduction(account, seconds)
    seconds = math.max(0, tonumber(seconds) or 0)
    local amount = economy.coreRate(account) * seconds
    if amount <= 0 then
        return 0
    end
    account.data = math.min(economy.MAX_VALUE, account.data + amount)
    account.lifetimeData = math.min(economy.MAX_VALUE, account.lifetimeData + amount)
    account.runDataEarned = math.min(economy.MAX_VALUE, (account.runDataEarned or 0) + amount)
    return amount
end

function economy.networkWorth(account)
    local worth = safeNumber(account.data)
    for _, core in ipairs(economy.CORE_TIERS) do
        local owned = math.floor(safeNumber(account.cores[core.id]))
        if owned > 0 then
            local estimate = core.baseCost * ((core.growth ^ owned) - 1) / math.max(0.0001, core.growth - 1)
            worth = math.min(economy.MAX_VALUE, worth + math.min(economy.MAX_VALUE, estimate))
        end
    end
    worth = worth + (safeNumber(account.prestigeCount) * economy.PRESTIGE_BASE)
    return math.min(economy.MAX_VALUE, worth)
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
    local upgrade = upgradeById[upgradeId]
    if not upgrade then
        return false, "Unknown upgrade", { code = "unknown_upgrade" }
    end
    local level = economy.upgradeLevel(account, upgradeId)
    if account.lifetimeData < upgrade.unlock then
        return false, "Upgrade is still locked", {
            code = "upgrade_locked",
            needLifetime = upgrade.unlock,
            lifetime = account.lifetimeData,
            short = math.max(0, upgrade.unlock - account.lifetimeData),
        }
    end
    if upgrade.maxLevel and level >= upgrade.maxLevel then
        return false, "Upgrade is already maxed", {
            code = "upgrade_maxed",
            maxLevel = upgrade.maxLevel,
        }
    end
    local cost = economy.upgradeCost(account, upgradeId)
    if not cost then
        return false, "Upgrade is already maxed", {
            code = "upgrade_maxed",
            maxLevel = upgrade.maxLevel,
        }
    end
    if account.data < cost then
        return false, "Not enough data", notEnoughData(account, cost)
    end
    account.data = account.data - cost
    account[upgrade.field] = level + 1
    return true, upgrade.purchaseMessage, {
        code = "purchase_complete",
        cost = cost,
        level = level + 1,
        balance = account.data,
    }
end

local function percentText(value)
    local amount = (tonumber(value) or 0) * 100
    if math.abs(amount - math.floor(amount)) < 0.0001 then
        return tostring(math.floor(amount)) .. "%"
    end
    return string.format("%.1f%%", amount)
end

function economy.upgradeEffect(account, upgradeId, levelOverride)
    local upgrade = upgradeById[upgradeId]
    if not upgrade then
        return "UNKNOWN"
    end
    local level = tonumber(levelOverride)
    if level == nil then
        level = economy.upgradeLevel(account, upgradeId)
    end

    if upgradeId == "click" then
        return "+" .. tostring(1 + level) .. " DATA / HACK"
    elseif upgradeId == "critical" then
        if level < 1 then
            return "DISABLED"
        end
        return percentText(math.min(0.20, level * 0.02))
            .. " CHANCE FOR x" .. tostring(economy.CRITICAL_MULTIPLIER)
    elseif upgradeId == "chain" then
        if level < 1 then
            return "DISABLED"
        end
        return "EVERY " .. tostring(economy.chainInterval(account, level))
            .. " HACKS: +" .. tostring(economy.chainBonusMultiplier(account, level)) .. "x"
    elseif upgradeId == "overclock" then
        local step = 0.25 + economy.coolingBonusPerLevel(account)
        return "PASSIVE OUTPUT x" .. string.format("%.2f", 1 + (level * step))
    elseif upgradeId == "cooling" then
        return "OVERCLOCK +" .. percentText(0.25 + (level * 0.025)) .. " / LV"
    elseif upgradeId == "fabrication" then
        return percentText(math.min(0.30, level * 0.02)) .. " CORE DISCOUNT"
    end
    return "UNKNOWN"
end

function economy.upgradeSnapshot(account)
    local upgrades = {}
    for _, upgrade in ipairs(economy.UPGRADES) do
        local level = economy.upgradeLevel(account, upgrade.id)
        local maxed = upgrade.maxLevel ~= nil and level >= upgrade.maxLevel
        upgrades[#upgrades + 1] = {
            id = upgrade.id,
            category = upgrade.category,
            name = upgrade.name,
            level = level,
            maxLevel = upgrade.maxLevel,
            maxed = maxed,
            unlock = upgrade.unlock,
            unlocked = account.lifetimeData >= upgrade.unlock,
            cost = maxed and nil or economy.upgradeCost(account, upgrade.id),
            effect = economy.upgradeEffect(account, upgrade.id, level),
            nextEffect = maxed and nil or economy.upgradeEffect(account, upgrade.id, level + 1),
            color = upgrade.color,
        }
    end
    return upgrades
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
        runClicks = account.runClicks,
        clickLevel = account.clickLevel,
        clickValue = economy.clickValue(account),
        clickUpgradeCost = economy.clickUpgradeCost(account),
        criticalLevel = account.criticalLevel,
        criticalChance = economy.criticalChance(account),
        criticalHits = account.criticalHits,
        chainLevel = account.chainLevel,
        chainProgress = account.chainProgress,
        chainInterval = economy.chainInterval(account),
        chainBursts = account.chainBursts,
        overclockLevel = account.overclockLevel,
        overclockMultiplier = economy.overclockMultiplier(account),
        overclockCost = economy.overclockCost(account),
        coolingLevel = account.coolingLevel,
        fabricationLevel = account.fabricationLevel,
        fabricationDiscount = economy.fabricationDiscount(account),
        prestigeCount = account.prestigeCount,
        prestigeMultiplier = economy.prestigeMultiplier(account),
        prestigeRequirement = economy.prestigeRequirement(account),
        runDataEarned = account.runDataEarned,
        runActiveSeconds = account.runActiveSeconds,
        fastestPrestigeSeconds = account.fastestPrestigeSeconds,
        canPrestige = account.runDataEarned >= economy.prestigeRequirement(account),
        networkWorth = economy.networkWorth(account),
        selectedTitle = account.selectedTitle,
        achievementPoints = account.achievementPoints,
        taskStreak = account.taskStreak,
        communityCodeSet = account.communityCodeVerifier ~= nil,
        pinSet = account.pinVerifier ~= nil,
        leaderboardAnonymous = account.leaderboardAnonymous == true,
        coreRate = economy.coreRate(account),
        rank = economy.rank(account),
        cores = cores,
        upgrades = economy.upgradeSnapshot(account),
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
            prestige = account.prestigeCount or 0,
            title = account.selectedTitle,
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
