-- =============================================================================
--  bn_shop | server/bridge.lua
--  Brücke zu Framework, Inventar und Datenbank. Wird vor server/main.lua geladen.
--  Alle frameworkspezifischen Aufrufe laufen über das globale BN-Objekt.
-- =============================================================================

BN = {}

local FrameworkAliases = {
    ['esx'] = 'esx',
    ['es_extended'] = 'esx',
    ['qbcore'] = 'qbcore',
    ['qb-core'] = 'qbcore',
    ['qb'] = 'qbcore',
    ['qbx'] = 'qbx',
    ['qbx_core'] = 'qbx',
    ['oxcore'] = 'oxcore',
    ['ox_core'] = 'oxcore',
    ['ox'] = 'oxcore',
}

local InventoryAliases = {
    ['ox_inventory'] = 'ox_inventory',
    ['ox-inventory'] = 'ox_inventory',
    ['qs-inventory'] = 'qs-inventory',
    ['qs_inventory'] = 'qs-inventory',
    ['qb-inventory'] = 'qb-inventory',
    ['qb_inventory'] = 'qb-inventory',
    ['ps-inventory'] = 'ps-inventory',
    ['ps_inventory'] = 'ps-inventory',
    ['esx'] = 'esx',
}

local FrameworkResources = {
    esx = 'es_extended',
    qbx = 'qbx_core',
    qbcore = 'qb-core',
    oxcore = 'ox_core',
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
    if not ok then
        return nil
    end
    return result
end

local function isTruthy(value)
    return value ~= nil and value ~= false
end

-- ox_core liefert an manchen Stellen ein Promise statt eines direkten Werts.
local function resolvePromise(value)
    if type(value) == 'table' and value._state ~= nil and type(value.next) == 'function' then
        local ok, result = pcall(Citizen.Await, value)
        return ok and result or nil
    end
    return value
end

-- -----------------------------------------------------------------------------
-- Datenbank (oxmysql / mysql-async haben dieselben Sync-/Async-Funktionen)
-- -----------------------------------------------------------------------------
function BN.dbFetch(query, params)
    return MySQL.Sync.fetchAll(query, params or {}) or {}
end

function BN.dbRun(query, params)
    MySQL.Async.execute(query, params or {}, function() end)
end

function BN.dbInsert(query, params)
    return MySQL.Sync.insert(query, params or {})
end

-- -----------------------------------------------------------------------------
-- Framework-unabhängige Server-Callbacks
-- Alle Handler laufen in einem Coroutine-Thread, damit auch asynchrone
-- Framework-Exporte (z. B. ox_core-Konten) mit Citizen.Await funktionieren.
-- -----------------------------------------------------------------------------
local Callbacks = {}

function BN.RegisterCallback(name, handler)
    Callbacks[name] = handler
end

RegisterNetEvent('bn_shop:cb:request', function(requestId, name, ...)
    local src = source
    local args = { ... }
    local argCount = select('#', ...)
    local handler = Callbacks[name]
    if not handler then
        TriggerClientEvent('bn_shop:cb:response', src, requestId, nil)
        return
    end

    CreateThread(function()
        local ok, result = pcall(function()
            return handler(src, table.unpack(args, 1, argCount))
        end)
        if not ok then
            print(('^1[bn_shop] Fehler im Callback "%s": %s^7'):format(tostring(name), tostring(result)))
            result = nil
        end
        TriggerClientEvent('bn_shop:cb:response', src, requestId, result)
    end)
end)

-- -----------------------------------------------------------------------------
-- Normalisierte Spieler- und Admin-Hilfsfunktionen
-- -----------------------------------------------------------------------------
local function normalize(framework, raw, src, identifier, name, group, groups, charId)
    return {
        framework = framework,
        raw = raw,
        source = src or (raw and raw.source),
        identifier = identifier,
        name = (name and name ~= '') and name or identifier,
        group = group,
        groups = groups,
        charId = charId,
    }
end

function BN.IsAdmin(source, player)
    if not source or source <= 0 then
        return true
    end

    local admin = Config.Admin or {}
    if IsPlayerAceAllowed(source, admin.Ace or 'bn_shop.admin') then
        return true
    end
    if IsPlayerAceAllowed(source, 'command.' .. (admin.Command or 'bnshop_admin')) then
        return true
    end

    player = player or BN.GetPlayer(source)
    if not player then
        return false
    end

    for _, allowed in ipairs(admin.Groups or {}) do
        if player.group == allowed then
            return true
        end
        if type(player.groups) == 'table' then
            for groupName in pairs(player.groups) do
                if groupName == allowed then
                    return true
                end
            end
            for _, groupName in ipairs(player.groups) do
                if groupName == allowed then
                    return true
                end
            end
        end
    end

    return false
end
BN.isAdmin = BN.IsAdmin

function BN.Notify(target, message)
    local src = type(target) == 'number' and target or (target and target.source)
    if not src or src <= 0 then
        return
    end

    local fw = BN.Framework
    if fw == 'qbcore' then
        TriggerClientEvent('QBCore:Notify', src, message, 'primary')
    elseif fw == 'qbx' then
        local notified = false
        pcall(function()
            callExport('qbx_core', 'Notify', src, message, 'inform')
            notified = true
        end)
        if not notified then
            TriggerClientEvent('ox_lib:notify', src, { description = message })
        end
    elseif fw == 'oxcore' then
        TriggerClientEvent('ox_lib:notify', src, { description = message })
    else
        TriggerClientEvent('esx:showNotification', src, message)
    end
end

-- MwSt.-Anteil auf ein Staatskonto buchen (optional). Gibt true bei Erfolg zurück.
function BN.CreditStateAccount(amount)
    local society = (Config.Tax and Config.Tax.Society) or 'society_government'

    if BN.Framework == 'esx' then
        local credited = false
        TriggerEvent('esx_addonaccount:getSharedAccount', society, function(account)
            if account then
                account.addMoney(amount)
                credited = true
            end
        end)
        return credited
    elseif BN.Framework == 'oxcore' then
        local account = resolvePromise(safeCall(function()
            return callExport('ox_core', 'GetGroupAccount', society)
        end))
        if not account or type(account.addBalance) ~= 'function' then
            return false
        end
        local result = account.addBalance({ amount = amount, message = 'bn_shop: MwSt.' })
        return type(result) == 'table' and result.success ~= false
    end

    return false
end

-- -----------------------------------------------------------------------------
-- Framework: ESX Legacy
-- -----------------------------------------------------------------------------
local function setupESX()
    local ESX = callExport('es_extended', 'getSharedObject')
    if not ESX then
        print('^1[bn_shop] es_extended konnte nicht geladen werden.^7')
        return
    end

    local function wrap(xPlayer)
        if not xPlayer then
            return nil
        end
        local group = safeCall(function()
            return xPlayer.getGroup and xPlayer.getGroup() or xPlayer.group
        end)
        return normalize('esx', xPlayer, xPlayer.source, xPlayer.identifier,
            safeCall(function() return xPlayer.getName() end), group)
    end

    BN.GetPlayer = function(src)
        return wrap(safeCall(function() return ESX.GetPlayerFromId(src) end))
    end
    BN.GetPlayerByIdentifier = function(identifier)
        return wrap(safeCall(function() return ESX.GetPlayerFromIdentifier(identifier) end))
    end
    BN.LookupIdentifier = function(identifier)
        local rows = BN.dbFetch('SELECT firstname, lastname FROM users WHERE identifier = @identifier LIMIT 1', {
            ['@identifier'] = identifier,
        })
        if not rows[1] then
            return nil
        end
        local name = ((rows[1].firstname or '') .. ' ' .. (rows[1].lastname or '')):match('^%s*(.-)%s*$')
        return identifier, name ~= '' and name or identifier
    end

    BN.GetBank = function(player)
        local account = safeCall(function() return player.raw.getAccount('bank') end)
        return tonumber(account and account.money) or 0
    end
    BN.AddBank = function(player, amount, reason)
        player.raw.addAccountMoney('bank', amount, reason or 'bn_shop')
        return true
    end
    BN.RemoveBank = function(player, amount, reason)
        if BN.GetBank(player) < amount then
            return false
        end
        player.raw.removeAccountMoney('bank', amount, reason or 'bn_shop')
        return true
    end

    BN.FrameworkCash = {
        get = function(player)
            return tonumber(safeCall(function() return player.raw.getMoney() end)) or 0
        end,
        add = function(player, amount)
            player.raw.addMoney(amount)
            return true
        end,
        remove = function(player, amount)
            if BN.FrameworkCash.get(player) < amount then
                return false
            end
            player.raw.removeMoney(amount)
            return true
        end,
        canCarry = function()
            return true
        end,
    }

    BN.GetItemLabel = function(item)
        local items = safeCall(function() return ESX.GetItems() end)
        local def = type(items) == 'table' and items[item] or nil
        return def and def.label or nil
    end
end

-- -----------------------------------------------------------------------------
-- Framework: QBCore / QBX (gemeinsame Spielerdaten)
-- -----------------------------------------------------------------------------
local function qbName(data)
    local info = (type(data) == 'table' and data.charinfo) or {}
    if type(info) ~= 'table' then
        info = {}
    end
    local full = ((info.firstname or '') .. ' ' .. (info.lastname or '')):match('^%s*(.-)%s*$')
    if full ~= '' then
        return full
    end
    return data and data.name or nil
end

local function qbLookup(identifier)
    local rows = BN.dbFetch('SELECT * FROM players WHERE citizenid = @identifier LIMIT 1', {
        ['@identifier'] = identifier,
    })
    local row = rows[1]
    if not row then
        return nil
    end

    local name = row.name
    if not name or name == '' then
        local info = row.charinfo
        if type(info) == 'string' then
            local ok, decoded = pcall(json.decode, info)
            if ok then
                info = decoded
            end
        end
        if type(info) == 'table' then
            name = ((info.firstname or '') .. ' ' .. (info.lastname or '')):match('^%s*(.-)%s*$')
        end
    end
    if not name or name == '' then
        name = ((row.firstName or '') .. ' ' .. (row.lastName or '')):match('^%s*(.-)%s*$')
    end
    return identifier, (name and name ~= '' and name) or identifier
end

local function qbxMoney(raw, fn, ...)
    local target = (type(raw.Functions) == 'table' and type(raw.Functions[fn]) == 'function')
        and raw.Functions or raw
    if type(target[fn]) ~= 'function' then
        return nil
    end
    return target[fn](target, ...)
end

local function setupQBCore()
    local QBCore = callExport('qb-core', 'GetCoreObject')
    if not QBCore then
        print('^1[bn_shop] qb-core konnte nicht geladen werden.^7')
        return
    end

    local function wrap(player)
        if not player then
            return nil
        end
        local data = player.PlayerData or {}
        return normalize('qbcore', player, player.source or data.source, data.citizenid,
            qbName(data), data.permission)
    end

    BN.GetPlayer = function(src)
        return wrap(safeCall(function() return QBCore.Functions.GetPlayer(src) end))
    end
    BN.GetPlayerByIdentifier = function(identifier)
        return wrap(safeCall(function() return QBCore.Functions.GetPlayerByCitizenId(identifier) end))
    end
    BN.LookupIdentifier = qbLookup

    BN.GetBank = function(player)
        local money = (player.raw.PlayerData or {}).money or {}
        return tonumber(money.bank) or 0
    end
    BN.AddBank = function(player, amount, reason)
        return player.raw.Functions.AddMoney('bank', amount, reason or 'bn_shop') ~= false
    end
    BN.RemoveBank = function(player, amount, reason)
        if BN.GetBank(player) < amount then
            return false
        end
        return player.raw.Functions.RemoveMoney('bank', amount, reason or 'bn_shop') ~= false
    end

    BN.FrameworkCash = {
        get = function(player)
            local money = (player.raw.PlayerData or {}).money or {}
            return tonumber(money.cash) or 0
        end,
        add = function(player, amount)
            return player.raw.Functions.AddMoney('cash', amount, 'bn_shop') ~= false
        end,
        remove = function(player, amount)
            if BN.FrameworkCash.get(player) < amount then
                return false
            end
            return player.raw.Functions.RemoveMoney('cash', amount, 'bn_shop') ~= false
        end,
        canCarry = function()
            return true
        end,
    }

    BN.GetItemLabel = function(item)
        local items = QBCore.Shared and QBCore.Shared.Items
        local def = type(items) == 'table' and items[item] or nil
        return def and def.label or nil
    end
end

local function setupQBX()
    local function wrap(player)
        if not player then
            return nil
        end
        local data = player.PlayerData or {}
        local groups = safeCall(function() return player.getGroups() end)
        return normalize('qbx', player, player.source or data.source, data.citizenid,
            qbName(data), data.permission, groups)
    end

    BN.GetPlayer = function(src)
        return wrap(resolvePromise(safeCall(function() return callExport('qbx_core', 'GetPlayer', src) end)))
    end
    BN.GetPlayerByIdentifier = function(identifier)
        return wrap(resolvePromise(safeCall(function()
            return callExport('qbx_core', 'GetPlayerByCitizenId', identifier)
        end)))
    end
    BN.LookupIdentifier = qbLookup

    BN.GetBank = function(player)
        local balance = safeCall(function() return qbxMoney(player.raw, 'GetMoney', 'bank') end)
        if balance ~= nil then
            return tonumber(balance) or 0
        end
        local money = (player.raw.PlayerData or {}).money or {}
        return tonumber(money.bank) or 0
    end
    BN.AddBank = function(player, amount, reason)
        local result = safeCall(function()
            return qbxMoney(player.raw, 'AddMoney', 'bank', amount, reason or 'bn_shop')
        end)
        return result ~= false
    end
    BN.RemoveBank = function(player, amount, reason)
        if BN.GetBank(player) < amount then
            return false
        end
        local result = safeCall(function()
            return qbxMoney(player.raw, 'RemoveMoney', 'bank', amount, reason or 'bn_shop')
        end)
        return result ~= false
    end

    BN.FrameworkCash = {
        get = function(player)
            local balance = safeCall(function() return qbxMoney(player.raw, 'GetMoney', 'cash') end)
            if balance ~= nil then
                return tonumber(balance) or 0
            end
            local money = (player.raw.PlayerData or {}).money or {}
            return tonumber(money.cash) or 0
        end,
        add = function(player, amount)
            local result = safeCall(function()
                return qbxMoney(player.raw, 'AddMoney', 'cash', amount, 'bn_shop')
            end)
            return result ~= false
        end,
        remove = function(player, amount)
            if BN.FrameworkCash.get(player) < amount then
                return false
            end
            local result = safeCall(function()
                return qbxMoney(player.raw, 'RemoveMoney', 'cash', amount, 'bn_shop')
            end)
            return result ~= false
        end,
        canCarry = function()
            return true
        end,
    }
end

-- -----------------------------------------------------------------------------
-- Framework: ox_core
-- -----------------------------------------------------------------------------
local function oxName(raw)
    local first = safeCall(function() return raw.get('firstName') end)
    local last = safeCall(function() return raw.get('lastName') end)
    local full = ((first or '') .. ' ' .. (last or '')):match('^%s*(.-)%s*$')
    if full ~= '' then
        return full
    end

    local rows = BN.dbFetch('SELECT firstName, lastName FROM characters WHERE charId = @id LIMIT 1', {
        ['@id'] = raw.charId,
    })
    if rows[1] then
        full = ((rows[1].firstName or '') .. ' ' .. (rows[1].lastName or '')):match('^%s*(.-)%s*$')
        if full ~= '' then
            return full
        end
    end
    return 'char:' .. tostring(raw.charId)
end

local function oxAccount(player)
    local account = safeCall(function() return player.raw:getAccount() end)
    if not account then
        account = safeCall(function() return callExport('ox_core', 'GetCharacterAccount', player.charId) end)
    end
    return resolvePromise(account)
end

local function setupOXCore()
    local function wrap(player)
        if not player then
            return nil
        end
        local groups = safeCall(function() return player.getGroups() end)
        return normalize('oxcore', player, player.source, 'char:' .. tostring(player.charId),
            oxName(player), nil, groups, player.charId)
    end

    BN.GetPlayer = function(src)
        return wrap(resolvePromise(safeCall(function() return callExport('ox_core', 'GetPlayer', src) end)))
    end
    BN.GetPlayerByIdentifier = function(identifier)
        local charId = tostring(identifier):match('^char:(%d+)$') or tostring(identifier):match('^(%d+)$')
        if not charId then
            charId = safeCall(function() return callExport('ox_core', 'GetCharIdFromStateId', identifier) end)
        end
        if not charId then
            return nil
        end
        return wrap(resolvePromise(safeCall(function()
            return callExport('ox_core', 'GetPlayerFromCharId', tonumber(charId))
        end)))
    end
    BN.LookupIdentifier = function(identifier)
        local charId = tostring(identifier):match('^char:(%d+)$') or tostring(identifier):match('^(%d+)$')
        if not charId then
            charId = safeCall(function() return callExport('ox_core', 'GetCharIdFromStateId', identifier) end)
        end
        if not charId then
            return nil
        end
        local rows = BN.dbFetch('SELECT charId, firstName, lastName FROM characters WHERE charId = @id LIMIT 1', {
            ['@id'] = tonumber(charId),
        })
        if not rows[1] then
            return nil
        end
        local name = ((rows[1].firstName or '') .. ' ' .. (rows[1].lastName or '')):match('^%s*(.-)%s*$')
        local canonical = 'char:' .. tostring(rows[1].charId or charId)
        return canonical, name ~= '' and name or canonical
    end

    BN.GetBank = function(player)
        local account = oxAccount(player)
        if not account or type(account.get) ~= 'function' then
            return 0
        end
        return tonumber(safeCall(function() return account.get('balance') end)) or 0
    end
    BN.AddBank = function(player, amount, reason)
        local account = oxAccount(player)
        if not account or type(account.addBalance) ~= 'function' then
            return false
        end
        local result = resolvePromise(account.addBalance({ amount = amount, message = reason or 'bn_shop' }))
        return type(result) ~= 'table' or result.success ~= false
    end
    BN.RemoveBank = function(player, amount, reason)
        if BN.GetBank(player) < amount then
            return false
        end
        local account = oxAccount(player)
        if not account or type(account.removeBalance) ~= 'function' then
            return false
        end
        local result = resolvePromise(account.removeBalance({ amount = amount, message = reason or 'bn_shop' }))
        return type(result) ~= 'table' or result.success ~= false
    end

    -- ox_core hat ohne Inventar kein eigenes Bargeld: dann greift das Konto als Fallback.
    BN.FrameworkCash = {
        get = function(player)
            return BN.GetBank(player)
        end,
        add = function(player, amount)
            return BN.AddBank(player, amount, 'bn_shop: Bargeld')
        end,
        remove = function(player, amount)
            return BN.RemoveBank(player, amount, 'bn_shop: Bargeld')
        end,
        canCarry = function()
            return true
        end,
    }
end

-- -----------------------------------------------------------------------------
-- Inventare
-- -----------------------------------------------------------------------------
local function setupOxInventory()
    BN.GetItemDef = function(item)
        return safeCall(function() return callExport('ox_inventory', 'Items', item) end)
    end
    BN.GetItemLabel = function(item)
        local def = BN.GetItemDef(item)
        return def and def.label or nil
    end
    BN.CanCarryItem = function(src, item, count)
        return callExport('ox_inventory', 'CanCarryItem', src, item, count) == true
    end
    BN.AddItem = function(src, item, count)
        return isTruthy(callExport('ox_inventory', 'AddItem', src, item, count))
    end
    BN.RemoveItem = function(src, item, count)
        return isTruthy(callExport('ox_inventory', 'RemoveItem', src, item, count))
    end
    BN.ItemCash = {
        get = function(src)
            return tonumber(callExport('ox_inventory', 'GetItemCount', src, Config.CashItem)) or 0
        end,
        add = function(src, amount)
            return isTruthy(callExport('ox_inventory', 'AddItem', src, Config.CashItem, amount))
        end,
        remove = function(src, amount)
            return isTruthy(callExport('ox_inventory', 'RemoveItem', src, Config.CashItem, amount))
        end,
        canCarry = function(src, amount)
            return callExport('ox_inventory', 'CanCarryItem', src, Config.CashItem, amount) == true
        end,
    }
end

local function setupQsInventory()
    BN.GetItemDef = function(item)
        local list = safeCall(function() return callExport('qs-inventory', 'GetItemList') end)
        return type(list) == 'table' and list[item] or nil
    end
    BN.GetItemLabel = function(item)
        local def = BN.GetItemDef(item)
        if def and def.label then
            return def.label
        end
        return safeCall(function() return callExport('qs-inventory', 'GetItemLabel', item) end)
    end
    BN.CanCarryItem = function(src, item, count)
        return callExport('qs-inventory', 'CanCarryItem', src, item, count) == true
    end
    BN.AddItem = function(src, item, count)
        return isTruthy(callExport('qs-inventory', 'AddItem', src, item, count))
    end
    BN.RemoveItem = function(src, item, count)
        return isTruthy(callExport('qs-inventory', 'RemoveItem', src, item, count))
    end
    BN.ItemCash = {
        get = function(src)
            return tonumber(callExport('qs-inventory', 'GetItemTotalAmount', src, Config.CashItem))
                or tonumber(callExport('qs-inventory', 'GetItemCount', src, Config.CashItem))
                or 0
        end,
        add = function(src, amount)
            return isTruthy(callExport('qs-inventory', 'AddItem', src, Config.CashItem, amount))
        end,
        remove = function(src, amount)
            return isTruthy(callExport('qs-inventory', 'RemoveItem', src, Config.CashItem, amount))
        end,
        canCarry = function(src, amount)
            return callExport('qs-inventory', 'CanCarryItem', src, Config.CashItem, amount) == true
        end,
    }
end

local function setupQbInventory(name)
    BN.GetItemDef = function(item)
        if name == 'qb-inventory' then
            local QBCore = safeCall(function() return callExport('qb-core', 'GetCoreObject') end)
            local items = QBCore and QBCore.Shared and QBCore.Shared.Items
            local def = type(items) == 'table' and items[item] or nil
            if def then
                return def
            end
        end
        return nil
    end
    BN.GetItemLabel = function(item)
        local def = BN.GetItemDef(item)
        return def and def.label or nil
    end
    BN.CanCarryItem = function(src, item, count)
        local canAdd = callExport(name, 'CanAddItem', src, item, count)
        if canAdd ~= nil then
            return canAdd == true
        end
        -- Ältere qb-inventory/ps-inventory-Versionen nutzen (item, amount, source)
        local ok, legacy = pcall(function()
            return callExport(name, 'CanAddItem', item, count, src)
        end)
        if ok and legacy ~= nil then
            return legacy == true
        end
        return true
    end
    BN.AddItem = function(src, item, count)
        return isTruthy(callExport(name, 'AddItem', src, item, count, false, false, 'bn_shop'))
    end
    BN.RemoveItem = function(src, item, count)
        return isTruthy(callExport(name, 'RemoveItem', src, item, count, false, 'bn_shop'))
    end
end

local function setupEsxInventory()
    -- ESX Legacy bringt von Hause aus ein eigenes Inventar mit.
    local function esxItems()
        local ESX = safeCall(function() return callExport('es_extended', 'getSharedObject') end)
        return ESX and safeCall(function() return ESX.GetItems() end) or nil
    end

    BN.GetItemDef = function(item)
        local items = esxItems()
        return type(items) == 'table' and items[item] or nil
    end
    BN.GetItemLabel = function(item)
        local def = BN.GetItemDef(item)
        return def and def.label or nil
    end
    BN.CanCarryItem = function(src, item, count)
        local player = BN.GetPlayer(src)
        if not player then
            return false
        end
        if type(player.raw.canCarryItem) == 'function' then
            return safeCall(function() return player.raw:canCarryItem(item, count) end) ~= false
        end
        local def = BN.GetItemDef(item)
        if not def then
            return false
        end
        local current = safeCall(function() return player.raw:getInventoryItem(item) end) or { count = 0 }
        return (tonumber(current.count) or 0) + count <= (tonumber(def.limit) or math.huge)
    end
    BN.AddItem = function(src, item, count)
        local player = BN.GetPlayer(src)
        if not player or type(player.raw.addInventoryItem) ~= 'function' then
            return false
        end
        return isTruthy(safeCall(function() return player.raw:addInventoryItem(item, count) end))
    end
    BN.RemoveItem = function(src, item, count)
        local player = BN.GetPlayer(src)
        if not player or type(player.raw.removeInventoryItem) ~= 'function' then
            return false
        end
        local current = safeCall(function() return player.raw:getInventoryItem(item) end)
        if not current or (tonumber(current.count) or 0) < count then
            return false
        end
        return isTruthy(safeCall(function() return player.raw:removeInventoryItem(item, count) end))
    end
end

local function setupCash()
    local useItem = false
    if BN.Inventory == 'ox_inventory' then
        useItem = true
    elseif BN.Inventory == 'qs-inventory' and BN.GetItemDef(Config.CashItem) then
        useItem = true
    end

    if useItem and BN.ItemCash then
        BN.CashMode = 'item'
        BN.GetCash = function(src)
            return BN.ItemCash.get(src)
        end
        BN.CanCarryCash = function(src, amount)
            return BN.ItemCash.canCarry(src, amount)
        end
        BN.AddCash = function(src, amount)
            return BN.ItemCash.add(src, amount)
        end
        BN.RemoveCash = function(src, amount)
            return BN.ItemCash.remove(src, amount)
        end
    else
        BN.CashMode = 'framework'
        BN.GetCash = function(src, player)
            player = player or BN.GetPlayer(src)
            return player and BN.FrameworkCash and BN.FrameworkCash.get(player) or 0
        end
        BN.CanCarryCash = function(src, amount, player)
            player = player or BN.GetPlayer(src)
            if not player or not BN.FrameworkCash then
                return false
            end
            return BN.FrameworkCash.canCarry(player, amount) ~= false
        end
        BN.AddCash = function(src, amount, player)
            player = player or BN.GetPlayer(src)
            return player and BN.FrameworkCash and BN.FrameworkCash.add(player, amount) or false
        end
        BN.RemoveCash = function(src, amount, player)
            player = player or BN.GetPlayer(src)
            return player and BN.FrameworkCash and BN.FrameworkCash.remove(player, amount) or false
        end
    end
end

-- -----------------------------------------------------------------------------
-- Auswahl / Erkennung beim Start
-- -----------------------------------------------------------------------------
local function waitForResource(resource, timeout)
    local waited = 0
    while not isStarted(resource) and waited < timeout do
        Wait(100)
        waited = waited + 100
    end
    return isStarted(resource)
end

CreateThread(function()
    local framework = normalizeKey(Config.Framework, FrameworkAliases)
    local inventory = normalizeKey(Config.Inventory, InventoryAliases)
    local timeout = 30000

    if framework == 'auto' then
        local deadline = GetGameTimer() + timeout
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
    elseif not waitForResource(FrameworkResources[framework], timeout) then
        print(('^1[bn_shop] Config.Framework = "%s": %s ist nicht gestartet.^7')
            :format(framework, tostring(FrameworkResources[framework])))
    end

    if inventory == 'auto' then
        local deadline = GetGameTimer() + timeout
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
    elseif inventory ~= 'esx' and not waitForResource(InventoryResources[inventory], timeout) then
        print(('^1[bn_shop] Config.Inventory = "%s": %s ist nicht gestartet.^7')
            :format(inventory, tostring(InventoryResources[inventory])))
        inventory = 'none'
    end

    BN.Framework = framework
    BN.Inventory = inventory

    if framework == 'esx' then
        setupESX()
    elseif framework == 'qbcore' then
        setupQBCore()
    elseif framework == 'qbx' then
        setupQBX()
    elseif framework == 'oxcore' then
        setupOXCore()
    else
        print('^1[bn_shop] Kein unterstütztes Framework erkannt. Bitte Config.Framework prüfen.^7')
    end

    if inventory == 'ox_inventory' then
        setupOxInventory()
    elseif inventory == 'qs-inventory' then
        setupQsInventory()
    elseif inventory == 'qb-inventory' or inventory == 'ps-inventory' then
        setupQbInventory(inventory)
    elseif inventory == 'esx' then
        setupEsxInventory()
    elseif inventory == 'none' then
        BN.GetItemDef = function() return nil end
        BN.GetItemLabel = function() return nil end
        BN.CanCarryItem = function() return false end
        BN.AddItem = function() return false end
        BN.RemoveItem = function() return false end
        print('^3[bn_shop] Kein Inventar erkannt: Der Katalog bleibt leer. Bitte Config.Inventory prüfen.^7')
    end

    if not BN.GetPlayer then
        BN.GetPlayer = function() return nil end
    end
    if not BN.GetPlayerByIdentifier then
        BN.GetPlayerByIdentifier = function() return nil end
    end
    if not BN.LookupIdentifier then
        BN.LookupIdentifier = function() return nil end
    end
    if not BN.FrameworkCash then
        BN.FrameworkCash = {
            get = function() return 0 end,
            add = function() return false end,
            remove = function() return false end,
            canCarry = function() return false end,
        }
    end
    if not BN.GetItemDef then
        BN.GetItemDef = function() return nil end
    end

    setupCash()
    BN.Ready = true

    print(('^2[bn_shop] Framework: %s | Inventar: %s | Bargeld: %s^7')
        :format(framework, inventory, BN.CashMode))
end)
