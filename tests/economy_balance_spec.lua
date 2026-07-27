local economy = dofile("hacker_net/game/economy.lua")

local function equal(actual, expected, label)
    if actual ~= expected then
        error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
    end
end

local account = economy.newAccount("HN-000100", "Balance", 0, 100)
account.lifetimeData = economy.MAX_VALUE

for _, upgrade in ipairs(economy.UPGRADES) do
    local previous
    local limit = upgrade.maxLevel or 12
    for level = 0, limit - 1 do
        account[upgrade.field] = level
        local cost = economy.upgradeCost(account, upgrade.id)
        if not cost or cost < 1 or cost > economy.MAX_VALUE then
            error(upgrade.id .. " produced an invalid level cost")
        end
        if previous and cost <= previous then
            error(upgrade.id .. " costs do not grow by level")
        end
        previous = cost
    end
end

account.criticalLevel = 10
equal(economy.criticalChance(account), 0.20, "critical chance cap")

account.chainLevel = 10
equal(economy.chainInterval(account), 16, "chain interval cap")
equal(economy.chainBonusMultiplier(account), 12, "chain burst cap")

local expectedMaxClickMultiplier = 1
    + (economy.criticalChance(account) * (economy.CRITICAL_MULTIPLIER - 1))
    + (economy.chainBonusMultiplier(account) / economy.chainInterval(account))
if expectedMaxClickMultiplier > 2.5 then
    error("active upgrades overpower the base click economy")
end

account.coolingLevel = 10
account.overclockLevel = 10
equal(economy.overclockMultiplier(account), 6, "cooled overclock cap at level ten")

account.fabricationLevel = 15
equal(economy.fabricationDiscount(account), 0.30, "fabrication discount cap")
if economy.coreCost(account, "script") < 17 then
    error("fabrication discount reduced core prices beyond the safe cap")
end

print("economy_balance_spec.lua: all tests passed")
