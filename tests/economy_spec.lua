local economy = dofile("hacker_net/game/economy.lua")

local function equal(actual, expected, label)
    if actual ~= expected then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

local account = economy.newAccount("7", "Tester", 0)
equal(account.data, 0, "new account data")
equal(economy.clickValue(account), 1, "initial click value")

local gained = economy.applyClick(account)
equal(gained, 1, "first click gain")
equal(account.data, 1, "first click balance")
equal(account.lifetimeData, 1, "first click lifetime")
equal(account.totalClicks, 1, "first click count")

account.data = 25
local bought, message = economy.buyCore(account, "script")
equal(bought, true, message or "buy script core")
equal(account.data, 0, "script core deduction")
equal(account.cores.script, 1, "script core count")
equal(economy.coreRate(account), 1, "script core rate")

local produced = economy.applyProduction(account, 1)
equal(produced, 1, "one second production")
equal(account.data, 1, "production balance")

account.data = economy.clickUpgradeCost(account)
local upgraded = economy.buyUpgrade(account, "click")
equal(upgraded, true, "buy click upgrade")
equal(account.clickLevel, 1, "click upgrade level")
equal(economy.clickValue(account), 2, "upgraded click value")

account.data = economy.overclockCost(account)
local overclocked = economy.buyUpgrade(account, "overclock")
equal(overclocked, true, "buy overclock")
equal(account.overclockLevel, 1, "overclock level")
equal(economy.coreRate(account), 1.25, "overclocked core rate")

local board = economy.leaderboard({
    one = account,
    two = economy.newAccount("8", "Other", 0),
}, 10)
equal(board[1].name, "Tester", "leaderboard order")

local bulk = economy.newAccount("HN-000009", "Bulk", 0, 9)
bulk.data = 100000
local bulkBought = economy.buyCore(bulk, "script", 10)
equal(bulkBought, true, "buy ten cores")
equal(bulk.cores.script, 10, "bulk core count")
local beforeMax = bulk.cores.script
local maxBought = economy.buyCore(bulk, "script", "max")
equal(maxBought, true, "buy max cores")
if bulk.cores.script <= beforeMax then
    error("buy max did not purchase cores")
end

local poor = economy.newAccount("HN-000010", "Poor", 0, 10)
local rejected, rejectionMessage, rejectionDetails = economy.buyCore(poor, "script", 1)
equal(rejected, false, "reject unaffordable core")
equal(rejectionMessage, "Not enough data", "unaffordable message")
equal(rejectionDetails.code, "not_enough_data", "unaffordable code")
equal(rejectionDetails.need, 25, "unaffordable required amount")
equal(rejectionDetails.balance, 0, "unaffordable balance")
equal(rejectionDetails.short, 25, "unaffordable shortfall")

local snapshot = economy.snapshot(poor)
equal(snapshot.cores[1].cost, 25, "snapshot next cost")
if snapshot.cores[1].cost10 <= snapshot.cores[1].cost then
    error("snapshot buy-ten quote is not cumulative")
end
equal(snapshot.cores[1].maxAmount, 0, "snapshot max quantity without data")
equal(snapshot.cores[1].maxCost, 0, "snapshot max cost without data")

print("economy_spec.lua: all tests passed")
