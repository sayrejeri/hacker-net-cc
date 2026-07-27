local economy = dofile("hacker_net/game/economy.lua")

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

local migrated = {
    id = "HN-000011",
    displayName = "Legacy",
    data = 10,
    lifetimeData = 20,
    totalClicks = 3,
    clickLevel = 1,
    overclockLevel = 1,
    cores = { script = 1 },
}
economy.normalizeAccount(migrated)
equal(migrated.criticalLevel, 0, "legacy critical migration")
equal(migrated.chainLevel, 0, "legacy chain migration")
equal(migrated.coolingLevel, 0, "legacy cooling migration")
equal(migrated.fabricationLevel, 0, "legacy fabrication migration")

local critical = economy.newAccount("HN-000012", "Critical", 0, 12)
critical.lifetimeData = 500
critical.data = economy.upgradeCost(critical, "critical")
local criticalBought = economy.buyUpgrade(critical, "critical")
equal(criticalBought, true, "buy critical exploit")
equal(critical.criticalLevel, 1, "critical level")
local criticalGain, criticalResult = economy.applyClick(critical, 0)
equal(criticalGain, 4, "critical click gain")
equal(criticalResult.critical, true, "critical click result")
equal(critical.criticalHits, 1, "critical hit stat")

local chain = economy.newAccount("HN-000013", "Chain", 0, 13)
chain.lifetimeData = 4000
chain.data = economy.upgradeCost(chain, "chain")
local chainBought = economy.buyUpgrade(chain, "chain")
equal(chainBought, true, "buy exploit chain")
chain.chainProgress = economy.chainInterval(chain) - 1
local chainGain, chainResult = economy.applyClick(chain, 1)
equal(chainGain, 4, "chain burst click gain")
equal(chainResult.chain, true, "chain burst result")
equal(chain.chainBursts, 1, "chain burst stat")
equal(chain.chainProgress, 0, "chain progress resets")

local cooled = economy.newAccount("HN-000014", "Cooling", 0, 14)
cooled.lifetimeData = 100000
cooled.overclockLevel = 2
cooled.data = economy.upgradeCost(cooled, "cooling")
local coolingBought = economy.buyUpgrade(cooled, "cooling")
equal(coolingBought, true, "buy cooling array")
close(economy.overclockMultiplier(cooled), 1.55, "cooling improves overclock")

local fabricated = economy.newAccount("HN-000015", "Fabrication", 0, 15)
fabricated.lifetimeData = 100000
fabricated.data = economy.upgradeCost(fabricated, "fabrication")
local fabricationBought = economy.buyUpgrade(fabricated, "fabrication")
equal(fabricationBought, true, "buy fabrication optimizer")
close(economy.fabricationDiscount(fabricated), 0.02, "fabrication discount")
equal(economy.coreCost(fabricated, "script"), 24, "discounted script core")

local locked = economy.newAccount("HN-000016", "Locked", 0, 16)
locked.data = 1000000
local lockedBought, _, lockedDetails = economy.buyUpgrade(locked, "chain")
equal(lockedBought, false, "reject locked upgrade")
equal(lockedDetails.code, "upgrade_locked", "locked upgrade code")

local maxed = economy.newAccount("HN-000017", "Maxed", 0, 17)
maxed.lifetimeData = 1000000000
maxed.criticalLevel = 10
equal(economy.upgradeCost(maxed, "critical"), nil, "maxed upgrade has no cost")
local maxedBought, _, maxedDetails = economy.buyUpgrade(maxed, "critical")
equal(maxedBought, false, "reject maxed upgrade")
equal(maxedDetails.code, "upgrade_maxed", "maxed upgrade code")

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
equal(#snapshot.upgrades, 6, "six upgrade paths")
equal(snapshot.upgrades[1].category, "active", "upgrade category")
equal(snapshot.upgrades[6].id, "fabrication", "utility upgrade snapshot")

print("economy_spec.lua: all tests passed")
