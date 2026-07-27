local display = {}

local SIDE_ORDER = {
    top = 1,
    bottom = 2,
    left = 3,
    right = 4,
    front = 5,
    back = 6,
}

local ROLE_MINIMUMS = {
    main = { 40, 16 },
    mirror = { 40, 16 },
    cores = { 42, 16 },
    leaderboard = { 32, 12 },
    public = { 32, 12 },
    stats = { 34, 14 },
    status = { 36, 14 },
    host = { 46, 18 },
}

local function contains(values, expected)
    for _, value in ipairs(values or {}) do
        if value == expected then
            return true
        end
    end
    return false
end

function display.isDirect(name)
    return SIDE_ORDER[tostring(name or "")] ~= nil
end

function display.sortMonitorNames(names)
    local sorted = {}
    for _, name in ipairs(names or {}) do
        sorted[#sorted + 1] = tostring(name)
    end
    table.sort(sorted, function(left, right)
        local leftSide = SIDE_ORDER[left]
        local rightSide = SIDE_ORDER[right]
        if leftSide and rightSide then
            return leftSide < rightSide
        elseif leftSide then
            return true
        elseif rightSide then
            return false
        end
        return left < right
    end)
    return sorted
end

function display.monitorLabel(name)
    if display.isDirect(name) then
        return tostring(name) .. " (DIRECT)"
    end
    return tostring(name) .. " (WIRED NETWORK)"
end

function display.choosePrimary(names, preferred)
    local sorted = display.sortMonitorNames(names)
    if #sorted == 0 then
        return nil
    elseif #sorted == 1 then
        return sorted[1]
    end

    if preferred and contains(sorted, preferred) then
        return preferred
    end
    for _, name in ipairs(sorted) do
        if display.isDirect(name) then
            return name
        end
    end
    return sorted[1]
end

function display.resolveAssignments(config, names, primaryRole, defaultExtraRole)
    config = type(config) == "table" and config or {}
    local configured = type(config.monitors) == "table" and config.monitors or {}
    local sorted = display.sortMonitorNames(names)
    local preferred = config.primaryMonitor

    if not preferred or not contains(sorted, preferred) then
        for _, name in ipairs(sorted) do
            if configured[name] == primaryRole then
                preferred = name
                break
            end
        end
    end

    local primary = display.choosePrimary(sorted, preferred)
    local assignments = {}
    for _, name in ipairs(sorted) do
        local role = configured[name]
        if name == primary then
            role = primaryRole
        elseif role == nil or role == primaryRole then
            role = defaultExtraRole
        end
        assignments[name] = role
    end
    return assignments, primary, sorted
end

function display.minimumForRole(role)
    local minimum = ROLE_MINIMUMS[role] or ROLE_MINIMUMS.main
    return minimum[1], minimum[2]
end

function display.normalizeScale(value)
    if value == nil or tostring(value):lower() == "auto" then
        return "auto"
    end
    local numeric = tonumber(value)
    if not numeric then
        return "auto"
    end
    numeric = math.floor((numeric * 2) + 0.5) / 2
    return math.max(0.5, math.min(5, numeric))
end

function display.chooseAutoScale(baseWidth, baseHeight, role)
    baseWidth = math.max(1, tonumber(baseWidth) or 1)
    baseHeight = math.max(1, tonumber(baseHeight) or 1)
    local minimumWidth, minimumHeight = display.minimumForRole(role)
    local widthLimit = (baseWidth * 0.5) / minimumWidth
    local heightLimit = (baseHeight * 0.5) / minimumHeight
    local limit = math.min(5, widthLimit, heightLimit)
    local scale = math.floor((limit * 2) + 0.00001) / 2
    return math.max(0.5, math.min(5, scale))
end

function display.applyMonitorScale(monitor, setting, role)
    if type(monitor) ~= "table"
        or type(monitor.getSize) ~= "function"
        or type(monitor.setTextScale) ~= "function" then
        return nil, nil, nil, "Invalid monitor"
    end

    setting = display.normalizeScale(setting)
    local desired = setting
    local current
    if type(monitor.getTextScale) == "function" then
        local gotScale, value = pcall(monitor.getTextScale)
        if gotScale then
            current = tonumber(value)
        end
    end

    if setting == "auto" then
        if current ~= 0.5 then
            local reset, resetError = pcall(monitor.setTextScale, 0.5)
            if not reset then
                return nil, nil, nil, tostring(resetError)
            end
        end
        local gotBase, baseWidth, baseHeight = pcall(monitor.getSize)
        if not gotBase then
            return nil, nil, nil, tostring(baseWidth)
        end
        desired = display.chooseAutoScale(baseWidth, baseHeight, role)
        current = 0.5
    end

    if current ~= desired then
        local resized, resizeError = pcall(monitor.setTextScale, desired)
        if not resized then
            return nil, nil, nil, tostring(resizeError)
        end
    end

    local gotSize, width, height = pcall(monitor.getSize)
    if not gotSize then
        return nil, nil, nil, tostring(width)
    end

    if setting == "auto" then
        local minimumWidth, minimumHeight = display.minimumForRole(role)
        while desired > 0.5 and (width < minimumWidth or height < minimumHeight) do
            desired = desired - 0.5
            local resized, resizeError = pcall(monitor.setTextScale, desired)
            if not resized then
                return nil, nil, nil, tostring(resizeError)
            end
            width, height = monitor.getSize()
        end
    end

    return desired, width, height
end

function display.affordability(balance, cost, unlocked, online)
    if not online then
        return "offline", 0
    elseif unlocked == false then
        return "locked", 0
    end
    balance = math.max(0, tonumber(balance) or 0)
    cost = math.max(0, tonumber(cost) or 0)
    if balance >= cost then
        return "affordable", 0
    end
    return "short", cost - balance
end

function display.coreQuote(core, buyAmount, balance, online)
    core = type(core) == "table" and core or {}
    local quantity = 1
    local cost = tonumber(core.cost) or 0
    if buyAmount == 10 then
        quantity = tonumber(core.cost10Amount) or 10
        cost = tonumber(core.cost10) or (cost * 10)
    elseif buyAmount == "max" then
        quantity = tonumber(core.maxAmount) or 0
        if quantity > 0 then
            cost = tonumber(core.maxCost) or cost
        end
    end

    local state, short = display.affordability(balance, cost, core.unlocked == true, online)
    if buyAmount == "max" and quantity < 1 and state == "affordable" then
        state = "short"
        short = math.max(0, cost - (tonumber(balance) or 0))
    end
    return {
        quantity = quantity,
        cost = cost,
        state = state,
        short = short,
    }
end

return display
