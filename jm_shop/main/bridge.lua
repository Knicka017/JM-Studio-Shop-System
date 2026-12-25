-- =============================================================================
--  bn_shop | main/bridge.lua
--  Client-Brücke für Framework, Benachrichtigungen und Server-Callbacks.
--  Wird vor main/main.lua und main/delivery.lua geladen.
-- =============================================================================

BNClient = {}

local FrameworkAliases = {
    ['esx'] = 'esx', ['es_extended'] = 'esx',
    ['qbcore'] = 'qbcore', ['qb-core'] = 'qbcore', ['qb'] = 'qbcore',
    ['qbx'] = 'qbx', ['qbx_core'] = 'qbx',
    ['oxcore'] = 'oxcore', ['ox_core'] = 'oxcore', ['ox'] = 'oxcore',
}

local InventoryAliases = {
    ['ox_inventory'] = 'ox_inventory', ['ox-inventory'] = 'ox_inventory',
    ['qs-inventory'] = 'qs-inventory', ['qs_inventory'] = 'qs-inventory',
    ['qb-inventory'] = 'qb-inventory', ['qb_inventory'] = 'qb-inventory',
    ['ps-inventory'] = 'ps-inventory', ['ps_inventory'] = 'ps-inventory',
    ['esx'] = 'esx',
}

local FrameworkResources = {
    esx = 'es_extended', qbx = 'qbx_core', qbcore = 'qb-core', oxcore = 'ox_core',
}
local InventoryResources = {
    ox_inventory = 'ox_inventory',
    ['qs-inventory'] = 'qs-inventory',
    ['qb-inventory'] = 'qb-inventory',
    ['ps-inventory'] = 'ps-inventory',
}
local AutoFrameworks = { 'esx', 'qbx', 'qbcore', 'oxcore' }
local AutoInventories = { 'ox_inventory', 'qs-inventory', 'qb-inventory', 'ps-inventory' }

local function normalizeKey(value, aliases)
    local key = tostring(value or 'auto'):lower():gsub('%s+', '')
    return aliases[key] or 'auto'
end

local function isStarted(resource)
    return type(resource) == 'string' and GetResourceState(resource) == 'started'
end

local function callExport(resource, fn, ...)
    local exp = exports[resource]
    if not exp or type(exp[fn]) ~= 'function' then
        return nil
    end
    return exp[fn](exp, ...)
end

local function safeCall(fn, ...)
    if type(fn) ~= 'function' then
        return nil
    end
    local ok, result = pcall(fn, ...)
    return ok and result or nil
end

-- -----------------------------------------------------------------------------
-- Server-Callbacks (ersetzt ESX.TriggerServerCallback)
-- -----------------------------------------------------------------------------
local Responses = {}
local RequestId = 0

RegisterNetEvent('bn_shop:cb:response', function(requestId, result)
    local cb = Responses[requestId]
    if cb then
        Responses[requestId] = nil
        cb(result)
    end
end)

function BNClient.TriggerServerCallback(name, cb, ...)
    RequestId = RequestId + 1
    local id = RequestId
    local handler = type(cb) == 'function' and cb or function() end
    Responses[id] = handler

    TriggerServerEvent('bn_shop:cb:request', id, name, ...)

    SetTimeout(15000, function()
        if Responses[id] then
            Responses[id] = nil
            handler(nil)
        end
    end)
end

-- -----------------------------------------------------------------------------
-- Benachrichtigungen und Spielerstatus
-- -----------------------------------------------------------------------------
function BNClient.Notify(message)
    local fw = BNClient.Framework
    if fw == 'esx' then
        TriggerEvent('esx:showNotification', message)
    elseif fw == 'qbcore' then
        TriggerEvent('QBCore:Notify', message, 'primary')
    elseif fw == 'qbx' then
        local sent = false
        pcall(function()
            exports.qbx_core:Notify(message, 'inform')
            sent = true
        end)
        if not sent then
            TriggerEvent('ox_lib:notify', { description = message })
        end
    elseif fw == 'oxcore' then
        TriggerEvent('ox_lib:notify', { description = message })
    elseif isStarted('ox_lib') then
        TriggerEvent('ox_lib:notify', { description = message })
    elseif isStarted('es_extended') then
        TriggerEvent('esx:showNotification', message)
    elseif isStarted('qb-core') then
        TriggerEvent('QBCore:Notify', message, 'primary')
    end
end

local Loaded = false

local function probeLoaded()
    local fw = BNClient.Framework
    if fw == 'esx' then
        local ESX = safeCall(function() return callExport('es_extended', 'getSharedObject') end)
        return ESX and safeCall(function() return ESX.IsPlayerLoaded() end) == true
    elseif fw == 'qbcore' or fw == 'qbx' then
        return LocalPlayer.state.isLoggedIn == true
    elseif fw == 'oxcore' then
        return safeCall(function() return callExport('ox_core', 'GetPlayer') end) ~= nil
    end
    return false
end

function BNClient.IsPlayerLoaded()
    return Loaded or probeLoaded()
end

function BNClient.GetFramework()
    return BNClient.Framework
end

function BNClient.GetInventory()
    return BNClient.Inventory
end

local function onLoaded()
    if not Loaded then
        Loaded = true
        TriggerEvent('bn_shop:playerLoaded')
    end
end

local function onLogout()
    if Loaded then
        Loaded = false
        TriggerEvent('bn_shop:playerLogout')
    end
end

RegisterNetEvent('esx:playerLoaded', onLoaded)
RegisterNetEvent('esx:onPlayerLogout', onLogout)
RegisterNetEvent('QBCore:Client:OnPlayerLoaded', onLoaded)
RegisterNetEvent('QBCore:Client:OnPlayerUnload', onLogout)
RegisterNetEvent('qbx:playerLoaded', onLoaded)
RegisterNetEvent('qbx:playerLogout', onLogout)
RegisterNetEvent('ox:playerLoaded', onLoaded)
RegisterNetEvent('ox:playerLogout', onLogout)

-- -----------------------------------------------------------------------------
-- Erkennung beim Start (mit kurzer Wartezeit bei später gestarteten Ressourcen)
-- -----------------------------------------------------------------------------
CreateThread(function()
    local framework = normalizeKey(Config.Framework, FrameworkAliases)
    local inventory = normalizeKey(Config.Inventory, InventoryAliases)
    local deadline = GetGameTimer() + 15000

    if framework == 'auto' then
        while framework == 'auto' and GetGameTimer() < deadline do
            for _, key in ipairs(AutoFrameworks) do
                if isStarted(FrameworkResources[key]) then
                    framework = key
                    break
                end
            end
            if framework == 'auto' then
                Wait(100)
            end
        end
    end

    if inventory == 'auto' then
        while inventory == 'auto' and GetGameTimer() < deadline do
            for _, key in ipairs(AutoInventories) do
                if isStarted(InventoryResources[key]) then
                    inventory = key
                    break
                end
            end
            if inventory == 'auto' then
                Wait(100)
            end
        end
        if inventory == 'auto' then
            inventory = (framework == 'esx') and 'esx' or 'none'
        end
    end

    BNClient.Framework = framework
    BNClient.Inventory = inventory
    BNClient.Ready = true

    if probeLoaded() then
        onLoaded()
    end
end)
