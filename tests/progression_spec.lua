local economy = dofile("hacker_net/game/economy.lua")
local progression = dofile("hacker_net/game/progression.lua")

local function equal(actual, expected, label)
    if actual ~= expected then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

local function close(actual, expected, label)
    if math.abs(actual - expected) > 0.000001 then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

local state = progression.normalizeState({
    schema = 3,
    networkRuntimeSeconds = 0,
})
progression.configurePeriods(state, {
    networkDaySeconds = 60,
    leaderboardWeekDays = 2,
    leaderboardSeasonDays = 3,
})
equal(state.schema, 4, "progression schema migration")
equal(economy.PRESTIGE_BASE, progression.PRESTIGE_BASE, "prestige base stays in sync")
equal(economy.PRESTIGE_GROWTH, progression.PRESTIGE_GROWTH, "prestige growth stays in sync")
equal(economy.PRESTIGE_BONUS, progression.PRESTIGE_BONUS, "prestige bonus stays in sync")
equal(state.periodLengths.day, 60, "test network day")
equal(state.periodLengths.week, 120, "test network week")
equal(state.periodLengths.season, 180, "test season")

local account = economy.newAccount("HN-000001", "Tester", 1000, 42)
account.communityCodeVerifier = "saved-community-code"
account.pinVerifier = "saved-pin"
account.clientSecret = "saved-client"
progression.normalizeAccount(account, state)
equal(account.dailyTask.id, "hack_100", "first rotating task")

local gained, clickDetails = economy.applyClicks(account, 100, function()
    return 1
end)
local completed = progression.recordHacks(account, state, 100, clickDetails)
progression.recordEarn(account, state, gained)
equal(completed.id, "hack_100", "hack task completed")
equal(account.dailyTask.completed, true, "daily task completion flag")
equal(account.taskStreak, 1, "first task streak")
equal(account.totalTasksCompleted, 1, "task completion count")
equal(account.data, gained + completed.reward, "task reward added to balance")
equal(account.periodStats.daily.hacks, 100, "daily hacks")
equal(account.periodStats.weekly.hacks, 100, "weekly hacks")

local unlocked = progression.evaluateAchievements(account, 2000)
if #unlocked < 1 or not account.achievements.first_hack then
    error("first-hack achievement was not unlocked")
end
local titleOk, titleError = progression.setTitle(account, "PACKET PUNCHER")
equal(titleOk, true, titleError or "select achievement title")
equal(account.selectedTitle, "PACKET PUNCHER", "selected title")

local lifetimeBeforePrestige = account.lifetimeData
account.data = 999999
account.runDataEarned = progression.prestigeRequirement(account)
account.cores.script = 12
account.clickLevel = 9
account.criticalLevel = 4
local prestigeOk, prestigeMessage, prestigeDetails =
    progression.performPrestige(account, 3000)
equal(prestigeOk, true, prestigeMessage or "perform prestige")
equal(prestigeDetails.code, "prestige_complete", "prestige result code")
equal(account.prestigeCount, 1, "prestige count")
equal(account.data, 0, "prestige resets current balance")
equal(account.runDataEarned, 0, "prestige resets run earnings")
equal(account.cores.script, nil, "prestige resets cores")
equal(account.clickLevel, 0, "prestige resets upgrades")
equal(account.lifetimeData, lifetimeBeforePrestige, "prestige preserves lifetime Data")
equal(account.totalClicks, 100, "prestige preserves lifetime hacks")
equal(account.selectedTitle, "PACKET PUNCHER", "prestige preserves title")
equal(account.communityCodeVerifier, "saved-community-code", "prestige preserves community access")
equal(account.pinVerifier, "saved-pin", "prestige preserves PIN")
equal(account.clientSecret, "saved-client", "prestige preserves personal terminal access")
close(progression.prestigeMultiplier(account), 1.25, "prestige permanent multiplier")

account.cores.script = 1
account.clickLevel = 3
close(economy.coreRate(account), 1.25, "prestige passive output bonus")
equal(economy.clickValue(account), 5, "prestige active output bonus")

local other = economy.newAccount("HN-000002", "Other", 1000, 43)
progression.normalizeAccount(other, state)
other.lifetimeData = account.lifetimeData + 100
other.periodStats.weekly.earned = 500
account.periodStats.weekly.earned = 1000
local accounts = {
    one = account,
    two = other,
}
local board = progression.board(state, accounts, economy, "weekly_earnings", 10)
equal(board[1].id, account.id, "weekly leaderboard order")
account.leaderboardAnonymous = true
board = progression.board(state, accounts, economy, "weekly_earnings", 10)
equal(board[1].anonymous, true, "leaderboard privacy marker")
if not board[1].name:find("ANONYMOUS", 1, true) then
    error("private leaderboard name was not anonymized")
end

local dayChange = progression.tickClock(state, accounts, economy, 60)
equal(dayChange.dayChanged, true, "network-online day rollover")
equal(state.periods.day, 1, "network day index")
equal(account.periodStats.daily.hacks, 0, "daily counters reset on online day")
if not state.previousRanks.weekly_earnings then
    error("rank movement snapshot was not captured")
end

local weekChange = progression.tickClock(state, accounts, economy, 60)
equal(weekChange.weekChanged, true, "network-online week rollover")
if #state.leaderboardHistory < 1 or #state.hallOfFame < 1 then
    error("weekly winners were not preserved in history and Hall of Fame")
end
local weeklyWinnerValue
for _, history in ipairs(state.leaderboardHistory) do
    if history.period == "week" and history.category == "weekly_earnings" then
        weeklyWinnerValue = history.winners[1] and history.winners[1].value
        break
    end
end
equal(weeklyWinnerValue, 1000, "closing weekly earnings preserved before reset")
equal(account.periodStats.weekly.earned, 0, "weekly counters reset")

local seasonChange = progression.tickClock(state, accounts, economy, 60)
equal(seasonChange.seasonChanged, true, "network-online season rollover")
if #state.leaderboardHistory < 4 then
    error("season winners were not added to leaderboard history")
end

local categories = progression.publicCategories({
    publicLeaderboardCategories = { "prestige", "invalid", "achievements" },
})
equal(#categories, 2, "invalid public board categories removed")
equal(categories[1], "prestige", "configured public board order")
equal(categories[2], "achievements", "configured public board category")
equal(#progression.publicCategories(nil), 16, "all leaderboard categories are public by default")

print("progression_spec.lua: all tests passed")
