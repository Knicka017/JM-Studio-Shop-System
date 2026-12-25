-- =============================================================================
--  bn_shop | server/main.lua
--  Player-Owned Shop-System für ESX, QBCore, QBX und ox_core
--
--  Aufbau:
--    * Alle gekauften Läden liegen im Arbeitsspeicher (Shops). Die Datenbank ist die
--      Persistenz. Geld- und Lagerwerte werden per Differenz (balance = balance + x)
--      geschrieben, damit die Reihenfolge der asynchronen Abfragen keine Rolle spielt.
--    * Jede Aktion läuft durch register(): Abstand, Rechte und Eingaben werden
--      serverseitig geprüft. Der Client entscheidet nichts.
--    * Lieferungen, Lager und Regale liegen in server/delivery.lua und nutzen die
--      Schnittstelle BN am Ende dieser Datei.
-- =============================================================================

local dbFetch, dbRun = BN.dbFetch, BN.dbRun
local isAdmin = BN.IsAdmin

local ShopCfg = {}        -- [id] = Eintrag aus Config.Shops
local Shops = {}          -- [id] = Zustand gekaufter Läden
local Catalog = {}        -- [item] = aufgelöster Katalogeintrag
local CatalogOrder = {}   -- Artikelreihenfolge laut Config
local Busy = {}           -- [source] = true, solange eine Aktion des Spielers läuft
local Ready = false
local CurrentMode = nil

for _, shop in ipairs(Config.Shops) do
    ShopCfg[shop.id] = shop
end

-- -----------------------------------------------------------------------------
-- Hilfsfunktionen
-- -----------------------------------------------------------------------------
local function debugPrint(...)
    if Config.Debug then
        print('^3[bn_shop]^7', ...)
    end
end

local function round2(value)
    return math.floor(value * 100 + 0.5) / 100
end

local function fail(message)
    return { ok = false, msg = message }
end

local function vatRate(item)
    if not Config.Tax.Enabled then
        return 0
    end
    local def = Catalog[item]
    return def and def.vat or 0
end

-- MwSt.-Anteil eines Bruttobetrags
local function splitVat(gross, rate)
    if rate <= 0 then
        return 0
    end
    return round2(gross - gross / (1 + rate / 100))
end

-- Preis in Läden ohne Inhaber: empfohlener Katalogpreis mal Faktor
local function npcPrice(def)
    local price = math.floor(def.suggested * (Config.NpcShop.PriceMultiplier or 1.0) + 0.5)
    return math.max(Config.Price.Min, price)
end

-- Lagereintrag eines Artikels. Läden ohne Inhaber haben unbegrenzten Bestand.
local function stockEntry(shop, item)
    if shop then
        return shop.stock[item]
    end

    local def = Catalog[item]
    if not def or not Config.NpcShop.Enabled then
        return nil
    end
    return { amount = math.huge, price = npcPrice(def) }
end

local function getCash(src, player)
    return BN.GetCash(src, player)
end

local function getBank(player)
    return BN.GetBank(player)
end

-- Aktueller Ladenname (vom Besitzer vergeben oder aus der Config)
local function shopLabel(shopId)
    local shop = Shops[shopId]
    if shop and shop.name and shop.name ~= '' then
        return shop.name
    end
    return ShopCfg[shopId].label
end

local function isNearPoint(src, point, radius)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then
        return false
    end
    return #(GetEntityCoords(ped) - point) <= radius
end

-- Nah genug an der Kasse, am Verwaltungspunkt, am Lager oder an einem Regal
local function isNearShop(src, cfg)
    local radius = Config.InteractDistance + 4.0

    if isNearPoint(src, cfg.coords, radius) then
        return true
    end

    if cfg.management and isNearPoint(src, cfg.management, radius) then
        return true
    end

    if Config.Delivery.Enabled and cfg.delivery then
        if isNearPoint(src, cfg.delivery.storage, radius) then
            return true
        end
        for _, point in ipairs(cfg.delivery.shelves) do
            if isNearPoint(src, point, radius) then
                return true
            end
        end
    end

    return false
end

local function getRole(xPlayer, shop)
    if not shop or not xPlayer then
        return nil
    end
    if shop.owner == xPlayer.identifier then
        return 'owner'
    end
    if shop.employees[xPlayer.identifier] then
        return 'employee'
    end
    return nil
end

local function can(role, permission)
    return role ~= nil and Config.Permissions[role] ~= nil and Config.Permissions[role][permission] == true
end

-- -----------------------------------------------------------------------------
-- Shop-Upgrades: Stufen liegen pro Laden im Speicher und in bn_shop_upgrades.
-- Die Basiswerte kommen weiterhin aus der config.lua; Upgrades addieren sich darauf.
-- -----------------------------------------------------------------------------
local UpgradeStats = {
    maxStock = function() return Config.Stock.MaxPerItem end,
    maxCrates = function() return Config.Delivery.MaxCratesPerOrder end,
    maxOpenOrders = function() return Config.Delivery.MaxOpenOrders end,
    maxEmployees = function() return Config.Staff.MaxEmployees end,
}

local function upgradeDef(key)
    if type(key) ~= 'string' then
        return nil
    end
    return Config.Upgrades and Config.Upgrades[key] or nil
end

local function upgradeLevel(shop, key)
    return shop and shop.upgrades and tonumber(shop.upgrades[key]) or 0
end

local function upgradePrice(def, level)
    return (tonumber(def.basePrice) or 0) + math.max(0, tonumber(level) or 0) * (tonumber(def.priceStep) or 0)
end

-- Aktueller Wert einer Grenze inklusive aller gekauften Upgrade-Stufen
local function shopStat(shop, stat)
    local base = UpgradeStats[stat] and UpgradeStats[stat]() or 0
    for key, def in pairs(Config.Upgrades or {}) do
        if def.stat == stat then
            base = base + upgradeLevel(shop, key) * (tonumber(def.amount) or 0)
        end
    end
    return base
end

local function upgradeList(shop)
    local list = {}

    for key, def in pairs(Config.Upgrades or {}) do
        local level = upgradeLevel(shop, key)
        local maxLevel = tonumber(def.maxLevel) or 0
        local amount = tonumber(def.amount) or 0
        local current = shopStat(shop, def.stat)
        local maxed = level >= maxLevel

        list[#list + 1] = {
            key = key,
            label = def.label or key,
            description = def.description or '',
            level = level,
            maxLevel = maxLevel,
            amount = amount,
            current = current,
            next = maxed and current or (current + amount),
            price = maxed and nil or upgradePrice(def, level),
            maxed = maxed,
            order = tonumber(def.order) or 0,
        }
    end

    table.sort(list, function(a, b)
        if a.order == b.order then
            return a.key < b.key
        end
        return a.order < b.order
    end)

    return list
end

local function ownedCount(identifier)
    local count = 0
    for _, shop in pairs(Shops) do
        if shop.owner == identifier then
            count = count + 1
        end
    end
    return count
end

local function employeeCount(shop)
    local count = 0
    for _ in pairs(shop.employees) do
        count = count + 1
    end
    return count
end

local function employeeList(shop)
    local list = {}
    for identifier, name in pairs(shop.employees) do
        list[#list + 1] = { identifier = identifier, name = name }
    end
    table.sort(list, function(a, b)
        return a.name:lower() < b.name:lower()
    end)
    return list
end

-- Ganze Euro > 0, optional mit Obergrenze
local function parseAmount(value, max)
    local number = tonumber(value)
    if not number or number ~= number or number < 1 then
        return nil
    end
    number = math.floor(number)
    if max and number > max then
        return nil
    end
    return number
end

-- Warenkorb aus dem Client prüfen und gleiche Artikel zusammenfassen
local function parseCart(raw)
    if type(raw) ~= 'table' then
        return nil
    end

    local lines, order = {}, {}
    for _, line in ipairs(raw) do
        if type(line) ~= 'table' or type(line.item) ~= 'string' then
            return nil
        end
        local qty = tonumber(line.qty)
        if not qty or qty ~= qty or qty < 1 or qty > 100000 then
            return nil
        end
        qty = math.floor(qty)
        if not lines[line.item] then
            lines[line.item] = 0
            order[#order + 1] = line.item
        end
        lines[line.item] = lines[line.item] + qty
    end

    if #order == 0 then
        return nil
    end
    return lines, order
end

-- Ladenname prüfen. Gibt den bereinigten Namen zurück oder nil.
local function validateName(raw)
    if type(raw) ~= 'string' then
        return nil
    end

    local name = raw:match('^%s*(.-)%s*$')
    name = name:gsub('%s+', ' ')

    local length = utf8.len(name)
    if not length or length < Config.Rename.MinLength or length > Config.Rename.MaxLength then
        return nil
    end

    -- ~ würde GTA-Textformatierung auslösen, ^ Farbcodes in der Konsole
    if name:find('[%c~<>"\\`%^]') then
        return nil
    end

    return name
end

-- MwSt.-Anteil auf ein Staatskonto buchen. Gibt true zurück, wenn es geklappt hat.
local function creditStateAccount(amount)
    return BN.CreditStateAccount(amount)
end

-- -----------------------------------------------------------------------------
-- Zustand an die Clients melden (Blips, Marker, Lagerpunkt für Personal)
-- -----------------------------------------------------------------------------
local function getStates()
    local states = {}
    for id in pairs(Shops) do
        states[id] = { name = shopLabel(id) }
    end
    return states
end

local function broadcastState(shopId)
    local state = Shops[shopId] and { name = shopLabel(shopId) } or nil
    TriggerClientEvent('bn_shop:setState', -1, shopId, state)
end

-- Läden, in denen die Person Besitzer oder Mitarbeiter ist
local function myShops(identifier)
    local list = {}
    for id, shop in pairs(Shops) do
        if shop.owner == identifier or shop.employees[identifier] then
            list[#list + 1] = id
        end
    end
    return list
end

local function pushRoles(identifier)
    local player = BN.GetPlayerByIdentifier(identifier)
    if player then
        TriggerClientEvent('bn_shop:setMyShops', player.source, myShops(identifier))
    end
end

local function removeShop(shopId)
    local shop = Shops[shopId]
    local affected = {}

    if shop then
        affected[#affected + 1] = shop.owner
        for identifier in pairs(shop.employees) do
            affected[#affected + 1] = identifier
        end
    end

    if BN and BN.onShopRemoved then
        BN.onShopRemoved(shopId)
    end

    Shops[shopId] = nil
    dbRun('DELETE FROM bn_shop_stock WHERE shop_id = @id', { ['@id'] = shopId })
    dbRun('DELETE FROM bn_shop_backroom WHERE shop_id = @id', { ['@id'] = shopId })
    dbRun('DELETE FROM bn_shop_orders WHERE shop_id = @id', { ['@id'] = shopId })
    dbRun('DELETE FROM bn_shop_employees WHERE shop_id = @id', { ['@id'] = shopId })
    dbRun('DELETE FROM bn_shop_upgrades WHERE shop_id = @id', { ['@id'] = shopId })
    dbRun('DELETE FROM bn_shops WHERE id = @id', { ['@id'] = shopId })

    broadcastState(shopId)
    for _, identifier in ipairs(affected) do
        pushRoles(identifier)
    end
end

-- -----------------------------------------------------------------------------
-- Daten für die NUI zusammenstellen
-- Kunden bekommen nur Sortiment und Preise. Kasse, Einkaufspreise, Lieferungen und
-- Personal werden ausschließlich an Besitzer und Mitarbeiter gesendet.
-- -----------------------------------------------------------------------------
local function buildPayload(src, shopId, params)
    local cfg = ShopCfg[shopId]
    local shop = Shops[shopId]
    local xPlayer = BN.GetPlayer(src)
    local role = getRole(xPlayer, shop)
    local bank = getBank(xPlayer)
    local cash = getCash(src, xPlayer)

    params = type(params) == 'table' and params or {}
    CurrentMode = params.mode

    local data = {
        inventory = BN.Inventory,
        shopId = shopId,
        label = shopLabel(shopId),
        kind = cfg.kind or 'Laden',
        owned = shop ~= nil,
        role = role or 'customer',
        wallet = { cash = cash, bank = bank },
        settings = {
            cashEnabled = Config.Payment.Cash,
            cardEnabled = Config.Payment.Card,
            cardMinimum = Config.Payment.CardMinimum,
            maxBuy = Config.MaxBuyPerItem,
            maxOrder = Config.Wholesale.MaxOrderPerItem,
            maxStock = shopStat(shop, 'maxStock'),
            maxEmployees = shopStat(shop, 'maxEmployees'),
            minPrice = Config.Price.Min,
        },
    }

    if not shop then
        local reason
        if ownedCount(xPlayer.identifier) >= Config.Ownership.MaxShopsPerPlayer then
            reason = L('limit_reached', Config.Ownership.MaxShopsPerPlayer)
        elseif bank < cfg.price then
            reason = L('not_enough_bank', FormatEuro(cfg.price - bank))
        end
        data.forSale = { price = cfg.price, canBuy = reason == nil, reason = reason }
        data.isShopMenu = (params and params.mode == 'shop')

        -- Ohne Inhaber verkauft der Laden den ganzen Katalog ohne Mengenlimit
        data.npc = Config.NpcShop.Enabled
        data.stock = {}
        if Config.NpcShop.Enabled then
            for _, item in ipairs(CatalogOrder) do
                local def = Catalog[item]
                data.stock[#data.stock + 1] = {
                    item = item,
                    label = def.label,
                    category = def.category,
                    icon = def.icon,
                    price = npcPrice(def),
                    amount = Config.MaxBuyPerItem,
                    unlimited = true,
                    vat = vatRate(item),
                }
            end
        end
        return data
    end

    data.ownerName = shop.ownerName
    data.stock = {}

    for _, item in ipairs(CatalogOrder) do
        local entry = shop.stock[item]
        if entry then
            local def = Catalog[item]
            local row = {
                item = item,
                label = def.label,
                category = def.category,
                icon = def.icon,
                price = entry.price,
                amount = entry.amount,
                vat = vatRate(item),
            }
            if role then
                row.wholesale = def.wholesale
                row.suggested = def.suggested
                row.maxPrice = math.floor(def.suggested * Config.Price.MaxMultiplier)
            end
            data.stock[#data.stock + 1] = row
        end
    end

    if role then
        data.perms = Config.Permissions[role]
        data.balance = shop.balance
        data.revenue = shop.revenue
        data.vatTotal = round2(shop.vat)
        data.employees = employeeList(shop)
        data.rename = { min = Config.Rename.MinLength, max = Config.Rename.MaxLength, fee = Config.Rename.Fee or 0 }
        data.upgrades = upgradeList(shop)
        data.isManagementMenu = (params and params.mode == 'management')
        data.isStorageMenu = (params and params.mode == 'storage')
        data.catalog = {}

        for _, item in ipairs(CatalogOrder) do
            local def = Catalog[item]
            local entry = shop.stock[item]
            data.catalog[#data.catalog + 1] = {
                item = item,
                label = def.label,
                category = def.category,
                icon = def.icon,
                wholesale = def.wholesale,
                suggested = def.suggested,
                vat = vatRate(item),
                inStock = entry and entry.amount or 0,
            }
        end

        if role == 'owner' then
            data.sellBack = math.floor(cfg.price * Config.Ownership.SellBackPercent / 100)
        end

        -- Lieferungen, Lager und Auftragsstatus aus server/delivery.lua
        if BN and BN.extendPayload then
            BN.extendPayload(data, src, shopId, shop, role)
        end
    end

    return data
end

-- -----------------------------------------------------------------------------
-- Admin-Menü: alle Läden mit Kennzahlen. Wird nur an isAdmin() ausgeliefert.
-- -----------------------------------------------------------------------------
local function adminShopList()
    local list = {}

    for id, cfg in pairs(ShopCfg) do
        local shop = Shops[id]
        list[#list + 1] = {
            id = id,
            label = shopLabel(id),
            kind = cfg.kind or 'Laden',
            price = cfg.price,
            owned = shop ~= nil,
            owner = shop and shop.owner or nil,
            ownerName = shop and shop.ownerName or nil,
            balance = shop and shop.balance or 0,
            revenue = shop and shop.revenue or 0,
            vat = shop and round2(shop.vat) or 0,
            employees = shop and employeeCount(shop) or 0,
        }
    end

    table.sort(list, function(a, b)
        return a.label:lower() < b.label:lower()
    end)
    return list
end

local function adminPayload(src, xPlayer)
    return {
        admin = true,
        inventory = BN.Inventory,
        shops = adminShopList(),
        wallet = { cash = getCash(src, xPlayer), bank = getBank(xPlayer) },
        renameMax = Config.Rename.MaxLength,
    }
end

-- -----------------------------------------------------------------------------
-- Callback-Rahmen: Sperre gegen Doppelklicks, Fehlerabfang, Grundprüfungen
-- -----------------------------------------------------------------------------
local function register(name, handler)
    BN.RegisterCallback(name, function(source, shopId, params)
        if not Ready then
            return fail(L('not_ready'))
        end
        if type(shopId) ~= 'string' or not ShopCfg[shopId] then
            return fail(L('shop_unknown'))
        end
        if Busy[source] then
            return fail(L('busy'))
        end
        local xPlayer = BN.GetPlayer(source)
        if not xPlayer then
            return fail(L('invalid_request'))
        end

        Busy[source] = true
        local ok, result = pcall(handler, source, xPlayer, shopId, type(params) == 'table' and params or {})
        Busy[source] = nil

        if not ok then
            print(('^1[bn_shop] Fehler in %s: %s^7'):format(name, tostring(result)))
            return fail(L('internal_error'))
        end
        return result
    end)
end

-- -----------------------------------------------------------------------------
-- Laden öffnen und kaufen
-- -----------------------------------------------------------------------------
BN.RegisterCallback('bn_shop:getStates', function()
    return getStates()
end)

BN.RegisterCallback('bn_shop:getMyShops', function(source)
    local player = BN.GetPlayer(source)
    return player and myShops(player.identifier) or {}
end)

register('bn_shop:open', function(src, xPlayer, shopId, params)
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    return { ok = true, data = buildPayload(src, shopId, params) }
end)

register('bn_shop:buyShop', function(src, xPlayer, shopId)
    local cfg = ShopCfg[shopId]

    if not isNearShop(src, cfg) then
        return fail(L('too_far'))
    end
    if Shops[shopId] then
        return fail(L('shop_already_owned'))
    end
    if ownedCount(xPlayer.identifier) >= Config.Ownership.MaxShopsPerPlayer then
        return fail(L('limit_reached', Config.Ownership.MaxShopsPerPlayer))
    end

    local bank = getBank(xPlayer)
    if bank < cfg.price then
        return fail(L('not_enough_bank', FormatEuro(cfg.price - bank)))
    end

    if not BN.RemoveBank(xPlayer, cfg.price, 'bn_shop: Ladenkauf ' .. shopId) then
        return fail(L('payment_failed'))
    end

    local name = xPlayer.name
    Shops[shopId] = {
        id = shopId,
        owner = xPlayer.identifier,
        ownerName = name,
        name = nil,
        balance = 0,
        revenue = 0,
        vat = 0,
        stock = {},
        backroom = {},
        employees = {},
    }

    dbRun('INSERT INTO bn_shops (id, owner, owner_name) VALUES (@id, @owner, @name)', {
        ['@id'] = shopId,
        ['@owner'] = xPlayer.identifier,
        ['@name'] = name,
    })

    broadcastState(shopId)
    pushRoles(xPlayer.identifier)
    debugPrint(('Laden %s gekauft von %s'):format(shopId, xPlayer.identifier))

    return {
        ok = true,
        msg = L('shop_bought', cfg.label, FormatEuro(cfg.price)),
        data = buildPayload(src, shopId),
    }
end)

register('bn_shop:sellShop', function(src, xPlayer, shopId)
    local cfg, shop = ShopCfg[shopId], Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, cfg) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'sell') then
        return fail(L('no_permission'))
    end

    -- Rückkaufwert plus Inhalt der Ladenkasse gehen aufs Bankkonto. Lagerware verfällt.
    local payout = math.floor(cfg.price * Config.Ownership.SellBackPercent / 100) + shop.balance
    removeShop(shopId)

    if payout > 0 then
        BN.AddBank(xPlayer, payout, 'bn_shop: Ladenverkauf ' .. shopId)
    end

    return { ok = true, close = true, msg = L('shop_sold', FormatEuro(payout)) }
end)

register('bn_shop:rename', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'rename') then
        return fail(L('no_permission'))
    end

    local name = validateName(params.name)
    if not name then
        return fail(L('invalid_name', Config.Rename.MinLength, Config.Rename.MaxLength))
    end
    if name == shopLabel(shopId) then
        return fail(L('name_unchanged'))
    end

    local fee = Config.Rename.Fee or 0
    if fee > 0 then
        if shop.balance < fee then
            return fail(L('till_low', FormatEuro(fee - shop.balance)))
        end
        shop.balance = shop.balance - fee
        dbRun('UPDATE bn_shops SET balance = balance - @fee WHERE id = @id', {
            ['@fee'] = fee,
            ['@id'] = shopId,
        })
    end

    shop.name = name
    dbRun('UPDATE bn_shops SET custom_name = @name WHERE id = @id', {
        ['@name'] = name,
        ['@id'] = shopId,
    })

    broadcastState(shopId)
    return { ok = true, msg = L('renamed', name), data = buildPayload(src, shopId) }
end)

-- -----------------------------------------------------------------------------
-- Kundeneinkauf (Läden mit Inhaber und Läden ohne Inhaber)
-- -----------------------------------------------------------------------------
register('bn_shop:purchase', function(src, xPlayer, shopId, params)
    local cfg, shop = ShopCfg[shopId], Shops[shopId]

    -- Ohne Inhaber ist der Einkauf nur erlaubt, wenn der Standardverkauf aktiv ist
    if not shop and not Config.NpcShop.Enabled then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, cfg) then
        return fail(L('too_far'))
    end

    local method = params.method
    if method == 'cash' then
        if not Config.Payment.Cash then
            return fail(L('payment_disabled'))
        end
    elseif method == 'card' then
        if not Config.Payment.Card then
            return fail(L('payment_disabled'))
        end
    else
        return fail(L('invalid_request'))
    end

    local lines, order = parseCart(params.cart)
    if not lines then
        return fail(L('cart_empty'))
    end

    -- 1) Positionen prüfen und Summen bilden
    local receiptLines, byRate = {}, {}
    local total, vatSum = 0, 0

    for _, item in ipairs(order) do
        local def, entry = Catalog[item], stockEntry(shop, item)
        if not def or not entry then
            return fail(L('item_unavailable', item))
        end

        local qty = lines[item]
        if qty > Config.MaxBuyPerItem then
            return fail(L('max_buy', Config.MaxBuyPerItem, def.label))
        end
        if entry.amount < qty then
            return fail(L('not_enough_stock', def.label, entry.amount))
        end

        local rate = vatRate(item)
        local gross = entry.price * qty
        local vat = splitVat(gross, rate)

        total = total + gross
        vatSum = round2(vatSum + vat)

        if rate > 0 then
            local bucket = byRate[rate] or { gross = 0, vat = 0 }
            bucket.gross = bucket.gross + gross
            bucket.vat = round2(bucket.vat + vat)
            byRate[rate] = bucket
        end

        receiptLines[#receiptLines + 1] = {
            item = item,
            label = def.label,
            qty = qty,
            price = entry.price,
            total = gross,
            vat = rate,
        }
    end

    -- 2) Zahlungsart und Guthaben prüfen
    if method == 'card' and Config.Payment.CardMinimum > 0 and total < Config.Payment.CardMinimum then
        return fail(L('card_minimum', FormatEuro(Config.Payment.CardMinimum)))
    end

    local funds = method == 'cash' and getCash(src, xPlayer) or getBank(xPlayer)
    if funds < total then
        return fail(L('not_enough_money', FormatEuro(total - funds)))
    end

    -- 3) Gewichts- und Platzprüfung über das konfigurierte Inventar
    for _, item in ipairs(order) do
        if not BN.CanCarryItem(src, item, lines[item]) then
            return fail(L('cannot_carry', Catalog[item].label))
        end
    end

    -- 4) Ware im Regal reservieren (verhindert Doppelkäufe zwischen den Schritten).
    --    Läden ohne Inhaber haben unbegrenzten Bestand, dort gibt es nichts zu reservieren.
    if shop then
        for _, item in ipairs(order) do
            shop.stock[item].amount = shop.stock[item].amount - lines[item]
        end
    end

    local function restoreStock()
        if not shop then
            return
        end
        for _, item in ipairs(order) do
            shop.stock[item].amount = shop.stock[item].amount + lines[item]
        end
    end

    -- 5) Bezahlen
    if method == 'cash' then
        if not BN.RemoveCash(src, total, xPlayer) then
            restoreStock()
            return fail(L('payment_failed'))
        end
    else
        if not BN.RemoveBank(xPlayer, total, 'bn_shop: Einkauf bei ' .. cfg.label) then
            restoreStock()
            return fail(L('payment_failed'))
        end
    end

    -- 6) Ware ins Inventar legen, bei Fehlern alles zurückrollen
    local given = {}
    local complete = true
    for _, item in ipairs(order) do
        if BN.AddItem(src, item, lines[item]) then
            given[#given + 1] = item
        else
            complete = false
            break
        end
    end

    if not complete then
        for _, item in ipairs(given) do
            BN.RemoveItem(src, item, lines[item])
        end
        if method == 'cash' then
            BN.AddCash(src, total, xPlayer)
        else
            BN.AddBank(xPlayer, total, 'bn_shop: Rückbuchung')
        end
        restoreStock()
        return fail(L('cannot_carry_all'))
    end

    -- 7) Geld verbuchen
    if shop then
        -- Laden mit Inhaber: Betrag in die Ladenkasse (optional ohne MwSt.-Anteil)
        local toTill = total
        if Config.Tax.Enabled and Config.Tax.RemitToState then
            local remit = math.floor(vatSum)
            if remit > 0 and creditStateAccount(remit) then
                toTill = total - remit
            end
        end

        shop.balance = shop.balance + toTill
        shop.revenue = shop.revenue + total
        shop.vat = round2(shop.vat + vatSum)

        dbRun('UPDATE bn_shops SET balance = balance + @balance, revenue_total = revenue_total + @revenue, vat_total = vat_total + @vat WHERE id = @id', {
            ['@balance'] = toTill,
            ['@revenue'] = total,
            ['@vat'] = vatSum,
            ['@id'] = shopId,
        })

        for _, item in ipairs(order) do
            dbRun('UPDATE bn_shop_stock SET amount = amount - @qty WHERE shop_id = @id AND item = @item', {
                ['@qty'] = lines[item],
                ['@id'] = shopId,
                ['@item'] = item,
            })
        end
    elseif Config.Tax.Enabled and Config.Tax.RemitToState and math.floor(vatSum) > 0 then
        -- Laden ohne Inhaber: das Geld verschwindet, nur die MwSt. geht optional an den Staat
        creditStateAccount(math.floor(vatSum))
    end

    -- 8) Kassenbon
    local rates = {}
    for rate, bucket in pairs(byRate) do
        rates[#rates + 1] = { rate = rate, net = round2(bucket.gross - bucket.vat), vat = bucket.vat }
    end
    table.sort(rates, function(a, b)
        return a.rate < b.rate
    end)

    local methodLabel = method == 'cash' and L('method_cash') or L('method_card')

    return {
        ok = true,
        msg = L('purchase_ok', FormatEuro(total), methodLabel),
        receipt = {
            shop = shopLabel(shopId),
            date = os.date('%d.%m.%Y %H:%M'),
            method = method,
            lines = receiptLines,
            rates = rates,
            net = round2(total - vatSum),
            vat = vatSum,
            total = total,
        },
        data = buildPayload(src, shopId),
    }
end)

-- -----------------------------------------------------------------------------
-- Kasse
-- -----------------------------------------------------------------------------
register('bn_shop:deposit', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'cash_deposit') then
        return fail(L('no_permission'))
    end

    local amount = parseAmount(params.amount, Config.Cash.MaxTransaction)
    if not amount then
        return fail(L('invalid_amount'))
    end
    if getCash(src, xPlayer) < amount then
        return fail(L('not_enough_cash'))
    end
    if not BN.RemoveCash(src, amount, xPlayer) then
        return fail(L('payment_failed'))
    end

    shop.balance = shop.balance + amount
    dbRun('UPDATE bn_shops SET balance = balance + @amount WHERE id = @id', {
        ['@amount'] = amount,
        ['@id'] = shopId,
    })

    return { ok = true, msg = L('deposit_ok', FormatEuro(amount)), data = buildPayload(src, shopId) }
end)

register('bn_shop:withdraw', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'cash_withdraw') then
        return fail(L('no_permission'))
    end

    local amount = parseAmount(params.amount, Config.Cash.MaxTransaction)
    if not amount then
        return fail(L('invalid_amount'))
    end
    if shop.balance < amount then
        return fail(L('till_low', FormatEuro(amount - shop.balance)))
    end
    if not BN.CanCarryCash(src, amount, xPlayer) then
        return fail(L('cannot_carry_cash'))
    end

    -- Betrag zuerst aus der Kasse nehmen, bei Fehlern zurückbuchen
    shop.balance = shop.balance - amount
    if not BN.AddCash(src, amount, xPlayer) then
        shop.balance = shop.balance + amount
        return fail(L('cannot_carry_cash'))
    end

    dbRun('UPDATE bn_shops SET balance = balance - @amount WHERE id = @id', {
        ['@amount'] = amount,
        ['@id'] = shopId,
    })

    return { ok = true, msg = L('withdraw_ok', FormatEuro(amount)), data = buildPayload(src, shopId) }
end)

-- -----------------------------------------------------------------------------
-- Preise
-- -----------------------------------------------------------------------------
register('bn_shop:setPrice', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'prices') then
        return fail(L('no_permission'))
    end

    local item = params.item
    local entry = type(item) == 'string' and shop.stock[item] or nil
    local def = type(item) == 'string' and Catalog[item] or nil
    if not entry or not def then
        return fail(L('item_unavailable', tostring(item)))
    end

    local maxPrice = math.floor(def.suggested * Config.Price.MaxMultiplier)
    local price = parseAmount(params.price)
    if not price or price < Config.Price.Min or price > maxPrice then
        return fail(L('price_range', FormatEuro(Config.Price.Min), FormatEuro(maxPrice)))
    end

    entry.price = price
    dbRun('UPDATE bn_shop_stock SET price = @price WHERE shop_id = @id AND item = @item', {
        ['@price'] = price,
        ['@id'] = shopId,
        ['@item'] = item,
    })

    return { ok = true, msg = L('price_set', def.label, FormatEuro(price)), data = buildPayload(src, shopId) }
end)

-- -----------------------------------------------------------------------------
-- Mitarbeiter
-- -----------------------------------------------------------------------------
register('bn_shop:hire', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'employees') then
        return fail(L('no_permission'))
    end

    local input = type(params.identifier) == 'string' and params.identifier:match('^%s*(.-)%s*$') or ''
    if input == '' or #input > 80 then
        return fail(L('invalid_identifier'))
    end

    local identifier, name, target

    local serverId = tonumber(input)
    if serverId then
        -- Reine Zahl = Server-ID eines Spielers, der gerade online ist
        target = BN.GetPlayer(math.floor(serverId))
        if not target then
            return fail(L('player_offline'))
        end
        identifier, name = target.identifier, target.name
    else
        identifier, name = BN.LookupIdentifier(input)
        if not identifier then
            return fail(L('identifier_unknown'))
        end
        target = BN.GetPlayerByIdentifier(identifier)
    end

    -- Der Datenbankzugriff kann kurz warten: Laden danach erneut prüfen
    if Shops[shopId] ~= shop then
        return fail(L('shop_not_owned'))
    end
    if identifier == shop.owner then
        return fail(L('is_owner'))
    end
    if shop.employees[identifier] then
        return fail(L('already_employee'))
    end
    local maxEmployees = shopStat(shop, 'maxEmployees')
    if employeeCount(shop) >= maxEmployees then
        return fail(L('staff_full', maxEmployees))
    end

    shop.employees[identifier] = name
    dbRun('INSERT INTO bn_shop_employees (shop_id, identifier, name) VALUES (@id, @identifier, @name)', {
        ['@id'] = shopId,
        ['@identifier'] = identifier,
        ['@name'] = name,
    })

    if target then
        BN.Notify(target, L('hired_notify', shopLabel(shopId)))
    end
    pushRoles(identifier)

    return { ok = true, msg = L('hired', name), data = buildPayload(src, shopId) }
end)

register('bn_shop:fire', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'employees') then
        return fail(L('no_permission'))
    end

    local identifier = params.identifier
    if type(identifier) ~= 'string' or not shop.employees[identifier] then
        return fail(L('not_employee'))
    end

    local name = shop.employees[identifier]
    shop.employees[identifier] = nil
    dbRun('DELETE FROM bn_shop_employees WHERE shop_id = @id AND identifier = @identifier', {
        ['@id'] = shopId,
        ['@identifier'] = identifier,
    })

    local target = BN.GetPlayerByIdentifier(identifier)
    if target then
        BN.Notify(target, L('fired_notify', shopLabel(shopId)))
    end
    pushRoles(identifier)

    return { ok = true, msg = L('fired', name), data = buildPayload(src, shopId) }
end)

-- -----------------------------------------------------------------------------
-- Shop-Upgrades kaufen (nur Besitzer mit Recht 'upgrades')
-- -----------------------------------------------------------------------------
register('bn_shop:buyUpgrade', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'upgrades') then
        return fail(L('no_permission'))
    end

    local key = params.key
    local def = upgradeDef(key)
    if not def then
        return fail(L('upgrade_unknown'))
    end

    local level = upgradeLevel(shop, key)
    local maxLevel = tonumber(def.maxLevel) or 0
    if level >= maxLevel then
        return fail(L('upgrade_maxed', def.label or key))
    end

    local price = upgradePrice(def, level)
    if shop.balance < price then
        return fail(L('till_low', FormatEuro(price - shop.balance)))
    end

    shop.upgrades = shop.upgrades or {}
    shop.upgrades[key] = level + 1
    shop.balance = shop.balance - price

    dbRun('UPDATE bn_shops SET balance = balance - @cost WHERE id = @id', {
        ['@cost'] = price,
        ['@id'] = shopId,
    })
    dbRun([[
        INSERT INTO bn_shop_upgrades (shop_id, upgrade_key, level) VALUES (@id, @key, @level)
        ON DUPLICATE KEY UPDATE level = @level
    ]], {
        ['@id'] = shopId,
        ['@key'] = key,
        ['@level'] = level + 1,
    })

    return {
        ok = true,
        msg = L('upgrade_bought', def.label or key, level + 1, maxLevel),
        data = buildPayload(src, shopId),
    }
end)

-- -----------------------------------------------------------------------------
-- Admin-Menü (nur für isAdmin()). Die normalen Laden-Callbacks bleiben getrennt.
-- -----------------------------------------------------------------------------
BN.RegisterCallback('bn_shop:admin:open', function(source)
    if not Ready then
        return fail(L('not_ready'))
    end

    local xPlayer = BN.GetPlayer(source)
    if not xPlayer then
        return fail(L('invalid_request'))
    end
    if not isAdmin(source, xPlayer) then
        return fail(L('no_permission'))
    end

    return { ok = true, data = adminPayload(source, xPlayer) }
end)

register('bn_shop:admin:free', function(src, xPlayer, shopId)
    if not isAdmin(src, xPlayer) then
        return fail(L('no_permission'))
    end

    local shop = Shops[shopId]
    if not shop then
        return fail(L('admin_not_owned'))
    end

    removeShop(shopId)
    return {
        ok = true,
        msg = L('admin_freed', shopLabel(shopId)),
        data = adminPayload(src, xPlayer),
    }
end)

register('bn_shop:admin:rename', function(src, xPlayer, shopId, params)
    if not isAdmin(src, xPlayer) then
        return fail(L('no_permission'))
    end

    local shop = Shops[shopId]
    if not shop then
        return fail(L('shop_not_owned'))
    end

    local name = validateName(params.name)
    if not name then
        return fail(L('invalid_name', Config.Rename.MinLength, Config.Rename.MaxLength))
    end

    shop.name = name
    dbRun('UPDATE bn_shops SET custom_name = @name WHERE id = @id', {
        ['@name'] = name,
        ['@id'] = shopId,
    })

    broadcastState(shopId)
    return {
        ok = true,
        msg = L('renamed', name),
        data = adminPayload(src, xPlayer),
    }
end)

-- -----------------------------------------------------------------------------
-- Admin-Befehl: Laden ohne Entschädigung freigeben
-- Berechtigung: Framework-Admin-Gruppe laut Config.Admin.Groups oder ACE-Permission
-- (z. B. add_ace group.admin bn_shop.admin allow).
-- -----------------------------------------------------------------------------
RegisterCommand('bnshop_free', function(source, args)
    local function reply(message)
        if source == 0 then
            print('[bn_shop] ' .. message)
        else
            BN.Notify(source, message)
        end
    end

    local xPlayer = source > 0 and BN.GetPlayer(source) or nil
    local allowed = source == 0
        or isAdmin(source, xPlayer)
        or IsPlayerAceAllowed(source, 'command.bnshop_free')
    if not allowed then
        return reply(L('no_permission'))
    end

    local shopId = args[1]
    if not shopId or not ShopCfg[shopId] then
        return reply(L('admin_usage'))
    end
    if not Shops[shopId] then
        return reply(L('admin_not_owned'))
    end

    removeShop(shopId)
    reply(L('admin_freed', shopId))
end, false)

AddEventHandler('playerDropped', function()
    Busy[source] = nil
end)

-- -----------------------------------------------------------------------------
-- Schnittstelle für server/delivery.lua
-- -----------------------------------------------------------------------------
BN.Shops = Shops
BN.ShopCfg = ShopCfg
BN.Catalog = Catalog
BN.CatalogOrder = CatalogOrder
BN.register = register
BN.fail = fail
BN.dbRun = dbRun
BN.dbFetch = dbFetch
BN.round2 = round2
BN.getRole = getRole
BN.can = can
BN.isAdmin = isAdmin
BN.isNearPoint = isNearPoint
BN.isNearShop = isNearShop
BN.shopLabel = shopLabel
BN.shopStat = shopStat
BN.buildPayload = buildPayload
BN.parseCart = parseCart
BN.debugPrint = debugPrint

-- Passiver NPC-Verkauf: prüft den Regalbestand, zieht die Ware ab und bucht
-- den Umsatz wie einen normalen Kundeneinkauf in die Ladenkasse.
function BN.completeNpcSale(shopId, order, lines)
    local shop = Shops[shopId]
    if not shop or type(order) ~= 'table' or type(lines) ~= 'table' then
        return nil
    end

    local total, vatSum = 0, 0
    for _, item in ipairs(order) do
        local qty = tonumber(lines[item]) or 0
        local def, entry = Catalog[item], shop.stock[item]

        if not def or not entry or qty <= 0 or entry.amount < qty or entry.price <= 0 then
            return nil
        end

        local gross = entry.price * qty
        total = total + gross
        vatSum = round2(vatSum + splitVat(gross, vatRate(item)))
    end

    if total <= 0 then
        return nil
    end

    for _, item in ipairs(order) do
        local qty = tonumber(lines[item]) or 0
        shop.stock[item].amount = shop.stock[item].amount - qty
        dbRun('UPDATE bn_shop_stock SET amount = amount - @qty WHERE shop_id = @id AND item = @item', {
            ['@qty'] = qty,
            ['@id'] = shopId,
            ['@item'] = item,
        })
    end

    local toTill = total
    if Config.Tax.Enabled and Config.Tax.RemitToState then
        local remit = math.floor(vatSum)
        if remit > 0 and creditStateAccount(remit) then
            toTill = total - remit
        end
    end

    shop.balance = shop.balance + toTill
    shop.revenue = shop.revenue + total
    shop.vat = round2(shop.vat + vatSum)

    dbRun('UPDATE bn_shops SET balance = balance + @balance, revenue_total = revenue_total + @revenue, vat_total = vat_total + @vat WHERE id = @id', {
        ['@balance'] = toTill,
        ['@revenue'] = total,
        ['@vat'] = vatSum,
        ['@id'] = shopId,
    })

    return { total = total, vat = vatSum, till = toTill }
end

-- -----------------------------------------------------------------------------
-- Start: Katalog gegen das konfigurierte Inventar prüfen, Läden aus der Datenbank laden
-- -----------------------------------------------------------------------------
local function buildCatalog()
    -- Die Tabellen werden an Ort und Stelle geleert, weil delivery.lua sie als Referenz hält
    for key in pairs(Catalog) do
        Catalog[key] = nil
    end
    for index = #CatalogOrder, 1, -1 do
        CatalogOrder[index] = nil
    end

    for _, entry in ipairs(Config.Catalog) do
        local itemDef = BN.GetItemDef(entry.item)
        if itemDef then
            Catalog[entry.item] = {
                item = entry.item,
                label = entry.label or itemDef.label or entry.item,
                category = entry.category or 'Sonstiges',
                wholesale = entry.wholesale,
                suggested = entry.suggested,
                vat = entry.vat or 0,
                icon = entry.icon or '🛍️',
            }
            CatalogOrder[#CatalogOrder + 1] = entry.item
        else
            print(('^3[bn_shop] Das Item "%s" existiert nicht im Inventar (%s) und wird übersprungen.^7')
                :format(entry.item, tostring(BN.Inventory)))
        end
    end
end

local function loadShops()
    for _, row in ipairs(dbFetch('SELECT id, owner, owner_name, custom_name, balance, revenue_total, vat_total FROM bn_shops')) do
        if ShopCfg[row.id] then
            Shops[row.id] = {
                id = row.id,
                owner = row.owner,
                ownerName = row.owner_name or '',
                name = row.custom_name,
                balance = tonumber(row.balance) or 0,
                revenue = tonumber(row.revenue_total) or 0,
                vat = tonumber(row.vat_total) or 0,
                stock = {},
                backroom = {},
                employees = {},
                upgrades = {},
            }
        else
            print(('^3[bn_shop] Laden "%s" steht in der Datenbank, aber nicht mehr in der config.lua. Er wird ignoriert.^7'):format(tostring(row.id)))
        end
    end

    for _, row in ipairs(dbFetch('SELECT shop_id, item, amount, price FROM bn_shop_stock')) do
        local shop = Shops[row.shop_id]
        if shop then
            shop.stock[row.item] = { amount = tonumber(row.amount) or 0, price = tonumber(row.price) or 0 }
        end
    end

    for _, row in ipairs(dbFetch('SELECT shop_id, identifier, name FROM bn_shop_employees')) do
        local shop = Shops[row.shop_id]
        if shop then
            shop.employees[row.identifier] = row.name or row.identifier
        end
    end

    for _, row in ipairs(dbFetch('SELECT shop_id, upgrade_key, level FROM bn_shop_upgrades')) do
        local shop = Shops[row.shop_id]
        if shop then
            shop.upgrades[row.upgrade_key] = tonumber(row.level) or 0
        end
    end
end

-- Legt fehlende Tabellen an und ergänzt neue Spalten, damit Updates ohne Handarbeit laufen
local function ensureSchema()
    local options = 'ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci'

    local statements = {
        [[CREATE TABLE IF NOT EXISTS `bn_shops` (
            `id` VARCHAR(64) NOT NULL,
            `owner` VARCHAR(80) NOT NULL,
            `owner_name` VARCHAR(100) NOT NULL DEFAULT '',
            `custom_name` VARCHAR(80) NULL DEFAULT NULL,
            `balance` BIGINT NOT NULL DEFAULT 0,
            `revenue_total` BIGINT NOT NULL DEFAULT 0,
            `vat_total` DECIMAL(14,2) NOT NULL DEFAULT 0.00,
            `purchased_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (`id`),
            KEY `idx_bn_shops_owner` (`owner`)
        ) ]] .. options,

        [[CREATE TABLE IF NOT EXISTS `bn_shop_stock` (
            `shop_id` VARCHAR(64) NOT NULL,
            `item` VARCHAR(64) NOT NULL,
            `amount` INT NOT NULL DEFAULT 0,
            `price` INT NOT NULL DEFAULT 1,
            PRIMARY KEY (`shop_id`, `item`),
            CONSTRAINT `fk_bn_shop_stock_shop` FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`) ON DELETE CASCADE ON UPDATE CASCADE
        ) ]] .. options,

        [[CREATE TABLE IF NOT EXISTS `bn_shop_backroom` (
            `shop_id` VARCHAR(64) NOT NULL,
            `item` VARCHAR(64) NOT NULL,
            `amount` INT NOT NULL DEFAULT 0,
            PRIMARY KEY (`shop_id`, `item`),
            CONSTRAINT `fk_bn_shop_backroom_shop` FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`) ON DELETE CASCADE ON UPDATE CASCADE
        ) ]] .. options,

        [[CREATE TABLE IF NOT EXISTS `bn_shop_orders` (
            `id` INT NOT NULL AUTO_INCREMENT,
            `shop_id` VARCHAR(64) NOT NULL,
            `crates` LONGTEXT NOT NULL,
            `units` INT NOT NULL DEFAULT 0,
            `cost` INT NOT NULL DEFAULT 0,
            `created_by` VARCHAR(100) NOT NULL DEFAULT '',
            `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (`id`),
            KEY `idx_bn_shop_orders_shop` (`shop_id`),
            CONSTRAINT `fk_bn_shop_orders_shop` FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`) ON DELETE CASCADE ON UPDATE CASCADE
        ) ]] .. options,

        [[CREATE TABLE IF NOT EXISTS `bn_shop_employees` (
            `shop_id` VARCHAR(64) NOT NULL,
            `identifier` VARCHAR(80) NOT NULL,
            `name` VARCHAR(100) NOT NULL DEFAULT '',
            `hired_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (`shop_id`, `identifier`),
            KEY `idx_bn_shop_employees_identifier` (`identifier`),
            CONSTRAINT `fk_bn_shop_employees_shop` FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`) ON DELETE CASCADE ON UPDATE CASCADE
        ) ]] .. options,

        [[CREATE TABLE IF NOT EXISTS `bn_shop_upgrades` (
            `shop_id` VARCHAR(64) NOT NULL,
            `upgrade_key` VARCHAR(32) NOT NULL,
            `level` INT NOT NULL DEFAULT 0,
            PRIMARY KEY (`shop_id`, `upgrade_key`),
            CONSTRAINT `fk_bn_shop_upgrades_shop` FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`) ON DELETE CASCADE ON UPDATE CASCADE
        ) ]] .. options,
    }

    for _, statement in ipairs(statements) do
        MySQL.Sync.execute(statement, {})
    end

    -- Update von Version 1: Spalte für den Ladennamen nachrüsten
    local hasColumn = MySQL.Sync.fetchScalar(
        "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'bn_shops' AND COLUMN_NAME = 'custom_name'",
        {}
    )
    if (tonumber(hasColumn) or 0) == 0 then
        MySQL.Sync.execute('ALTER TABLE `bn_shops` ADD COLUMN `custom_name` VARCHAR(80) NULL DEFAULT NULL AFTER `owner_name`', {})
        print('^2[bn_shop] Spalte custom_name in bn_shops ergänzt.^7')
    end
end

local DatabaseReady = false
MySQL.ready(function()
    DatabaseReady = true
end)

CreateThread(function()
    while not DatabaseReady do
        Wait(100)
    end
    while not BN.Ready do
        Wait(100)
    end
    Wait(250)

    if Config.AutoMigrate then
        local ok, err = pcall(ensureSchema)
        if not ok then
            print(('^1[bn_shop] Die Datenbank konnte nicht vorbereitet werden: %s^7'):format(tostring(err)))
            print('^1[bn_shop] Importiere sql.sql von Hand oder gib dem Datenbankbenutzer CREATE- und ALTER-Rechte.^7')
        end
    end

    buildCatalog()
    loadShops()

    if BN.onLoad then
        BN.onLoad()
    end

    Ready = true

    local owned = 0
    for _ in pairs(Shops) do
        owned = owned + 1
    end
    print(('^2[bn_shop] Bereit: %d Läden in der config, %d davon in Besitz, %d Artikel im Katalog.^7'):format(#Config.Shops, owned, #CatalogOrder))

    TriggerClientEvent('bn_shop:setStates', -1, getStates())
end)
