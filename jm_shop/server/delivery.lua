-- =============================================================================
--  bn_shop | server/delivery.lua
--  Großhandelsbestellungen, Lieferjob (Transporter, Kisten), Lager und Regale.
--
--  Ablauf:
--    1. Bestellung bezahlen      -> Auftrag mit Kisten liegt in bn_shop_orders
--    2. Lieferung starten        -> Transporter, Kisten am Depot verladen
--    3. Zum Laden fahren         -> Kisten aus dem Transporter ins Lager tragen
--    4. Lager öffnen             -> Kiste holen, zu einem Regal tragen, einräumen
--
--  Kisten zählen erst, wenn sie im Lager (oder im Regal) abgestellt wurden. Bricht
--  ein Job ab, bleibt der Auftrag mit den offenen Kisten bestehen.
-- =============================================================================

local Shops, ShopCfg, Catalog, CatalogOrder = BN.Shops, BN.ShopCfg, BN.Catalog, BN.CatalogOrder
local register, fail, dbRun, dbFetch = BN.register, BN.fail, BN.dbRun, BN.dbFetch
local getRole, can, isNearPoint, isNearShop = BN.getRole, BN.can, BN.isNearPoint, BN.isNearShop
local shopLabel, buildPayload, parseCart = BN.shopLabel, BN.buildPayload, BN.parseCart

local Orders = {}      -- [id] = { id, shopId, crates = { { item, qty, done } }, units, cost, createdBy, activeBy }
local Jobs = {}        -- [source] = laufender Lieferjob
local Shelving = {}    -- [source] = { shopId, item, qty }: Kiste aus dem Lager in der Hand

-- -----------------------------------------------------------------------------
-- Hilfsfunktionen
-- -----------------------------------------------------------------------------
local function notify(src, message)
    BN.Notify(src, message)
end

-- Abstand nur in der Ebene: Die Höhe der Depotposition wird im Spiel an den Boden angepasst
local function isNear2D(src, point, radius)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then
        return false
    end
    local coords = GetEntityCoords(ped)
    return #(vector2(coords.x, coords.y) - vector2(point.x, point.y)) <= radius
end

local function crateInfo(crate)
    local def = Catalog[crate.item]
    return {
        item = crate.item,
        label = def and def.label or crate.item,
        icon = def and def.icon or nil,
        qty = crate.qty,
    }
end

local function openCrates(order)
    local list = {}
    for _, crate in ipairs(order.crates) do
        if not crate.done then
            list[#list + 1] = crate
        end
    end
    return list
end

local function openUnits(order)
    local units = 0
    for _, crate in ipairs(order.crates) do
        if not crate.done then
            units = units + crate.qty
        end
    end
    return units
end

local function persistOrder(order)
    local open = {}
    for _, crate in ipairs(order.crates) do
        if not crate.done then
            open[#open + 1] = { item = crate.item, qty = crate.qty }
        end
    end
    dbRun('UPDATE bn_shop_orders SET crates = @crates WHERE id = @id', {
        ['@crates'] = json.encode(open),
        ['@id'] = order.id,
    })
end

local function deleteOrder(order)
    Orders[order.id] = nil
    dbRun('DELETE FROM bn_shop_orders WHERE id = @id', { ['@id'] = order.id })
end

-- Stückzahl eines Artikels, die noch in offenen Bestellungen steckt
local function pendingUnits(shopId, item)
    local sum = 0
    for _, order in pairs(Orders) do
        if order.shopId == shopId then
            for _, crate in ipairs(order.crates) do
                if not crate.done and crate.item == item then
                    sum = sum + crate.qty
                end
            end
        end
    end
    return sum
end

local function openOrderCount(shopId)
    local count = 0
    for _, order in pairs(Orders) do
        if order.shopId == shopId then
            count = count + 1
        end
    end
    return count
end

-- Bestellmengen in Kisten aufteilen: je Artikel volle Kisten und eine Restkiste
local function buildCrates(lines, order)
    local crates = {}
    for _, item in ipairs(order) do
        local remaining = lines[item]
        while remaining > 0 do
            local qty = math.min(Config.Delivery.CrateSize, remaining)
            crates[#crates + 1] = { item = item, qty = qty, done = false }
            remaining = remaining - qty
        end
    end
    return crates
end

-- Lager im Hinterzimmer ---------------------------------------------------------
local function reservedUnits(shop, item)
    return shop.reserved and shop.reserved[item] or 0
end

local function availableInBackroom(shop, item)
    return (shop.backroom[item] or 0) - reservedUnits(shop, item)
end

local function backroomAdd(shop, shopId, item, qty)
    shop.backroom[item] = (shop.backroom[item] or 0) + qty
    dbRun('INSERT INTO bn_shop_backroom (shop_id, item, amount) VALUES (@id, @item, @amount) ON DUPLICATE KEY UPDATE amount = amount + @amount2', {
        ['@id'] = shopId,
        ['@item'] = item,
        ['@amount'] = qty,
        ['@amount2'] = qty,
    })
end

local function backroomRemove(shop, shopId, item, qty)
    shop.backroom[item] = (shop.backroom[item] or 0) - qty
    if shop.backroom[item] <= 0 then
        shop.backroom[item] = nil
    end
    dbRun('UPDATE bn_shop_backroom SET amount = amount - @qty WHERE shop_id = @id AND item = @item', {
        ['@qty'] = qty,
        ['@id'] = shopId,
        ['@item'] = item,
    })
    dbRun('DELETE FROM bn_shop_backroom WHERE shop_id = @id AND item = @item AND amount <= 0', {
        ['@id'] = shopId,
        ['@item'] = item,
    })
end

-- Ware ins Regal (Verkaufsbestand) buchen
local function shelfAdd(shop, shopId, item, qty)
    local def = Catalog[item]
    local entry = shop.stock[item]

    if entry then
        entry.amount = entry.amount + qty
    else
        shop.stock[item] = { amount = qty, price = def and def.suggested or Config.Price.Min }
    end

    dbRun('INSERT INTO bn_shop_stock (shop_id, item, amount, price) VALUES (@id, @item, @amount, @price) ON DUPLICATE KEY UPDATE amount = amount + @amount2', {
        ['@id'] = shopId,
        ['@item'] = item,
        ['@amount'] = qty,
        ['@price'] = def and def.suggested or Config.Price.Min,
        ['@amount2'] = qty,
    })
end

-- Jobs --------------------------------------------------------------------------
local function jobFor(src, shopId)
    local job = Jobs[src]
    if not job or job.shopId ~= shopId then
        return nil
    end
    return job
end

local function truckAlive(job)
    return job.truck ~= nil and DoesEntityExist(job.truck)
end

local function abortJob(src, silent)
    local job = Jobs[src]
    if not job then
        return
    end

    Jobs[src] = nil

    local order = Orders[job.orderId]
    if order then
        order.activeBy = nil
    end
    if truckAlive(job) then
        DeleteEntity(job.truck)
    end

    if not silent then
        TriggerClientEvent('bn_shop:job:ended', src, 'aborted')
        notify(src, L('job_aborted'))
    end
end

local function completeJob(src, job)
    Jobs[src] = nil

    local order = Orders[job.orderId]
    if order then
        order.activeBy = nil
        if #openCrates(order) == 0 then
            deleteOrder(order)
        end
    end

    -- Der Transporter wird nach kurzer Zeit abgeholt
    local truck = job.truck
    if truck then
        SetTimeout(Config.Delivery.Truck.Despawn * 1000, function()
            if DoesEntityExist(truck) then
                DeleteEntity(truck)
            end
        end)
    end

    TriggerClientEvent('bn_shop:job:ended', src, 'done')
end

local function releaseShelving(src)
    local carry = Shelving[src]
    if not carry then
        return
    end

    local shop = Shops[carry.shopId]
    if shop and shop.reserved then
        shop.reserved[carry.item] = math.max(0, (shop.reserved[carry.item] or 0) - carry.qty)
    end
    Shelving[src] = nil
end

-- -----------------------------------------------------------------------------
-- Schnittstelle zu server/main.lua
-- -----------------------------------------------------------------------------
function BN.extendPayload(data, src, shopId, shop, role)
    if not Config.Delivery.Enabled then
        data.delivery = { enabled = false }
        return
    end

    data.delivery = {
        enabled = true,
        manual = Config.Delivery.ManualShelving,
        crateSize = Config.Delivery.CrateSize,
        maxCrates = BN.shopStat(shop, 'maxCrates'),
        maxOpen = BN.shopStat(shop, 'maxOpenOrders'),
        depot = Config.Delivery.Depot.label,
        working = Jobs[src] ~= nil or Shelving[src] ~= nil,
    }

    data.orders = {}
    for id, order in pairs(Orders) do
        if order.shopId == shopId then
            local items, index = {}, {}
            local crates = 0

            for _, crate in ipairs(order.crates) do
                if not crate.done then
                    crates = crates + 1
                    local def = Catalog[crate.item]
                    if not index[crate.item] then
                        items[#items + 1] = { item = crate.item, label = def and def.label or crate.item, qty = 0 }
                        index[crate.item] = #items
                    end
                    items[index[crate.item]].qty = items[index[crate.item]].qty + crate.qty
                end
            end

            data.orders[#data.orders + 1] = {
                id = id,
                crates = crates,
                units = openUnits(order),
                items = items,
                active = order.activeBy ~= nil,
                mine = order.activeBy == src,
            }
        end
    end
    table.sort(data.orders, function(a, b)
        return a.id < b.id
    end)

    data.backroom = {}
    for _, item in ipairs(CatalogOrder) do
        local available = availableInBackroom(shop, item)
        if available > 0 then
            local def = Catalog[item]
            local entry = shop.stock[item]
            data.backroom[#data.backroom + 1] = {
                item = item,
                label = def.label,
                category = def.category,
                icon = def.icon,
                amount = available,
                crates = math.ceil(available / Config.Delivery.CrateSize),
                onShelf = entry and entry.amount or 0,
            }
        end
    end
end

function BN.onLoad()
    for _, row in ipairs(dbFetch('SELECT shop_id, item, amount FROM bn_shop_backroom')) do
        local shop = Shops[row.shop_id]
        local amount = tonumber(row.amount) or 0
        if shop and amount > 0 then
            shop.backroom[row.item] = amount
        end
    end

    for _, row in ipairs(dbFetch('SELECT id, shop_id, crates, units, cost, created_by FROM bn_shop_orders')) do
        local shop = Shops[row.shop_id]
        if shop then
            local ok, decoded = pcall(json.decode, row.crates)
            local crates = {}
            if ok and type(decoded) == 'table' then
                for _, crate in ipairs(decoded) do
                    if type(crate.item) == 'string' and tonumber(crate.qty) then
                        crates[#crates + 1] = { item = crate.item, qty = tonumber(crate.qty), done = false }
                    end
                end
            end

            if #crates > 0 then
                Orders[row.id] = {
                    id = row.id,
                    shopId = row.shop_id,
                    crates = crates,
                    units = tonumber(row.units) or 0,
                    cost = tonumber(row.cost) or 0,
                    createdBy = row.created_by,
                }
            end
        end
    end
end

function BN.onShopRemoved(shopId)
    for id, order in pairs(Orders) do
        if order.shopId == shopId then
            Orders[id] = nil
        end
    end
    for src, job in pairs(Jobs) do
        if job.shopId == shopId then
            abortJob(src, false)
        end
    end
    for src, carry in pairs(Shelving) do
        if carry.shopId == shopId then
            Shelving[src] = nil
            TriggerClientEvent('bn_shop:job:ended', src, 'aborted')
        end
    end
end

-- -----------------------------------------------------------------------------
-- Großhandel: Bestellung aufgeben
-- Mit Config.Delivery.Enabled wird daraus ein Auftrag, ohne landet die Ware sofort im Regal.
-- -----------------------------------------------------------------------------
register('bn_shop:order', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'wholesale') then
        return fail(L('no_permission'))
    end

    local lines, order = parseCart(params.cart)
    if not lines then
        return fail(L('cart_empty'))
    end

    local maxStock = BN.shopStat(shop, 'maxStock')
    local maxCrates = BN.shopStat(shop, 'maxCrates')
    local maxOpenOrders = BN.shopStat(shop, 'maxOpenOrders')

    local cost, units = 0, 0
    for _, item in ipairs(order) do
        local def = Catalog[item]
        if not def then
            return fail(L('item_unavailable', item))
        end

        local qty = lines[item]
        if qty > Config.Wholesale.MaxOrderPerItem then
            return fail(L('max_order', Config.Wholesale.MaxOrderPerItem, def.label))
        end

        -- Regal, Lager und offene Bestellungen zählen zusammen gegen das Limit
        local entry = shop.stock[item]
        local committed = (entry and entry.amount or 0) + (shop.backroom[item] or 0) + pendingUnits(shopId, item)
        if committed + qty > maxStock then
            return fail(L('stock_full', def.label, maxStock))
        end

        cost = cost + def.wholesale * qty
        units = units + qty
    end

    if shop.balance < cost then
        return fail(L('till_low', FormatEuro(cost - shop.balance)))
    end

    -- Lieferung per Transporter ----------------------------------------------
    if Config.Delivery.Enabled then
        local crates = buildCrates(lines, order)

        if #crates > maxCrates then
            return fail(L('too_many_crates', maxCrates))
        end
        if openOrderCount(shopId) >= maxOpenOrders then
            return fail(L('too_many_orders', maxOpenOrders))
        end

        -- Geld zuerst aus der Kasse nehmen, danach den Auftrag anlegen
        shop.balance = shop.balance - cost
        dbRun('UPDATE bn_shops SET balance = balance - @cost WHERE id = @id', {
            ['@cost'] = cost,
            ['@id'] = shopId,
        })

        local open = {}
        for _, crate in ipairs(crates) do
            open[#open + 1] = { item = crate.item, qty = crate.qty }
        end

        local orderId = BN.dbInsert('INSERT INTO bn_shop_orders (shop_id, crates, units, cost, created_by) VALUES (@shop, @crates, @units, @cost, @by)', {
            ['@shop'] = shopId,
            ['@crates'] = json.encode(open),
            ['@units'] = units,
            ['@cost'] = cost,
            ['@by'] = xPlayer.name,
        })

        if not orderId or orderId == 0 then
            shop.balance = shop.balance + cost
            dbRun('UPDATE bn_shops SET balance = balance + @cost WHERE id = @id', {
                ['@cost'] = cost,
                ['@id'] = shopId,
            })
            return fail(L('internal_error'))
        end

        if Shops[shopId] == shop then
            Orders[orderId] = {
                id = orderId,
                shopId = shopId,
                crates = crates,
                units = units,
                cost = cost,
                createdBy = xPlayer.name,
            }
        end

        return {
            ok = true,
            ordered = true,
            msg = L('order_placed', #crates),
            data = buildPayload(src, shopId),
        }
    end

    -- Sofortlieferung (Lieferungen abgeschaltet) -------------------------------
    shop.balance = shop.balance - cost
    dbRun('UPDATE bn_shops SET balance = balance - @cost WHERE id = @id', {
        ['@cost'] = cost,
        ['@id'] = shopId,
    })

    for _, item in ipairs(order) do
        shelfAdd(shop, shopId, item, lines[item])
    end

    return { ok = true, msg = L('order_ok', FormatEuro(cost)), data = buildPayload(src, shopId) }
end)

register('bn_shop:cancelOrder', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'wholesale') then
        return fail(L('no_permission'))
    end

    local order = Orders[tonumber(params.orderId) or -1]
    if not order or order.shopId ~= shopId then
        return fail(L('order_unknown'))
    end
    if order.activeBy then
        return fail(L('order_active'))
    end

    -- Erstattet wird der Anteil der Ware, die noch nicht geliefert wurde
    local refund = 0
    if order.units > 0 then
        refund = math.floor(order.cost * openUnits(order) / order.units)
    end

    deleteOrder(order)

    if refund > 0 then
        shop.balance = shop.balance + refund
        dbRun('UPDATE bn_shops SET balance = balance + @refund WHERE id = @id', {
            ['@refund'] = refund,
            ['@id'] = shopId,
        })
    end

    return { ok = true, msg = L('order_cancelled', FormatEuro(refund)), data = buildPayload(src, shopId) }
end)

-- -----------------------------------------------------------------------------
-- Lieferjob
-- -----------------------------------------------------------------------------
register('bn_shop:startDelivery', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not Config.Delivery.Enabled then
        return fail(L('delivery_disabled'))
    end
    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not isNearShop(src, ShopCfg[shopId]) then
        return fail(L('too_far'))
    end
    if not can(getRole(xPlayer, shop), 'deliveries') then
        return fail(L('no_permission'))
    end
    if Jobs[src] or Shelving[src] then
        return fail(L('job_running'))
    end

    local order = Orders[tonumber(params.orderId) or -1]
    if not order or order.shopId ~= shopId then
        return fail(L('order_unknown'))
    end
    if order.activeBy then
        return fail(L('order_active'))
    end

    local open = openCrates(order)
    if #open == 0 then
        deleteOrder(order)
        return fail(L('order_unknown'))
    end

    local job = {
        orderId = order.id,
        shopId = shopId,
        total = #open,
        depotList = {},      -- Kisten, die noch am Depot liegen
        truckList = {},      -- Kisten im Transporter
        stored = 0,
        carry = nil,         -- { crate, from = 'depot' | 'truck' }
        truck = nil,
    }

    -- Die erste Kiste der Bestellung liegt zuoberst auf dem Stapel
    for index = #open, 1, -1 do
        job.depotList[#job.depotList + 1] = open[index]
    end

    order.activeBy = src
    Jobs[src] = job

    local list = {}
    for _, crate in ipairs(open) do
        list[#list + 1] = crateInfo(crate)
    end

    return {
        ok = true,
        close = true,
        msg = L('job_started', #open),
        job = { orderId = order.id, shopId = shopId, total = #open, crates = list },
    }
end)

register('bn_shop:job:truck', function(src, xPlayer, shopId, params)
    local job = jobFor(src, shopId)
    if not job then
        return fail(L('no_job'))
    end

    local netId = tonumber(params.netId)
    if not netId then
        return fail(L('invalid_request'))
    end

    local entity = NetworkGetEntityFromNetworkId(netId)
    if not entity or entity == 0 or not DoesEntityExist(entity) then
        return fail(L('truck_not_found'))
    end
    if GetEntityModel(entity) ~= GetHashKey(Config.Delivery.Truck.Model) then
        return fail(L('invalid_request'))
    end
    if not isNearPoint(src, GetEntityCoords(entity), 150.0) then
        return fail(L('truck_far'))
    end

    job.truck = entity
    return { ok = true }
end)

-- Kiste vom Stapel im Depot nehmen
register('bn_shop:job:take', function(src, xPlayer, shopId)
    local job = jobFor(src, shopId)
    if not job then
        return fail(L('no_job'))
    end
    if job.carry then
        return fail(L('already_carrying'))
    end
    if #job.depotList == 0 then
        return fail(L('nothing_to_take'))
    end

    local depot = Config.Delivery.Depot
    if not isNear2D(src, depot.pile, depot.pileRadius + 2.5) then
        return fail(L('wrong_place'))
    end

    local crate = table.remove(job.depotList)
    job.carry = { crate = crate, from = 'depot' }

    return { ok = true, crate = crateInfo(crate), left = #job.depotList }
end)

-- Kiste hinten in den Transporter laden
register('bn_shop:job:load', function(src, xPlayer, shopId)
    local job = jobFor(src, shopId)
    if not job then
        return fail(L('no_job'))
    end
    if not job.carry or job.carry.from ~= 'depot' then
        return fail(L('not_carrying'))
    end
    if not truckAlive(job) then
        return fail(L('truck_not_found'))
    end

    local depot = Config.Delivery.Depot
    local truckCoords = GetEntityCoords(job.truck)
    if #(vector2(truckCoords.x, truckCoords.y) - vector2(depot.pile.x, depot.pile.y)) > depot.radius then
        return fail(L('truck_not_depot'))
    end
    if not isNearPoint(src, truckCoords, Config.Delivery.TruckInteractDistance + 1.0) then
        return fail(L('truck_far'))
    end

    job.truckList[#job.truckList + 1] = job.carry.crate
    job.carry = nil

    return { ok = true, loaded = #job.truckList, total = job.total }
end)

-- Kiste hinten aus dem Transporter nehmen (am Laden)
register('bn_shop:job:unload', function(src, xPlayer, shopId)
    local job = jobFor(src, shopId)
    if not job then
        return fail(L('no_job'))
    end
    if job.carry then
        return fail(L('already_carrying'))
    end
    if #job.truckList ~= job.total - job.stored - #job.depotList or #job.depotList > 0 then
        return fail(L('not_all_loaded'))
    end
    if #job.truckList == 0 then
        return fail(L('nothing_to_take'))
    end
    if not truckAlive(job) then
        return fail(L('truck_not_found'))
    end

    local cfg = ShopCfg[shopId]
    local truckCoords = GetEntityCoords(job.truck)
    if #(truckCoords - cfg.coords) > Config.Delivery.DropoffRadius + 5.0 then
        return fail(L('truck_not_shop'))
    end
    if not isNearPoint(src, truckCoords, Config.Delivery.TruckInteractDistance + 1.0) then
        return fail(L('truck_far'))
    end

    local crate = table.remove(job.truckList)
    job.carry = { crate = crate, from = 'truck' }

    return { ok = true, crate = crateInfo(crate), inTruck = #job.truckList }
end)

-- Kiste im Lager abstellen
register('bn_shop:job:store', function(src, xPlayer, shopId)
    local job = jobFor(src, shopId)
    if not job then
        return fail(L('no_job'))
    end
    if not job.carry or job.carry.from ~= 'truck' then
        return fail(L('not_carrying'))
    end

    local shop = Shops[shopId]
    if not shop then
        abortJob(src, false)
        return fail(L('shop_not_owned'))
    end

    local cfg = ShopCfg[shopId]
    if not isNearPoint(src, cfg.delivery.storage, 4.0) then
        return fail(L('wrong_place'))
    end

    local crate = job.carry.crate
    if Config.Delivery.ManualShelving then
        backroomAdd(shop, shopId, crate.item, crate.qty)
    else
        shelfAdd(shop, shopId, crate.item, crate.qty)
    end

    crate.done = true
    job.carry = nil
    job.stored = job.stored + 1

    local order = Orders[job.orderId]
    if order then
        persistOrder(order)
    end

    local done = job.stored >= job.total
    local message = Config.Delivery.ManualShelving
        and L('stored_backroom', job.stored, job.total)
        or L('stored_shelf', job.stored, job.total)

    if done then
        completeJob(src, job)
        message = L('delivery_done')
    end

    return { ok = true, stored = job.stored, total = job.total, done = done, msg = message }
end)

-- Kiste zurücklegen (X, Tod, Fahrzeug)
register('bn_shop:job:drop', function(src, xPlayer, shopId)
    local job = jobFor(src, shopId)
    if not job then
        return fail(L('no_job'))
    end
    if not job.carry then
        return fail(L('not_carrying'))
    end

    local carry = job.carry
    if carry.from == 'depot' then
        job.depotList[#job.depotList + 1] = carry.crate
    else
        job.truckList[#job.truckList + 1] = carry.crate
    end
    job.carry = nil

    return { ok = true, from = carry.from, left = #job.depotList, inTruck = #job.truckList }
end)

register('bn_shop:job:abort', function(src, xPlayer, shopId)
    if not jobFor(src, shopId) then
        return fail(L('no_job'))
    end
    abortJob(src, true)
    return { ok = true, msg = L('job_aborted') }
end)

-- -----------------------------------------------------------------------------
-- Lager und Regale (ohne Transporter)
-- -----------------------------------------------------------------------------

-- Aus dem Lager-Tab: eine Kiste in die Hand nehmen
register('bn_shop:takeCrate', function(src, xPlayer, shopId, params)
    local shop = Shops[shopId]

    if not Config.Delivery.Enabled or not Config.Delivery.ManualShelving then
        return fail(L('delivery_disabled'))
    end
    if not shop then
        return fail(L('shop_not_owned'))
    end
    if not can(getRole(xPlayer, shop), 'deliveries') then
        return fail(L('no_permission'))
    end
    if not isNearPoint(src, ShopCfg[shopId].delivery.storage, 4.0) then
        return fail(L('not_at_storage'))
    end
    if Jobs[src] or Shelving[src] then
        return fail(L('job_running'))
    end

    local item = params.item
    local def = type(item) == 'string' and Catalog[item] or nil
    if not def then
        return fail(L('item_unavailable', tostring(item)))
    end

    local available = availableInBackroom(shop, item)
    if available <= 0 then
        return fail(L('backroom_empty', def.label))
    end

    local qty = math.min(Config.Delivery.CrateSize, available)
    local entry = shop.stock[item]
    local onShelf = entry and entry.amount or 0
    local maxStock = BN.shopStat(shop, 'maxStock')
    if onShelf + qty > maxStock then
        return fail(L('shelf_full', def.label, maxStock))
    end

    -- Die Kiste bleibt in der Datenbank im Lager, bis sie im Regal steht. Stürzt der Server
    -- vorher ab, geht also nichts verloren.
    shop.reserved = shop.reserved or {}
    shop.reserved[item] = (shop.reserved[item] or 0) + qty
    Shelving[src] = { shopId = shopId, item = item, qty = qty }

    return {
        ok = true,
        close = true,
        msg = L('crate_taken', qty, def.label),
        carry = { shopId = shopId, item = item, label = def.label, icon = def.icon, qty = qty },
    }
end)

-- Kiste ins Regal räumen
register('bn_shop:shelf:place', function(src, xPlayer, shopId)
    local carry = Shelving[src]
    if not carry or carry.shopId ~= shopId then
        return fail(L('not_carrying'))
    end

    local shop = Shops[shopId]
    if not shop then
        Shelving[src] = nil
        return fail(L('shop_not_owned'))
    end

    local cfg = ShopCfg[shopId]
    local atShelf = false
    for _, point in ipairs(cfg.delivery.shelves) do
        if isNearPoint(src, point, 3.0) then
            atShelf = true
            break
        end
    end
    if not atShelf then
        return fail(L('shelf_far'))
    end

    local def = Catalog[carry.item]
    local entry = shop.stock[carry.item]
    local onShelf = entry and entry.amount or 0
    local maxStock = BN.shopStat(shop, 'maxStock')
    if onShelf + carry.qty > maxStock then
        return fail(L('shelf_full', def and def.label or carry.item, maxStock))
    end

    -- Kiste endgültig aus dem Lager nehmen und ins Regal buchen
    shop.reserved[carry.item] = math.max(0, (shop.reserved[carry.item] or 0) - carry.qty)
    backroomRemove(shop, shopId, carry.item, carry.qty)
    shelfAdd(shop, shopId, carry.item, carry.qty)
    Shelving[src] = nil

    return { ok = true, msg = L('shelved', carry.qty, def and def.label or carry.item) }
end)

-- Kiste zurück ins Lager stellen
register('bn_shop:shelf:drop', function(src, xPlayer, shopId)
    local carry = Shelving[src]
    if not carry or carry.shopId ~= shopId then
        return fail(L('not_carrying'))
    end

    releaseShelving(src)
    return { ok = true }
end)

AddEventHandler('playerDropped', function()
    local src = source
    abortJob(src, true)
    releaseShelving(src)
end)
