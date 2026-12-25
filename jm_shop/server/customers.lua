-- =============================================================================
--  bn_shop | server/customers.lua
--  Passive NPC-Einnahmen ohne sichtbare NPCs oder Peds.
--
--  Gekaufte Läden verkaufen in zufälligen Abständen kleine Mengen aus dem
--  Regal. Der Server bucht den Verkauf wie einen normalen Kundeneinkauf:
--  Ware wird abgezogen, Geld landet in der Kasse, Umsatz und MwSt. werden
--  aktualisiert. Es werden keine Pedes erzeugt oder bewegt.
-- =============================================================================

local Shops, Catalog = BN.Shops, BN.Catalog

local NextSale = {}        -- [shopId] = Unix-Zeit der nächsten Prüfung
local Started = false

local function incomeConfig()
    return Config.PassiveIncome or Config.NpcCustomers or {}
end

local function randomInt(min, max)
    min = math.floor(tonumber(min) or 0)
    max = math.floor(tonumber(max) or min)
    if max < min then
        min, max = max, min
    end
    return math.random(min, max)
end

local function nextInterval()
    local cfg = incomeConfig()
    return randomInt(tonumber(cfg.MinInterval) or 60, tonumber(cfg.MaxInterval) or 150)
end

-- Zufällige Ware aus dem aktuellen Regalbestand.
local function pickCart(shop)
    local cfg = incomeConfig()
    local available = {}

    for item, entry in pairs(shop.stock or {}) do
        local def = Catalog[item]
        if def and entry.amount > 0 and entry.price > 0 then
            available[#available + 1] = item
        end
    end

    if #available == 0 then
        return nil
    end

    for i = #available, 2, -1 do
        local j = math.random(i)
        available[i], available[j] = available[j], available[i]
    end

    local count = math.min(randomInt(cfg.ItemsMin or 1, cfg.ItemsMax or 3), #available)
    local order, lines = {}, {}

    for i = 1, count do
        local item = available[i]
        local entry = shop.stock[item]
        local qty = math.min(randomInt(cfg.QuantityMin or 1, cfg.QuantityMax or 2), entry.amount)
        if qty > 0 then
            order[#order + 1] = item
            lines[item] = qty
        end
    end

    if #order == 0 then
        return nil
    end

    return order, lines
end

local function makeSale(shopId)
    local shop = Shops[shopId]
    if not shop then
        return nil, 'shop'
    end

    local order, lines = pickCart(shop)
    if not order then
        return nil, 'stock'
    end

    local sale = BN.completeNpcSale(shopId, order, lines)
    if not sale then
        return nil, 'sale'
    end

    BN.debugPrint(('NPC-Einnahme in %s: %s (Bestand aktualisiert).'):format(
        shopId,
        FormatEuro(sale.total)
    ))

    return sale
end

RegisterCommand(incomeConfig().Command or 'bnshop_income', function(source, args)
    local function reply(message)
        if source > 0 then
            BN.Notify(source, message)
        else
            print('^2[bn_shop]^7 ' .. message)
        end
    end

    local xPlayer = source > 0 and BN.GetPlayer(source) or nil
    if not BN.isAdmin(source, xPlayer) then
        return reply('Keine Berechtigung. Benötigt wird eine Admin-Gruppe laut Config.Admin.Groups oder die ACE-Permission bn_shop.admin.')
    end

    if not Started then
        return reply('Das Shop-System ist noch nicht bereit.')
    end

    local shopId = args[1]
    if not shopId then
        return reply('Benutzung: /' .. (incomeConfig().Command or 'bnshop_income') .. ' <Laden-ID>')
    end

    if not Shops[shopId] then
        return reply('Dieser Laden existiert nicht oder hat keinen Besitzer.')
    end

    local sale, reason = makeSale(shopId)
    if not sale then
        if reason == 'stock' then
            return reply('Im Regal liegt keine verkaufbare Ware (Bestand > 0 und Verkaufspreis > 0).')
        end
        return reply('Es konnte keine NPC-Einnahme gebucht werden.')
    end

    reply(('NPC-Einnahme für "%s": %s wurden in die Ladenkasse gebucht.'):format(
        BN.shopLabel(shopId),
        FormatEuro(sale.total)
    ))
end, false)

CreateThread(function()
    while not Started do
        Wait(500)
    end

    local now = os.time()
    for shopId in pairs(Shops) do
        NextSale[shopId] = now + nextInterval()
    end

    while true do
        local cfg = incomeConfig()
        local time = os.time()

        if cfg.Enabled then
            for shopId in pairs(Shops) do
                local nextAt = NextSale[shopId]
                if not nextAt then
                    NextSale[shopId] = time + nextInterval()
                elseif time >= nextAt then
                    NextSale[shopId] = time + nextInterval()

                    local chance = math.max(0, math.min(100, tonumber(cfg.Chance) or 0))
                    if math.random(100) <= chance then
                        makeSale(shopId)
                    end
                end
            end
        end

        Wait(1000)
    end
end)

-- Bestehende onLoad-/onShopRemoved-Handler aus delivery.lua nicht überschreiben.
local previousOnLoad = BN.onLoad
function BN.onLoad()
    if previousOnLoad then
        previousOnLoad()
    end
    Started = true

    local now, count = os.time(), 0
    for shopId in pairs(Shops) do
        NextSale[shopId] = now + nextInterval()
        count = count + 1
    end

    if incomeConfig().Enabled then
        BN.debugPrint(('NPC-Einnahmen aktiv: %d gekaufte Läden.'):format(count))
    else
        BN.debugPrint('NPC-Einnahmen sind deaktiviert.')
    end
end

local previousOnShopRemoved = BN.onShopRemoved
function BN.onShopRemoved(shopId)
    if previousOnShopRemoved then
        previousOnShopRemoved(shopId)
    end
    NextSale[shopId] = nil
end
