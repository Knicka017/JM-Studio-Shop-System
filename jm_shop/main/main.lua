-- =============================================================================
--  bn_shop | client/main.lua
--  Blips, Marker, Interaktion und die Brücke zwischen NUI und Server.
--  Der Client trifft keine Entscheidungen über Geld oder Ware: Er reicht
--  Anfragen der NUI an den Server weiter und zeigt dessen Antworten an.
--  Transporter, Kisten und Regale liegen in client/delivery.lua.
-- =============================================================================

local ShopById = {}
for _, shop in ipairs(Config.Shops) do
    ShopById[shop.id] = shop
end

local ShopStates = {}       -- [id] = { name = '...' }, wenn der Laden einen Besitzer hat
local MyShops = {}          -- [id] = true, wenn ich dort Besitzer oder Mitarbeiter bin
local Blips = {}
local UiOpen = false
local AdminMode = false     -- true = Admin-Menü, false = normales Ladenmenü
local CurrentShop = nil
local CurrentPoint = nil    -- Position, an der das Menü geöffnet wurde
local Requesting = false
local PlayerLoaded = false

local StorageColour = { r = 90, g = 169, b = 255, a = 150 }
local ManagementColour = Config.Marker.ColourManagement or { r = 180, g = 100, b = 255, a = 150 }
local NormalMarker = Config.Marker.Normal or {
    Type = 21,
    ZOffset = 0.05,
    Size = vector3(0.9, 0.9, 0.9),
    Rotate = false,
    Bob = false,
}

-- -----------------------------------------------------------------------------
-- Hilfsfunktionen
-- -----------------------------------------------------------------------------
local function notify(message)
    BNClient.Notify(message)
end

local function showHelp(text)
    BeginTextCommandDisplayHelp('STRING')
    AddTextComponentSubstringPlayerName(text)
    EndTextCommandDisplayHelp(0, false, false, -1)
end

-- Aktueller Ladenname (vom Besitzer vergeben oder aus der Config)
local function shopName(shopId)
    local state = ShopStates[shopId]
    if state and state.name then
        return state.name
    end
    return ShopById[shopId] and ShopById[shopId].label or shopId
end

local function drawMarker(coords, colour, style)
    style = style or NormalMarker
    local size = style.Size or Config.Marker.Size
    DrawMarker(
        style.Type or Config.Marker.Type,
        coords.x, coords.y, coords.z + (style.ZOffset or 0.0),
        0.0, 0.0, 0.0,
        0.0, 0.0, 0.0,
        size.x, size.y, size.z,
        colour.r, colour.g, colour.b, colour.a,
        style.Bob == true, false, 0, style.Rotate == true, nil, nil, false
    )
end

local function closeUi()
    if not UiOpen then
        return
    end
    UiOpen = false
    AdminMode = false
    CurrentShop = nil
    CurrentPoint = nil
    SetNuiFocus(false, false)
    SendNUIMessage({ action = 'close' })
end

-- -----------------------------------------------------------------------------
-- Blips
-- -----------------------------------------------------------------------------
local function refreshBlip(shop)
    if Blips[shop.id] and DoesBlipExist(Blips[shop.id]) then
        RemoveBlip(Blips[shop.id])
    end
    Blips[shop.id] = nil

    if not Config.Blip.Enabled then
        return
    end

    local owned = ShopStates[shop.id] ~= nil
    local blip = AddBlipForCoord(shop.coords.x, shop.coords.y, shop.coords.z)

    SetBlipSprite(blip, Config.Blip.Sprite)
    SetBlipDisplay(blip, 4)
    SetBlipScale(blip, Config.Blip.Scale)
    SetBlipColour(blip, owned and Config.Blip.ColourOwned or Config.Blip.ColourFree)
    SetBlipAsShortRange(blip, true)

    BeginTextCommandSetBlipName('STRING')
    AddTextComponentSubstringPlayerName(owned and shopName(shop.id) or L('blip_free', shop.label))
    EndTextCommandSetBlipName(blip)

    Blips[shop.id] = blip
end

local function refreshAllBlips()
    for _, shop in ipairs(Config.Shops) do
        refreshBlip(shop)
    end
end

local function setMyShops(list)
    MyShops = {}
    for _, id in ipairs(list or {}) do
        MyShops[id] = true
    end
end

local function syncStates()
    BNClient.TriggerServerCallback('bn_shop:getStates', function(states)
        ShopStates = states or {}
        refreshAllBlips()
    end)
    BNClient.TriggerServerCallback('bn_shop:getMyShops', function(list)
        setMyShops(list)
    end)
end

RegisterNetEvent('bn_shop:setStates', function(states)
    ShopStates = states or {}
    refreshAllBlips()
end)

RegisterNetEvent('bn_shop:setState', function(shopId, state)
    local shop = ShopById[shopId]
    if not shop then
        return
    end
    ShopStates[shopId] = state
    refreshBlip(shop)
end)

RegisterNetEvent('bn_shop:setMyShops', function(list)
    setMyShops(list)
end)

-- -----------------------------------------------------------------------------
-- Spielerstatus
-- -----------------------------------------------------------------------------
RegisterNetEvent('bn_shop:playerLoaded', function()
    PlayerLoaded = true
    syncStates()
end)

RegisterNetEvent('bn_shop:playerLogout', function()
    PlayerLoaded = false
    MyShops = {}
    closeUi()
end)

CreateThread(function()
    -- Fall: Ressource wird gestartet, während der Spieler schon online ist
    while not BNClient.IsPlayerLoaded() do
        Wait(500)
    end
    PlayerLoaded = true
    syncStates()
end)

-- -----------------------------------------------------------------------------
-- Menü öffnen
-- -----------------------------------------------------------------------------
local function openUi(shopId, data, point, tab, entry)
    AdminMode = false
    CurrentShop = shopId
    CurrentPoint = point
    UiOpen = true
    SetNuiFocus(true, true)
    SendNUIMessage({ action = 'open', data = data, tab = tab, entry = entry or 'shop' })
end

local function requestOpen(shopId, point, tab, entry)
    if Requesting or UiOpen then
        return
    end

    local mode = nil
    if tab == 'management' then
        mode = 'management'
    elseif tab == 'storage' then
        mode = 'storage'
    elseif tab == 'shop' then
        mode = 'shop'
    elseif entry == 'management' then
        mode = 'management'
    elseif entry == 'storage' then
        mode = 'storage'
    end

    Requesting = true
    BNClient.TriggerServerCallback('bn_shop:open', function(result)
        Requesting = false
        if not result or not result.ok then
            notify((result and result.msg) or L('internal_error'))
            return
        end
        openUi(shopId, result.data, point, tab or mode, entry)
    end, shopId, { mode = mode })
end

-- Admin-Menü: eigener Einstiegspunkt, getrennt vom normalen Ladenmenü.
-- Die Berechtigung wird ausschließlich serverseitig geprüft.
local function openAdminUi()
    if Requesting then
        return
    end
    if UiOpen then
        closeUi()
    end

    Requesting = true
    BNClient.TriggerServerCallback('bn_shop:admin:open', function(result)
        Requesting = false
        if not result or not result.ok then
            notify((result and result.msg) or L('internal_error'))
            return
        end

        AdminMode = true
        CurrentShop = nil
        CurrentPoint = nil
        UiOpen = true
        SetNuiFocus(true, true)
        SendNUIMessage({ action = 'openAdmin', data = result.data })
    end)
end

RegisterCommand((Config.Admin and Config.Admin.Command) or 'bnshop_admin', function()
    openAdminUi()
end, false)

local function isCarrying()
    return BNDelivery ~= nil and BNDelivery.IsCarrying()
end

-- Marker und Interaktion (Kasse für alle, Lager nur für Personal)
CreateThread(function()
    while true do
        local sleep = 1000

        if PlayerLoaded and not UiOpen then
            local ped = PlayerPedId()

            if not IsPedDeadOrDying(ped, true) and not IsPedInAnyVehicle(ped, false) and not isCarrying() then
                local coords = GetEntityCoords(ped)

                for _, shop in ipairs(Config.Shops) do
                    -- Kasse
                    local distance = #(coords - shop.coords)
                    if distance <= Config.DrawDistance then
                        sleep = 0

                        local owned = ShopStates[shop.id] ~= nil
                        drawMarker(shop.coords, owned and Config.Marker.ColourOwned or Config.Marker.ColourFree, Config.Marker)

                        if distance <= Config.InteractDistance then
                            showHelp(owned and L('help_open', shopName(shop.id)) or L('help_free', shop.label))

                        if IsControlJustReleased(0, Config.InteractKey) then
                            requestOpen(shop.id, shop.coords, 'shop', 'shop')
                        end
                        end
                    end

                    -- Verwaltung: Kasse, Preise, Großhandel usw.
                    if ShopStates[shop.id] and MyShops[shop.id] and shop.management then
                        local management = shop.management
                        local managementDistance = #(coords - management)

                        if managementDistance <= Config.DrawDistance then
                            sleep = 0
                            drawMarker(management, ManagementColour)

                            if managementDistance <= Config.InteractDistance then
                                showHelp(L('help_management', shopName(shop.id)))

                                if IsControlJustReleased(0, Config.InteractKey) then
                                    requestOpen(shop.id, management, 'management', 'management')
                                end
                            end
                        end
                    end

                    -- Lager im Hinterzimmer
                    if Config.Delivery.Enabled and Config.Delivery.ManualShelving and MyShops[shop.id] then
                        local storage = shop.delivery.storage
                        local storageDistance = #(coords - storage)

                        if storageDistance <= Config.DrawDistance then
                            sleep = 0
                            drawMarker(storage, StorageColour)

                            if storageDistance <= Config.InteractDistance then
                                showHelp(L('help_storage', shopName(shop.id)))

                                if IsControlJustReleased(0, Config.InteractKey) then
                                    requestOpen(shop.id, storage, 'storage', 'storage')
                                end
                            end
                        end
                    end
                end
            end
        end

        Wait(sleep)
    end
end)

-- Menü schließen, wenn der Spieler stirbt oder sich entfernt
CreateThread(function()
    while true do
        if UiOpen and CurrentPoint then
            Wait(250)

            local ped = PlayerPedId()
            if IsPedDeadOrDying(ped, true) or #(GetEntityCoords(ped) - CurrentPoint) > (Config.InteractDistance + 3.0) then
                closeUi()
            end
        else
            Wait(1000)
        end
    end
end)

-- -----------------------------------------------------------------------------
-- NUI-Brücke
-- Nur diese Aktionen dürfen von der Oberfläche an den Server gehen.
-- -----------------------------------------------------------------------------
local AllowedActions = {
    refresh = 'bn_shop:open',
    buyShop = 'bn_shop:buyShop',
    sellShop = 'bn_shop:sellShop',
    rename = 'bn_shop:rename',
    purchase = 'bn_shop:purchase',
    deposit = 'bn_shop:deposit',
    withdraw = 'bn_shop:withdraw',
    setPrice = 'bn_shop:setPrice',
    order = 'bn_shop:order',
    cancelOrder = 'bn_shop:cancelOrder',
    startDelivery = 'bn_shop:startDelivery',
    takeCrate = 'bn_shop:takeCrate',
    hire = 'bn_shop:hire',
    fire = 'bn_shop:fire',
    buyUpgrade = 'bn_shop:buyUpgrade',
}

-- Getrennte Aktionsliste für das Admin-Menü. Jede Aktion wird serverseitig
-- erneut auf Admin-Rechte geprüft.
local AdminActions = {
    refresh = 'bn_shop:admin:open',
    freeShop = 'bn_shop:admin:free',
    renameShop = 'bn_shop:admin:rename',
}

RegisterNUICallback('adminAction', function(body, cb)
    local name = type(body) == 'table' and body.name or nil
    local callbackName = AdminActions[name]
    local shopId = type(body) == 'table' and body.shopId or nil
    local needsShop = name ~= 'refresh'

    if not UiOpen or not AdminMode or not callbackName or (needsShop and type(shopId) ~= 'string') then
        return cb({ ok = false, msg = L('invalid_request') })
    end

    local params = type(body.params) == 'table' and body.params or {}

    local function handle(result)
        cb(result or { ok = false, msg = L('internal_error') })
    end

    if needsShop then
        BNClient.TriggerServerCallback(callbackName, handle, shopId, params)
    else
        BNClient.TriggerServerCallback(callbackName, handle)
    end
end)

RegisterNUICallback('close', function(_, cb)
    closeUi()
    cb({ ok = true })
end)

RegisterNUICallback('action', function(body, cb)
    local callbackName = type(body) == 'table' and AllowedActions[body.name] or nil

    if not UiOpen or not CurrentShop or not callbackName then
        return cb({ ok = false, msg = L('invalid_request') })
    end

    local params = type(body.params) == 'table' and body.params or {}

    BNClient.TriggerServerCallback(callbackName, function(result)
        result = result or { ok = false, msg = L('internal_error') }

        if result.ok and result.close then
            closeUi()
        end
        cb(result)

        -- Lieferjob oder Kiste aus dem Lager beginnt, sobald das Menü zu ist
        if result.ok and BNDelivery then
            if result.job then
                BNDelivery.StartJob(result.job)
            elseif result.carry then
                BNDelivery.StartShelving(result.carry)
            end
        end
    end, CurrentShop, params)
end)

-- -----------------------------------------------------------------------------
-- Schnittstelle für client/delivery.lua
-- -----------------------------------------------------------------------------
BNClient.ShopById = ShopById
BNClient.notify = notify
BNClient.showHelp = showHelp
BNClient.shopName = shopName
BNClient.drawMarker = drawMarker
BNClient.isMyShop = function(shopId)
    return MyShops[shopId] == true
end

-- -----------------------------------------------------------------------------
-- Aufräumen
-- -----------------------------------------------------------------------------
AddEventHandler('onResourceStop', function(resourceName)
    if resourceName ~= GetCurrentResourceName() then
        return
    end

    SetNuiFocus(false, false)
    for _, blip in pairs(Blips) do
        if DoesBlipExist(blip) then
            RemoveBlip(blip)
        end
    end
end)
