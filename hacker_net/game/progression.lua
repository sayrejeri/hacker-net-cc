local progression = {}

progression.SCHEMA = 4
progression.DAY_SECONDS = 24 * 60 * 60
progression.WEEK_SECONDS = 7 * progression.DAY_SECONDS
progression.SEASON_SECONDS = 30 * progression.DAY_SECONDS
progression.PRESTIGE_BASE = 5000000000
progression.PRESTIGE_GROWTH = 8
progression.PRESTIGE_BONUS = 0.25

progression.TASKS = {
    { id = "hack_100", name = "Packet Storm", field = "hacks", target = 100, reward = 2000 },
    { id = "earn_25k", name = "Data Haul", field = "earned", target = 25000, reward = 5000 },
    { id = "cores_3", name = "Core Builder", field = "cores", target = 3, reward = 10000 },
    { id = "upgrade_1", name = "Power Tune", field = "upgrades", target = 1, reward = 7500 },
    { id = "crit_10", name = "Critical Window", field = "criticals", target = 10, reward = 10000 },
    { id = "chain_3", name = "Chain Reaction", field = "chains", target = 3, reward = 12000 },
}

progression.ACHIEVEMENTS = {
    { id = "first_hack", name = "First Contact", title = "PACKET PUNCHER", points = 5 },
    { id = "hacks_1k", name = "Clickstorm", title = "CLICKSTORM", points = 15 },
    { id = "data_100k", name = "Root Access", title = "ROOT ACCESS", points = 10 },
    { id = "data_1b", name = "Data Baron", title = "DATA BARON", points = 30 },
    { id = "cores_10", name = "Core Builder", title = "CORE BUILDER", points = 10 },
    { id = "cores_100", name = "Core Tycoon", title = "CORE TYCOON", points = 30 },
    { id = "crit_100", name = "Critical Mass", title = "CRITICAL MASS", points = 20 },
    { id = "chains_50", name = "Chain Reaction", title = "CHAIN REACTION", points = 20 },
    { id = "prestige_1", name = "Rebooted", title = "REBOOTED", points = 25 },
    { id = "prestige_5", name = "Ascended", title = "ASCENDED", points = 60 },
    { id = "tasks_7", name = "Uptime Hero", title = "UPTIME HERO", points = 35 },
}

progression.CATEGORIES = {
    { id = "lifetime", name = "LIFETIME DATA" },
    { id = "balance", name = "CURRENT DATA" },
    { id = "daily_earnings", name = "DAILY EARNINGS" },
    { id = "weekly_earnings", name = "WEEKLY EARNINGS" },
    { id = "season", name = "SEASON RANK" },
    { id = "rate", name = "DATA / SECOND" },
    { id = "lifetime_hacks", name = "LIFETIME HACKS" },
    { id = "weekly_hacks", name = "WEEKLY HACKS" },
    { id = "critical", name = "HIGHEST CRIT" },
    { id = "chain", name = "LONGEST CHAIN" },
    { id = "cores", name = "CORES OWNED" },
    { id = "worth", name = "NETWORK WORTH" },
    { id = "prestige", name = "PRESTIGES" },
    { id = "fastest_prestige", name = "FASTEST PRESTIGE", lowerBetter = true },
    { id = "achievements", name = "ACHIEVEMENT POINTS" },
    { id = "task_streak", name = "TASK STREAK" },
}

progression.DEFAULT_PUBLIC_CATEGORIES = {
    "lifetime",
    "balance",
    "daily_earnings",
    "weekly_earnings",
    "season",
    "rate",
    "lifetime_hacks",
    "weekly_hacks",
    "critical",
    "chain",
    "cores",
    "worth",
    "prestige",
    "fastest_prestige",
    "achievements",
    "task_streak",
}

local categoryById = {}
for _, category in ipairs(progression.CATEGORIES) do
    categoryById[category.id] = category
end

local achievementById = {}
for _, achievement in ipairs(progression.ACHIEVEMENTS) do
    achievementById[achievement.id] = achievement
end

local function safeNumber(value, fallback)
    value = tonumber(value)
    if not value or value ~= value or value < 0 then
        return fallback or 0
    end
    return math.min(value, 9000000000000000)
end

local function countCores(account)
    local count = 0
    for _, amount in pairs(account.cores or {}) do
        count = count + math.floor(safeNumber(amount))
    end
    return count
end

local function periodIndexes(state)
    local seconds = safeNumber(state.networkRuntimeSeconds)
    local lengths = type(state.periodLengths) == "table" and state.periodLengths or {}
    local daySeconds = math.max(60, tonumber(lengths.day) or progression.DAY_SECONDS)
    local weekSeconds = math.max(daySeconds, tonumber(lengths.week) or progression.WEEK_SECONDS)
    local seasonSeconds = math.max(daySeconds, tonumber(lengths.season) or progression.SEASON_SECONDS)
    return {
        day = math.floor(seconds / daySeconds),
        week = math.floor(seconds / weekSeconds),
        season = math.floor(seconds / seasonSeconds),
    }
end

local function blankPeriod(index)
    return {
        index = index,
        earned = 0,
        hacks = 0,
        criticals = 0,
        chains = 0,
        cores = 0,
        upgrades = 0,
        prestiges = 0,
        tasks = 0,
    }
end

local function ensurePeriod(account, name, index)
    account.periodStats = type(account.periodStats) == "table" and account.periodStats or {}
    local period = account.periodStats[name]
    if type(period) ~= "table" or tonumber(period.index) ~= tonumber(index) then
        period = blankPeriod(index)
        account.periodStats[name] = period
    end
    for field, value in pairs(blankPeriod(index)) do
        if field ~= "index" then
            period[field] = safeNumber(period[field], value)
        end
    end
    return period
end

function progression.normalizeState(state)
    state.schema = progression.SCHEMA
    state.networkRuntimeSeconds = safeNumber(state.networkRuntimeSeconds)
    state.periodLengths = type(state.periodLengths) == "table" and state.periodLengths or {}
    state.periodLengths.day = math.max(
        60,
        tonumber(state.periodLengths.day) or progression.DAY_SECONDS
    )
    state.periodLengths.week = math.max(
        state.periodLengths.day,
        tonumber(state.periodLengths.week) or progression.WEEK_SECONDS
    )
    state.periodLengths.season = math.max(
        state.periodLengths.day,
        tonumber(state.periodLengths.season) or progression.SEASON_SECONDS
    )
    state.periods = type(state.periods) == "table" and state.periods or periodIndexes(state)
    local indexes = periodIndexes(state)
    state.periods.day = tonumber(state.periods.day) or indexes.day
    state.periods.week = tonumber(state.periods.week) or indexes.week
    state.periods.season = tonumber(state.periods.season) or indexes.season
    state.previousRanks = type(state.previousRanks) == "table" and state.previousRanks or {}
    state.leaderboardHistory = type(state.leaderboardHistory) == "table"
        and state.leaderboardHistory or {}
    state.hallOfFame = type(state.hallOfFame) == "table" and state.hallOfFame or {}
    state.networkMilestones = type(state.networkMilestones) == "table"
        and state.networkMilestones or {}
    return state
end

function progression.configurePeriods(state, config)
    progression.normalizeState(state)
    config = type(config) == "table" and config or {}
    local day = math.max(60, tonumber(config.networkDaySeconds) or progression.DAY_SECONDS)
    local weekDays = math.max(1, math.floor(tonumber(config.leaderboardWeekDays) or 7))
    local seasonDays = math.max(1, math.floor(tonumber(config.leaderboardSeasonDays) or 30))
    state.periodLengths.day = day
    state.periodLengths.week = day * weekDays
    state.periodLengths.season = day * seasonDays
    state.periods = periodIndexes(state)
    return state.periodLengths
end

function progression.normalizeAccount(account, state)
    state = progression.normalizeState(state or { networkRuntimeSeconds = 0 })
    account.prestigeCount = math.floor(safeNumber(account.prestigeCount))
    account.runDataEarned = safeNumber(account.runDataEarned, account.lifetimeData or 0)
    account.runClicks = math.floor(safeNumber(account.runClicks))
    account.runActiveSeconds = safeNumber(account.runActiveSeconds)
    account.runStartedAt = tonumber(account.runStartedAt) or 0
    account.fastestPrestigeSeconds = tonumber(account.fastestPrestigeSeconds)
    account.lastPrestigeAt = tonumber(account.lastPrestigeAt)
    account.prestigeHistory = type(account.prestigeHistory) == "table"
        and account.prestigeHistory or {}
    account.highestCriticalHit = safeNumber(account.highestCriticalHit)
    account.longestExploitChain = math.floor(safeNumber(account.longestExploitChain))
    account.achievements = type(account.achievements) == "table" and account.achievements or {}
    account.achievementPoints = math.floor(safeNumber(account.achievementPoints))
    account.selectedTitle = tostring(account.selectedTitle or ""):sub(1, 24)
    account.taskStreak = math.floor(safeNumber(account.taskStreak))
    account.bestTaskStreak = math.floor(safeNumber(account.bestTaskStreak))
    account.totalTasksCompleted = math.floor(safeNumber(account.totalTasksCompleted))
    account.lastTaskCompletedDay = tonumber(account.lastTaskCompletedDay)
    account.leaderboardAnonymous = account.leaderboardAnonymous == true
    local indexes = periodIndexes(state)
    ensurePeriod(account, "daily", indexes.day)
    ensurePeriod(account, "weekly", indexes.week)
    ensurePeriod(account, "season", indexes.season)
    if type(account.dailyTask) ~= "table"
        or tonumber(account.dailyTask.day) ~= indexes.day then
        local definition = progression.TASKS[(indexes.day % #progression.TASKS) + 1]
        account.dailyTask = {
            day = indexes.day,
            id = definition.id,
            progress = 0,
            completed = false,
        }
    end
    return account
end

function progression.prestigeRequirement(account)
    local count = math.floor(safeNumber(account.prestigeCount))
    local value = progression.PRESTIGE_BASE * (progression.PRESTIGE_GROWTH ^ count)
    return math.min(9000000000000000, math.floor(value))
end

function progression.prestigeMultiplier(account)
    return 1 + (math.floor(safeNumber(account.prestigeCount)) * progression.PRESTIGE_BONUS)
end

function progression.canPrestige(account)
    local requirement = progression.prestigeRequirement(account)
    return safeNumber(account.runDataEarned) >= requirement, requirement
end

function progression.performPrestige(account, now)
    local allowed, requirement = progression.canPrestige(account)
    if not allowed then
        return false, "Not enough run Data to prestige", {
            code = "prestige_locked",
            need = requirement,
            earned = safeNumber(account.runDataEarned),
            short = math.max(0, requirement - safeNumber(account.runDataEarned)),
        }
    end
    local duration = math.max(1, math.floor(safeNumber(account.runActiveSeconds)))
    account.prestigeCount = math.floor(safeNumber(account.prestigeCount)) + 1
    account.fastestPrestigeSeconds = not account.fastestPrestigeSeconds
        and duration or math.min(account.fastestPrestigeSeconds, duration)
    account.lastPrestigeAt = tonumber(now) or 0
    account.prestigeHistory = type(account.prestigeHistory) == "table"
        and account.prestigeHistory or {}
    account.prestigeHistory[#account.prestigeHistory + 1] = {
        at = tonumber(now) or 0,
        prestige = account.prestigeCount,
        duration = duration,
        requirement = requirement,
    }

    account.data = 0
    account.runDataEarned = 0
    account.runActiveSeconds = 0
    account.runStartedAt = tonumber(now) or 0
    account.runClicks = 0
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
    account.periodStats.daily.prestiges = account.periodStats.daily.prestiges + 1
    account.periodStats.weekly.prestiges = account.periodStats.weekly.prestiges + 1
    account.periodStats.season.prestiges = account.periodStats.season.prestiges + 1

    return true, "Prestige " .. tostring(account.prestigeCount) .. " complete", {
        code = "prestige_complete",
        prestige = account.prestigeCount,
        duration = duration,
        multiplier = progression.prestigeMultiplier(account),
        nextRequirement = progression.prestigeRequirement(account),
    }
end

local function currentTaskDefinition(account)
    local id = account.dailyTask and account.dailyTask.id
    for _, definition in ipairs(progression.TASKS) do
        if definition.id == id then
            return definition
        end
    end
    return progression.TASKS[1]
end

local function addPeriodValue(account, field, amount)
    amount = safeNumber(amount)
    for _, name in ipairs({ "daily", "weekly", "season" }) do
        local period = account.periodStats[name]
        period[field] = safeNumber(period[field]) + amount
    end
end

local function updateTask(account, state, field, amount)
    progression.normalizeAccount(account, state)
    local task = account.dailyTask
    local definition = currentTaskDefinition(account)
    if task.completed or definition.field ~= field then
        return nil
    end
    task.progress = math.min(definition.target, safeNumber(task.progress) + safeNumber(amount))
    if task.progress < definition.target then
        return nil
    end

    task.completed = true
    task.completedAt = state.networkRuntimeSeconds
    local day = state.periods.day
    if account.lastTaskCompletedDay == day - 1 then
        account.taskStreak = account.taskStreak + 1
    elseif account.lastTaskCompletedDay ~= day then
        account.taskStreak = 1
    end
    account.lastTaskCompletedDay = day
    account.bestTaskStreak = math.max(account.bestTaskStreak, account.taskStreak)
    account.totalTasksCompleted = account.totalTasksCompleted + 1
    addPeriodValue(account, "tasks", 1)

    local reward = math.floor(definition.reward * progression.prestigeMultiplier(account))
    account.data = math.min(9000000000000000, safeNumber(account.data) + reward)
    account.lifetimeData = math.min(9000000000000000, safeNumber(account.lifetimeData) + reward)
    account.runDataEarned = math.min(9000000000000000, safeNumber(account.runDataEarned) + reward)
    addPeriodValue(account, "earned", reward)
    task.reward = reward
    return {
        id = definition.id,
        name = definition.name,
        reward = reward,
        streak = account.taskStreak,
    }
end

function progression.recordEarn(account, state, amount)
    progression.normalizeAccount(account, state)
    addPeriodValue(account, "earned", amount)
    return updateTask(account, state, "earned", amount)
end

function progression.recordHacks(account, state, count, details)
    progression.normalizeAccount(account, state)
    count = math.floor(safeNumber(count))
    details = type(details) == "table" and details or {}
    local criticals = math.floor(safeNumber(details.criticals))
    local chains = math.floor(safeNumber(details.chains))
    addPeriodValue(account, "hacks", count)
    addPeriodValue(account, "criticals", criticals)
    addPeriodValue(account, "chains", chains)
    account.highestCriticalHit = math.max(
        safeNumber(account.highestCriticalHit),
        safeNumber(details.highestCritical)
    )
    account.longestExploitChain = math.max(
        math.floor(safeNumber(account.longestExploitChain)),
        math.floor(safeNumber(details.longestChain))
    )
    return updateTask(account, state, "hacks", count)
        or updateTask(account, state, "criticals", criticals)
        or updateTask(account, state, "chains", chains)
end

function progression.recordPurchase(account, state, purchaseType, quantity)
    progression.normalizeAccount(account, state)
    quantity = math.max(1, math.floor(safeNumber(quantity, 1)))
    local field = purchaseType == "core" and "cores" or "upgrades"
    addPeriodValue(account, field, quantity)
    return updateTask(account, state, field, quantity)
end

local function achievementReached(id, account)
    if id == "first_hack" then
        return safeNumber(account.totalClicks) >= 1
    elseif id == "hacks_1k" then
        return safeNumber(account.totalClicks) >= 1000
    elseif id == "data_100k" then
        return safeNumber(account.lifetimeData) >= 100000
    elseif id == "data_1b" then
        return safeNumber(account.lifetimeData) >= 1000000000
    elseif id == "cores_10" then
        return countCores(account) >= 10
    elseif id == "cores_100" then
        return countCores(account) >= 100
    elseif id == "crit_100" then
        return safeNumber(account.criticalHits) >= 100
    elseif id == "chains_50" then
        return safeNumber(account.chainBursts) >= 50
    elseif id == "prestige_1" then
        return safeNumber(account.prestigeCount) >= 1
    elseif id == "prestige_5" then
        return safeNumber(account.prestigeCount) >= 5
    elseif id == "tasks_7" then
        return safeNumber(account.bestTaskStreak) >= 7
    end
    return false
end

function progression.evaluateAchievements(account, now)
    local unlocked = {}
    account.achievements = type(account.achievements) == "table" and account.achievements or {}
    account.achievementPoints = math.floor(safeNumber(account.achievementPoints))
    for _, definition in ipairs(progression.ACHIEVEMENTS) do
        if not account.achievements[definition.id] and achievementReached(definition.id, account) then
            account.achievements[definition.id] = {
                at = tonumber(now) or 0,
                title = definition.title,
                points = definition.points,
            }
            account.achievementPoints = account.achievementPoints + definition.points
            unlocked[#unlocked + 1] = {
                id = definition.id,
                name = definition.name,
                title = definition.title,
                points = definition.points,
            }
        end
    end
    return unlocked
end

function progression.availableTitles(account)
    local titles = {}
    for _, definition in ipairs(progression.ACHIEVEMENTS) do
        if account.achievements and account.achievements[definition.id] then
            titles[#titles + 1] = definition.title
        end
    end
    return titles
end

function progression.setTitle(account, requested)
    requested = tostring(requested or ""):upper():sub(1, 24)
    if requested == "" then
        account.selectedTitle = ""
        return true
    end
    for _, title in ipairs(progression.availableTitles(account)) do
        if title == requested then
            account.selectedTitle = title
            return true
        end
    end
    return false, "Title is not unlocked"
end

local function valueFor(account, categoryId, economy)
    local daily = account.periodStats and account.periodStats.daily or {}
    local weekly = account.periodStats and account.periodStats.weekly or {}
    local season = account.periodStats and account.periodStats.season or {}
    if categoryId == "lifetime" then
        return safeNumber(account.lifetimeData)
    elseif categoryId == "balance" then
        return safeNumber(account.data)
    elseif categoryId == "daily_earnings" then
        return safeNumber(daily.earned)
    elseif categoryId == "weekly_earnings" then
        return safeNumber(weekly.earned)
    elseif categoryId == "season" then
        return safeNumber(season.earned) + safeNumber(season.tasks) * 10000
    elseif categoryId == "rate" then
        return economy and economy.coreRate(account) or 0
    elseif categoryId == "lifetime_hacks" then
        return safeNumber(account.totalClicks)
    elseif categoryId == "weekly_hacks" then
        return safeNumber(weekly.hacks)
    elseif categoryId == "critical" then
        return safeNumber(account.highestCriticalHit)
    elseif categoryId == "chain" then
        return safeNumber(account.longestExploitChain)
    elseif categoryId == "cores" then
        return countCores(account)
    elseif categoryId == "worth" then
        if economy and type(economy.networkWorth) == "function" then
            return economy.networkWorth(account)
        end
        return safeNumber(account.data) + safeNumber(account.lifetimeData)
    elseif categoryId == "prestige" then
        return safeNumber(account.prestigeCount)
    elseif categoryId == "fastest_prestige" then
        return tonumber(account.fastestPrestigeSeconds) or math.huge
    elseif categoryId == "achievements" then
        return safeNumber(account.achievementPoints)
    elseif categoryId == "task_streak" then
        return safeNumber(account.taskStreak)
    end
    return 0
end

function progression.board(state, accounts, economy, categoryId, limit)
    local category = categoryById[categoryId] or categoryById.lifetime
    local board = {}
    for _, account in pairs(accounts or {}) do
        progression.normalizeAccount(account, state)
        local value = valueFor(account, category.id, economy)
        if not (category.lowerBetter and value == math.huge) then
            board[#board + 1] = {
                id = account.id,
                name = account.leaderboardAnonymous
                    and ("ANONYMOUS " .. tostring(account.id):sub(-3))
                    or account.displayName,
                title = account.selectedTitle ~= "" and account.selectedTitle or nil,
                anonymous = account.leaderboardAnonymous,
                value = value,
                category = category.id,
            }
        end
    end
    table.sort(board, function(left, right)
        if left.value == right.value then
            return tostring(left.name):lower() < tostring(right.name):lower()
        end
        if category.lowerBetter then
            return left.value < right.value
        end
        return left.value > right.value
    end)
    local previous = state.previousRanks and state.previousRanks[category.id] or {}
    for index, row in ipairs(board) do
        row.rank = index
        local oldRank = previous and tonumber(previous[row.id])
        row.movement = oldRank and (oldRank - index) or 0
    end
    while #board > (tonumber(limit) or 10) do
        table.remove(board)
    end
    return board
end

function progression.placement(state, accounts, economy, categoryId, accountId)
    local board = progression.board(state, accounts, economy, categoryId, 1000000)
    for _, row in ipairs(board) do
        if tostring(row.id) == tostring(accountId) then
            return row
        end
    end
end

local function captureRanks(state, accounts, economy)
    state.previousRanks = {}
    for _, category in ipairs(progression.CATEGORIES) do
        state.previousRanks[category.id] = {}
        local board = progression.board(state, accounts, economy, category.id, 1000000)
        for _, row in ipairs(board) do
            state.previousRanks[category.id][row.id] = row.rank
        end
    end
end

local function recordPeriodWinners(state, accounts, economy, periodType, periodIndex)
    local categories = periodType == "week"
        and { "weekly_earnings", "weekly_hacks", "prestige" }
        or { "season", "lifetime", "achievements" }
    for _, categoryId in ipairs(categories) do
        local winners = progression.board(state, accounts, economy, categoryId, 3)
        if #winners > 0 then
            state.leaderboardHistory[#state.leaderboardHistory + 1] = {
                period = periodType,
                index = periodIndex,
                category = categoryId,
                winners = winners,
            }
            local winner = winners[1]
            state.hallOfFame[#state.hallOfFame + 1] = {
                period = periodType,
                index = periodIndex,
                category = categoryId,
                accountId = winner.id,
                name = winner.name,
                value = winner.value,
            }
        end
    end
    while #state.leaderboardHistory > 24 do
        table.remove(state.leaderboardHistory, 1)
    end
    while #state.hallOfFame > 100 do
        table.remove(state.hallOfFame, 1)
    end
end

function progression.tickClock(state, accounts, economy, seconds)
    progression.normalizeState(state)
    seconds = math.max(0, tonumber(seconds) or 0)
    local before = {
        day = state.periods.day,
        week = state.periods.week,
        season = state.periods.season,
    }
    local previousRuntime = state.networkRuntimeSeconds
    state.networkRuntimeSeconds = previousRuntime + seconds
    local after = periodIndexes(state)
    -- Leaderboard builders normalize account periods, so capture the closing
    -- period while the clock still points at it. Otherwise the first board
    -- calculation after a boundary would reset the very counters being saved.
    state.networkRuntimeSeconds = previousRuntime
    if after.day ~= before.day then
        captureRanks(state, accounts, economy)
    end
    if after.week ~= before.week then
        recordPeriodWinners(state, accounts, economy, "week", before.week)
    end
    if after.season ~= before.season then
        recordPeriodWinners(state, accounts, economy, "season", before.season)
    end
    state.networkRuntimeSeconds = previousRuntime + seconds
    state.periods = after
    for _, account in pairs(accounts or {}) do
        progression.normalizeAccount(account, state)
        if account.accessStatus == "active" then
            account.runActiveSeconds = safeNumber(account.runActiveSeconds) + seconds
        end
    end
    return {
        dayChanged = after.day ~= before.day,
        weekChanged = after.week ~= before.week,
        seasonChanged = after.season ~= before.season,
    }
end

function progression.taskSnapshot(account, state)
    progression.normalizeAccount(account, state)
    local definition = currentTaskDefinition(account)
    local task = account.dailyTask
    return {
        id = definition.id,
        name = definition.name,
        field = definition.field,
        target = definition.target,
        progress = safeNumber(task.progress),
        completed = task.completed == true,
        reward = task.reward or math.floor(definition.reward * progression.prestigeMultiplier(account)),
        streak = account.taskStreak,
        bestStreak = account.bestTaskStreak,
        networkDay = state.periods.day,
    }
end

function progression.achievementSnapshot(account)
    local unlocked = {}
    for _, definition in ipairs(progression.ACHIEVEMENTS) do
        local record = account.achievements and account.achievements[definition.id]
        unlocked[#unlocked + 1] = {
            id = definition.id,
            name = definition.name,
            title = definition.title,
            points = definition.points,
            unlocked = record ~= nil,
            unlockedAt = record and record.at or nil,
        }
    end
    return {
        points = account.achievementPoints or 0,
        selectedTitle = account.selectedTitle,
        entries = unlocked,
        titles = progression.availableTitles(account),
    }
end

function progression.publicCategories(config)
    local configured = type(config) == "table" and config.publicLeaderboardCategories
    if type(configured) ~= "table" or #configured == 0 then
        local copy = {}
        for _, id in ipairs(progression.DEFAULT_PUBLIC_CATEGORIES) do
            copy[#copy + 1] = id
        end
        return copy
    end
    local output = {}
    for _, id in ipairs(configured) do
        if categoryById[id] then
            output[#output + 1] = id
        end
    end
    return #output > 0 and output or progression.publicCategories(nil)
end

function progression.category(id)
    return categoryById[id]
end

function progression.achievement(id)
    return achievementById[id]
end

return progression
