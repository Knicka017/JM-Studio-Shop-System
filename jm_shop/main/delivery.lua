-- =============================================================================
--  bn_shop | client/delivery.lua
--  Lieferjob: Transporter nehmen, Kisten am Depot verladen, zum Laden fahren,
--  Kisten ins Lager tragen. Dazu das Einräumen von Kisten aus dem Lager in die Regale.
--  Der Server prüft jeden Schritt (Abstand, Reihenfolge, Berechtigung). Dieser Client
--  zeigt nur an, spielt Animationen ab und fragt den Server um Erlaubnis.
-- =============================================================================

local Job = nil          -- laufende Lieferung
local Carry = nil        -- Kiste in der Hand: { info, origin = 'depot' | 'truck' | 'backroom', prop }
local Shelf = nil        -- Kiste aus dem Lager unterwegs zum Regal: { shopId, info }
local Working = false    -- true, solange eine Arbeitsanimation läuft
local GoalBlip = nil
local TruckBlip = nil
local PileProps = {}
local CargoProps = {}
local DebugOn = false

BNDelivery = {}

local MarkerYellow = { r = 255, g = 210, b = 63, a = 150 }
local MarkerBlue = { r = 90, g = 169, b = 255, a = 150 }

function BNDelivery.IsCarrying()
    return Carry ~= nil
end

-- -----------------------------------------------------------------------------
-- Hilfsfunktionen
-- -----------------------------------------------------------------------------
local function loadModel(name)
    local hash = type(name) == 'number' and name or GetHashKey(name)
    if not IsModelInCdimage(hash) then
        return nil
    end

    RequestModel(hash)
    local timeout = GetGameTimer() + 8000
    while not HasModelLoaded(hash) do
        if GetGameTimer() > timeout then
            return nil
        end
        Wait(0)
    end
    return hash
end

local function loadAnim(dict)
    RequestAnimDict(dict)
    local timeout = GetGameTimer() + 5000
    while not HasAnimDictLoaded(dict) do
        if GetGameTimer() > timeout then
            return false
        end
        Wait(0)
    end
    return true
end

-- Server-Callback als blockierender Aufruf (nur innerhalb von Threads benutzen)
local function call(name, shopId, params)
    local result = nil
    local finished = false
    local promiseObject = promise.new()

    BNClient.TriggerServerCallback(name, function(response)
        if not finished then
            finished = true
            result = response
            promiseObject:resolve(true)
        end
    end, shopId, params or {})

    SetTimeout(8000, function()
        if not finished then
            finished = true
            promiseObject:resolve(false)
        end
    end)

    Citizen.Await(promiseObject)
    return result
end

local function hud(data)
    SendNUIMessage({ action = 'hud', data = data })
end

local function hudHide()
    SendNUIMessage({ action = 'hud', data = nil })
end

-- Kurze Arbeitsanimation mit Fortschrittsbalken
local function playWork(label, duration)
    Working = true

    local ped = PlayerPedId()
    SendNUIMessage({ action = 'progress', label = label, duration = duration })
    FreezeEntityPosition(ped, true)

    if loadAnim('pickup_object') then
        TaskPlayAnim(ped, 'pickup_object', 'pickup_low', 8.0, -8.0, duration, 0, 0.0, false, false, false)
    end

    Wait(duration)

    StopAnimTask(ped, 'pickup_object', 'pickup_low', 1.0)
    FreezeEntityPosition(ped, false)
    Working = false
end

-- -----------------------------------------------------------------------------
-- Kistenstapel am Depot und Ladung im Transporter (nur Optik, lokal)
-- -----------------------------------------------------------------------------
local function deleteProps(list)
    for index = #list, 1, -1 do
        local prop = table.remove(list, index)
        if prop and DoesEntityExist(prop) then
            DeleteEntity(prop)
        end
    end
end

local function pileSlot(index)
    local pile = Job.pile
    local column = (index - 1) % 4
    local row = math.floor((index - 1) / 4)
    return vector3(pile.x + column * 0.75, pile.y + row * 0.75, pile.z)
end

local function syncPile(count)
    if not Job or not Job.pileReady then
        return
    end

    while #PileProps > count do
        local prop = table.remove(PileProps)
        if DoesEntityExist(prop) then
            DeleteEntity(prop)
        end
    end

    while #PileProps < count do
        local hash = loadModel(Config.Delivery.Crate.model)
        if not hash then
            return
        end
        local position = pileSlot(#PileProps + 1)
        local prop = CreateObject(hash, position.x, position.y, position.z, false, false, false)
        PlaceObjectOnGroundProperly(prop)
        FreezeEntityPosition(prop, true)
        SetModelAsNoLongerNeeded(hash)
        PileProps[#PileProps + 1] = prop
    end
end

-- Laderaum: Position der Kisten wird aus den Maßen des Fahrzeugs und des Kistenmodells berechnet
local CargoState = { vehicle = nil, rearY = 0.0, minZ = 0.0 }
local CargoTune = { floor = 0.0, rear = 0.0, x = 0.0, y = 0.0, z = 0.0 }   -- Live-Korrektur beim Einrichten
local CrateDims = nil
local CargoRows = Config.Delivery.Cargo.Rows

local function resetCargoRows()
    CargoRows = Config.Delivery.Cargo.Rows
end

-- Bei Upgrades mit mehr Kisten automatisch weitere Reihen nutzen, damit nichts unsichtbar bleibt.
local function fitCargoRows(count)
    local cargo = Config.Delivery.Cargo
    local perRow = math.max(1, cargo.Columns * cargo.Levels)
    CargoRows = math.max(cargo.Rows, math.ceil((tonumber(count) or 0) / perRow))
end

local function setCargoVehicle(vehicle)
    CargoState.vehicle = vehicle

    if vehicle then
        local min = GetModelDimensions(GetEntityModel(vehicle))
        CargoState.rearY = min.y
        CargoState.minZ = min.z
    end
end

local function cargoCapacity()
    local cargo = Config.Delivery.Cargo
    return cargo.Columns * CargoRows * cargo.Levels
end

-- Maße des Kistenmodells: So sitzt die Kiste mit der Unterseite auf dem Boden, egal wo ihr Ursprung liegt
local function crateDims(hash)
    if CrateDims then
        return CrateDims
    end

    local min, max = GetModelDimensions(hash)
    local height = max.z - min.z
    if height < 0.1 then
        height = Config.Delivery.Crate.height
    end

    CrateDims = {
        centerX = (min.x + max.x) / 2,
        centerY = (min.y + max.y) / 2,
        bottom = min.z,
        height = height,
    }
    return CrateDims
end

-- Ursprung der Kiste Nummer `index` im Koordinatensystem des Fahrzeugs
local function cargoOffset(index, dims)
    local cargo = Config.Delivery.Cargo
    local perLevel = cargo.Columns * CargoRows
    local zero = index - 1

    local level = math.floor(zero / perLevel)
    local inLevel = zero % perLevel
    local row = math.floor(inLevel / cargo.Columns)
    local column = inLevel % cargo.Columns

    local x = (column - (cargo.Columns - 1) / 2) * cargo.ColumnSpacing + cargo.Offset.x + CargoTune.x
    local y = CargoState.rearY + cargo.RearInset + CargoTune.rear + row * cargo.RowSpacing + cargo.Offset.y + CargoTune.y
    local floorZ = CargoState.minZ + cargo.Floor + CargoTune.floor + cargo.Offset.z + CargoTune.z

    return vector3(
        x - dims.centerX,
        y - dims.centerY,
        floorZ + level * dims.height - dims.bottom
    )
end

-- Kiste fest an das Fahrzeug hängen. Die Kiste wird am Fahrzeug erzeugt (nicht am
-- Weltursprung) und als Mission-Entity markiert, damit GTA sie nicht als weit entferntes
-- Objekt einschläfert. So übernimmt sie beim Fahren zuverlässig die Bewegung des Fahrzeugs.
local function attachCargoProp(prop, vehicle, offset)
    SetEntityAsMissionEntity(prop, true, true)
    SetEntityCollision(prop, false, false)
    AttachEntityToEntity(
        prop, vehicle, 0,
        offset.x, offset.y, offset.z,
        0.0, 0.0, 0.0,
        false, false, false, false, 2, true
    )
end

local function syncCargo(count)
    local vehicle = CargoState.vehicle

    if not Config.Delivery.Cargo.Visible or not vehicle or not DoesEntityExist(vehicle) then
        deleteProps(CargoProps)
        return
    end

    count = math.min(count, cargoCapacity())

    while #CargoProps > count do
        local prop = table.remove(CargoProps)
        if DoesEntityExist(prop) then
            DeleteEntity(prop)
        end
    end

    while #CargoProps < count do
        local hash = loadModel(Config.Delivery.Crate.model)
        if not hash then
            return
        end

        local index = #CargoProps + 1
        local offset = cargoOffset(index, crateDims(hash))
        local vehicleCoords = GetEntityCoords(vehicle)
        local prop = CreateObject(hash, vehicleCoords.x, vehicleCoords.y, vehicleCoords.z, false, true, false)
        attachCargoProp(prop, vehicle, offset)
        SetModelAsNoLongerNeeded(hash)
        CargoProps[index] = prop
    end
end

-- Alle Kisten neu setzen (nach einer Änderung der Maße)
local function rebuildCargo()
    local count = #CargoProps
    deleteProps(CargoProps)
    syncCargo(count)
end

-- Sicherheitsnetz für die Kisten-Physik: Falls eine Kiste durch Streaming oder
-- Netzwerk-Migration trotzdem abreißt oder in der Luft zurückbleibt, wird sie
-- wieder an ihren Platz im Laderaum gesetzt.
local function refreshCargo()
    local vehicle = CargoState.vehicle

    if not vehicle or not DoesEntityExist(vehicle) then
        return
    end

    local vehicleCoords = GetEntityCoords(vehicle)

    for index, prop in ipairs(CargoProps) do
        if DoesEntityExist(prop) then
            local attached = IsEntityAttachedToEntity(prop, vehicle)
            local nearVehicle = #(GetEntityCoords(prop) - vehicleCoords) < 10.0

            if not attached or not nearVehicle then
                local offset = cargoOffset(index, crateDims(GetEntityModel(prop)))
                attachCargoProp(prop, vehicle, offset)
            end
        end
    end
end

local function setDoorsOf(vehicle, open)
    for _, door in ipairs(Config.Delivery.Truck.RearDoors) do
        if open then
            SetVehicleDoorOpen(vehicle, door, false, false)
        else
            SetVehicleDoorShut(vehicle, door, false)
        end
    end
end

local function setDoors(open)
    if not Job or not Job.truck or Job.doorsOpen == open then
        return
    end

    Job.doorsOpen = open
    setDoorsOf(Job.truck, open)
end

-- -----------------------------------------------------------------------------
-- Kiste tragen
-- -----------------------------------------------------------------------------
local dropCarry

local function stopCarry()
    if not Carry then
        return
    end

    local carry = Carry
    Carry = nil

    if carry.prop and DoesEntityExist(carry.prop) then
        DetachEntity(carry.prop, true, true)
        DeleteEntity(carry.prop)
    end

    local anim = Config.Delivery.Crate.anim
    StopAnimTask(PlayerPedId(), anim.dict, anim.clip, 1.0)
end

local function carryLoop()
    local anim = Config.Delivery.Crate.anim
    loadAnim(anim.dict)

    while Carry do
        local ped = PlayerPedId()

        if IsPedDeadOrDying(ped, true) or IsPedInAnyVehicle(ped, true) then
            dropCarry()
            break
        end

        if not Working and not IsEntityPlayingAnim(ped, anim.dict, anim.clip, 3) then
            TaskPlayAnim(ped, anim.dict, anim.clip, 8.0, -8.0, -1, 49, 0.0, false, false, false)
        end

        -- Mit einer Kiste im Arm: kein Sprinten, Springen, Kämpfen oder Einsteigen
        DisableControlAction(0, 21, true)
        DisableControlAction(0, 22, true)
        DisableControlAction(0, 23, true)
        DisableControlAction(0, 24, true)
        DisableControlAction(0, 25, true)
        DisableControlAction(0, 37, true)
        DisableControlAction(0, 140, true)
        DisableControlAction(0, 141, true)
        DisableControlAction(0, 142, true)
        DisableControlAction(0, 257, true)
        DisableControlAction(0, 263, true)

        if IsControlJustReleased(0, 73) then
            dropCarry()
            break
        end

        Wait(0)
    end
end

local function startCarry(info, origin)
    if Carry then
        return
    end

    local ped = PlayerPedId()
    local prop = nil
    local hash = loadModel(Config.Delivery.Crate.model)

    if hash then
        local attach = Config.Delivery.Crate.attach
        prop = CreateObject(hash, 0.0, 0.0, 0.0, false, false, false)
        SetEntityCollision(prop, false, false)
        AttachEntityToEntity(
            prop, ped, GetPedBoneIndex(ped, attach.bone),
            attach.pos.x, attach.pos.y, attach.pos.z,
            attach.rot.x, attach.rot.y, attach.rot.z,
            true, true, false, true, 1, true
        )
        SetModelAsNoLongerNeeded(hash)
    end

    Carry = { info = info, origin = origin, prop = prop }
    CreateThread(carryLoop)
end

-- Kiste zurücklegen: an den Ort, von dem sie kam
dropCarry = function()
    if not Carry then
        return
    end

    local origin = Carry.origin
    stopCarry()

    if origin == 'backroom' then
        if Shelf then
            call('bn_shop:shelf:drop', Shelf.shopId)
        end
        Shelf = nil
        hudHide()
    elseif Job then
        local result = call('bn_shop:job:drop', Job.shopId)
        if result and result.ok then
            Job.depotLeft = result.left
            Job.inTruck = result.inTruck
            syncPile(Job.depotLeft)
            syncCargo(Job.inTruck)
        end
    end
end

-- -----------------------------------------------------------------------------
-- Lieferjob: Schritte
-- -----------------------------------------------------------------------------
local function doTake()
    Job.busy = true
    local result = call('bn_shop:job:take', Job.shopId)

    if result and result.ok then
        playWork(L('progress_take'), 1200)
        Job.depotLeft = result.left
        syncPile(Job.depotLeft)
        startCarry(result.crate, 'depot')
    else
        BNClient.notify((result and result.msg) or L('internal_error'))
    end

    Job.busy = false
end

local function doLoad()
    Job.busy = true
    local result = call('bn_shop:job:load', Job.shopId)

    if result and result.ok then
        playWork(L('progress_load'), 1200)
        stopCarry()
        Job.inTruck = result.loaded
        syncCargo(Job.inTruck)
    else
        BNClient.notify((result and result.msg) or L('internal_error'))
    end

    Job.busy = false
end

local function doUnload()
    Job.busy = true
    local result = call('bn_shop:job:unload', Job.shopId)

    if result and result.ok then
        playWork(L('progress_unload'), 1200)
        Job.inTruck = result.inTruck
        syncCargo(Job.inTruck)
        startCarry(result.crate, 'truck')
    else
        BNClient.notify((result and result.msg) or L('internal_error'))
    end

    Job.busy = false
end

local function cleanupJob()
    if GoalBlip and DoesBlipExist(GoalBlip) then
        RemoveBlip(GoalBlip)
    end
    if TruckBlip and DoesBlipExist(TruckBlip) then
        RemoveBlip(TruckBlip)
    end
    GoalBlip, TruckBlip = nil, nil

    deleteProps(PileProps)
    deleteProps(CargoProps)
    setCargoVehicle(nil)
    resetCargoRows()
    hudHide()
    Job = nil
end

local function doStore()
    Job.busy = true
    local result = call('bn_shop:job:store', Job.shopId)

    if result and result.ok then
        playWork(L('progress_store'), 1200)
        stopCarry()
        Job.stored = result.stored
        BNClient.notify(result.msg)

        if result.done then
            cleanupJob()
            return
        end
    else
        BNClient.notify((result and result.msg) or L('internal_error'))
    end

    Job.busy = false
end

local function abortJob(tellServer)
    if not Job then
        return
    end

    local shopId = Job.shopId
    local truck = Job.truck

    stopCarry()
    cleanupJob()

    if tellServer then
        call('bn_shop:job:abort', shopId)
    end
    if truck and DoesEntityExist(truck) then
        SetEntityAsMissionEntity(truck, true, true)
        DeleteEntity(truck)
    end
end

-- -----------------------------------------------------------------------------
-- Lieferjob: Transporter erstellen
-- -----------------------------------------------------------------------------
local function findSpawn(origin)
    for nth = 1, 10 do
        local found, position, heading = GetNthClosestVehicleNodeWithHeading(origin.x, origin.y, origin.z, nth, 9, 3.0, 2.5)
        if found and not IsAnyVehicleNearPoint(position.x, position.y, position.z, 4.0) then
            return position, heading
        end
    end
    return vector3(origin.x + 4.0, origin.y, origin.z), 0.0
end

local function spawnTruck(origin)
    local hash = loadModel(Config.Delivery.Truck.Model)
    if not hash then
        return nil
    end

    local position, heading = findSpawn(origin)
    local vehicle = CreateVehicle(hash, position.x, position.y, position.z, heading, true, false)

    local timeout = GetGameTimer() + 5000
    while not DoesEntityExist(vehicle) and GetGameTimer() < timeout do
        Wait(0)
    end
    if not DoesEntityExist(vehicle) then
        return nil
    end

    SetEntityAsMissionEntity(vehicle, true, true)
    SetVehicleOnGroundProperly(vehicle)
    SetVehicleHasBeenOwnedByPlayer(vehicle, true)
    SetVehicleNeedsToBeHotwired(vehicle, false)
    SetVehicleDoorsLocked(vehicle, 1)

    local plate = ('BN%06d'):format(GetGameTimer() % 1000000)
    SetVehicleNumberPlateText(vehicle, plate)
    SetModelAsNoLongerNeeded(hash)

    if Config.Delivery.OnTruckSpawned then
        pcall(Config.Delivery.OnTruckSpawned, vehicle, plate)
    end

    return vehicle, plate
end

local function setGoal(coords, label, route)
    if GoalBlip and DoesBlipExist(GoalBlip) then
        RemoveBlip(GoalBlip)
    end

    GoalBlip = AddBlipForCoord(coords.x, coords.y, coords.z)
    SetBlipSprite(GoalBlip, Config.Delivery.Depot.blip.Sprite)
    SetBlipColour(GoalBlip, Config.Delivery.Depot.blip.Colour)
    SetBlipScale(GoalBlip, Config.Delivery.Depot.blip.Scale)
    SetBlipRoute(GoalBlip, route)
    SetBlipRouteColour(GoalBlip, Config.Delivery.Depot.blip.Colour)

    BeginTextCommandSetBlipName('STRING')
    AddTextComponentSubstringPlayerName(label)
    EndTextCommandSetBlipName(GoalBlip)
end

-- Höhe des Depotstapels an den Boden anpassen, sobald das Gelände geladen ist
local function preparePile()
    local pile = Config.Delivery.Depot.pile
    RequestCollisionAtCoord(pile.x, pile.y, pile.z)

    local z = pile.z
    for _ = 1, 40 do
        local found, groundZ = GetGroundZFor_3dCoord(pile.x, pile.y, pile.z + 30.0, false)
        if found then
            z = groundZ
            break
        end
        Wait(50)
    end

    Job.pile = vector3(pile.x, pile.y, z)
    Job.pileReady = true
    syncPile(Job.depotLeft)
end

-- -----------------------------------------------------------------------------
-- Lieferjob: Hauptschleife
-- -----------------------------------------------------------------------------
local function jobLoop()
    local depot = Config.Delivery.Depot
    local shop = BNClient.ShopById[Job.shopId]
    local depotLabel = depot.label
    local lastHud = 0
    local lastCargoCheck = 0

    while Job do
        local ped = PlayerPedId()
        local pedCoords = GetEntityCoords(ped)
        local truck = Job.truck

        if not DoesEntityExist(truck) or not IsVehicleDriveable(truck, false) then
            BNClient.notify(L('truck_lost'))
            abortJob(true)
            break
        end

        -- Verlorene oder abgerissene Kisten wieder am Fahrzeug befestigen
        if GetGameTimer() - lastCargoCheck > 500 then
            lastCargoCheck = GetGameTimer()
            refreshCargo()
        end

        local truckCoords = GetEntityCoords(truck)
        local sleep = 250

        if not Job.entered and GetVehiclePedIsIn(ped, false) == truck then
            Job.entered = true
        end

        if not Job.pileReady and #(vector2(pedCoords.x, pedCoords.y) - vector2(depot.pile.x, depot.pile.y)) < 120.0 then
            preparePile()
        end

        -- Welcher Schritt ist gerade dran?
        local allLoaded = Job.depotLeft == 0 and not (Carry and Carry.origin == 'depot')
        local truckAtDepot = #(vector2(truckCoords.x, truckCoords.y) - vector2(depot.pile.x, depot.pile.y)) <= depot.radius
        local truckAtShop = #(truckCoords - shop.coords) <= Config.Delivery.DropoffRadius

        local stage
        if not Job.entered then
            stage = 'truck'
        elseif not allLoaded then
            stage = truckAtDepot and 'load' or 'depot'
        else
            stage = truckAtShop and 'unload' or 'shop'
        end

        if stage ~= Job.stage then
            Job.stage = stage
            if stage == 'depot' then
                setGoal(depot.pile, depotLabel, true)
            elseif stage == 'shop' then
                setGoal(shop.coords, BNClient.shopName(Job.shopId), true)
            elseif stage == 'load' then
                setGoal(depot.pile, depotLabel, false)
            elseif stage == 'unload' then
                setGoal(shop.delivery.storage, BNClient.shopName(Job.shopId), false)
            end
        end

        setDoors((stage == 'load' or stage == 'unload') and #(pedCoords - truckCoords) < 14.0)

        local rear = GetOffsetFromEntityInWorldCoords(truck, 0.0, Job.rearY - 0.6, 0.0)

        -- Interaktion am Depot
        if stage == 'load' and not Job.busy then
            if not Carry and Job.pileReady and Job.depotLeft > 0 then
                local distance = #(vector2(pedCoords.x, pedCoords.y) - vector2(Job.pile.x, Job.pile.y))
                if distance <= 25.0 then
                    sleep = 0
                    BNClient.drawMarker(Job.pile, MarkerYellow)
                end
                if distance <= 3.2 then
                    BNClient.showHelp(L('help_take'))
                    if IsControlJustReleased(0, 38) then
                        doTake()
                    end
                end
            elseif Carry and Carry.origin == 'depot' then
                local distance = #(pedCoords - rear)
                if distance <= 20.0 then
                    sleep = 0
                    BNClient.drawMarker(vector3(rear.x, rear.y, pedCoords.z - 0.95), MarkerYellow)
                end
                if distance <= 2.2 then
                    BNClient.showHelp(L('help_load'))
                    if IsControlJustReleased(0, 38) then
                        doLoad()
                    end
                end
            end
        end

        -- Interaktion am Laden
        if stage == 'unload' and not Job.busy and not Carry and Job.inTruck > 0 then
            local distance = #(pedCoords - rear)
            if distance <= 20.0 then
                sleep = 0
                BNClient.drawMarker(vector3(rear.x, rear.y, pedCoords.z - 0.95), MarkerYellow)
            end
            if distance <= 2.2 then
                BNClient.showHelp(L('help_unload'))
                if IsControlJustReleased(0, 38) then
                    doUnload()
                end
            end
        end

        if Carry and Carry.origin == 'truck' and not Job.busy then
            local storage = shop.delivery.storage
            local distance = #(pedCoords - storage)
            if distance <= 25.0 then
                sleep = 0
                BNClient.drawMarker(storage, MarkerBlue)
            end
            if distance <= 2.0 then
                BNClient.showHelp(L('help_store'))
                if IsControlJustReleased(0, 38) then
                    doStore()
                end
            end
        end

        -- Anzeige am Bildschirmrand
        if Job and GetGameTimer() - lastHud > 400 then
            lastHud = GetGameTimer()

            local step, progressText
            if stage == 'truck' then
                step = L('step_truck')
                progressText = ('%d Kisten'):format(Job.total)
            elseif stage == 'depot' then
                step = L('step_depot', depotLabel)
                progressText = ('%d / %d verladen'):format(Job.inTruck, Job.total)
            elseif stage == 'load' then
                step = L('step_load')
                progressText = ('%d / %d verladen'):format(Job.inTruck, Job.total)
            elseif stage == 'shop' then
                step = L('step_shop', BNClient.shopName(Job.shopId))
                progressText = ('%d / %d abgeliefert'):format(Job.stored, Job.total)
            else
                step = L('step_unload')
                progressText = ('%d / %d abgeliefert'):format(Job.stored, Job.total)
            end

            hud({
                title = L('hud_title', BNClient.shopName(Job.shopId)),
                step = step,
                progress = progressText,
                hint = Carry and L('hint_carry') or L('hint_cancel'),
            })
        end

        Wait(sleep)
    end
end

function BNDelivery.StartJob(job)
    if Job or Shelf or Carry then
        return
    end

    local shop = BNClient.ShopById[job.shopId]
    if not shop then
        return
    end

    CreateThread(function()
        local vehicle = spawnTruck(shop.coords)
        if not vehicle then
            BNClient.notify(L('truck_lost'))
            call('bn_shop:job:abort', job.shopId)
            return
        end

        -- Der Server muss den Transporter kennen, bevor er Kisten verladen lässt
        local netId = NetworkGetNetworkIdFromEntity(vehicle)
        SetNetworkIdCanMigrate(netId, true)

        local registered = false
        for _ = 1, 12 do
            local result = call('bn_shop:job:truck', job.shopId, { netId = netId })
            if result and result.ok then
                registered = true
                break
            end
            Wait(500)
        end

        if not registered then
            BNClient.notify(L('truck_not_found'))
            call('bn_shop:job:abort', job.shopId)
            if DoesEntityExist(vehicle) then
                DeleteEntity(vehicle)
            end
            return
        end

        local min = GetModelDimensions(GetEntityModel(vehicle))

        fitCargoRows(job.total)
        setCargoVehicle(vehicle)

        Job = {
            orderId = job.orderId,
            shopId = job.shopId,
            total = job.total,
            truck = vehicle,
            depotLeft = job.total,
            inTruck = 0,
            stored = 0,
            entered = false,
            busy = false,
            stage = nil,
            pile = Config.Delivery.Depot.pile,
            pileReady = false,
            doorsOpen = false,
            rearY = min.y,
        }

        TruckBlip = AddBlipForEntity(vehicle)
        SetBlipSprite(TruckBlip, Config.Delivery.Truck.Blip.Sprite)
        SetBlipColour(TruckBlip, Config.Delivery.Truck.Blip.Colour)
        SetBlipScale(TruckBlip, Config.Delivery.Truck.Blip.Scale)
        BeginTextCommandSetBlipName('STRING')
        AddTextComponentSubstringPlayerName(L('truck_name'))
        EndTextCommandSetBlipName(TruckBlip)

        jobLoop()
    end)
end

-- -----------------------------------------------------------------------------
-- Kiste aus dem Lager ins Regal räumen
-- -----------------------------------------------------------------------------
local function shelfLoop()
    local shop = BNClient.ShopById[Shelf.shopId]
    local lastHud = 0

    while Shelf and Carry do
        local ped = PlayerPedId()
        local coords = GetEntityCoords(ped)
        local sleep = 250

        for _, point in ipairs(shop.delivery.shelves) do
            local distance = #(coords - point)
            if distance <= 20.0 then
                sleep = 0
                BNClient.drawMarker(point, MarkerYellow)
            end
            if distance <= 1.8 and not Working then
                BNClient.showHelp(L('help_shelf'))
                if IsControlJustReleased(0, 38) then
                    local result = call('bn_shop:shelf:place', Shelf.shopId)
                    if result and result.ok then
                        playWork(L('progress_shelf'), 1400)
                        stopCarry()
                        BNClient.notify(result.msg)
                        Shelf = nil
                    else
                        BNClient.notify((result and result.msg) or L('internal_error'))
                    end
                    break
                end
            end
        end

        if Shelf and GetGameTimer() - lastHud > 400 then
            lastHud = GetGameTimer()
            hud({
                title = L('hud_title_shelf'),
                step = L('step_shelf', Shelf.info.qty, Shelf.info.label),
                progress = BNClient.shopName(Shelf.shopId),
                hint = L('hint_carry'),
            })
        end

        Wait(sleep)
    end

    Shelf = nil
    hudHide()
end

function BNDelivery.StartShelving(carry)
    if Job or Shelf or Carry then
        return
    end

    Shelf = { shopId = carry.shopId, info = carry }

    CreateThread(function()
        startCarry({ item = carry.item, label = carry.label, qty = carry.qty }, 'backroom')
        shelfLoop()
    end)
end

-- -----------------------------------------------------------------------------
-- Ereignisse und Befehle
-- -----------------------------------------------------------------------------
-- Der Server beendet die Lieferung (abgeschlossen, abgebrochen, Laden verkauft)
RegisterNetEvent('bn_shop:job:ended', function(reason)
    if Job then
        local truck = Job.truck
        stopCarry()
        cleanupJob()
        if reason ~= 'done' and truck and DoesEntityExist(truck) then
            DeleteEntity(truck)
        end
    elseif Shelf then
        stopCarry()
        Shelf = nil
        hudHide()
    end
end)

RegisterCommand('lieferung_abbrechen', function()
    CreateThread(function()
        if Job then
            abortJob(true)
        elseif Carry then
            dropCarry()
        end
    end)
end, false)

-- Einrichtungshilfen für Lager-, Regal- und Depotpositionen (nur mit Config.Debug = true)
if Config.Debug then
    RegisterCommand('bnshop_pos', function()
        local ped = PlayerPedId()
        local coords = GetEntityCoords(ped)
        print(('^2[bn_shop]^7 vector3(%.2f, %.2f, %.2f)  -- Blickrichtung %.1f'):format(coords.x, coords.y, coords.z - 1.0, GetEntityHeading(ped)))
        BNClient.notify(L('depot_pos_copied'))
    end, false)

    RegisterCommand('bnshop_debug', function()
        DebugOn = not DebugOn
    end, false)

    -- Testwagen mit voller Ladung direkt vor dir, um die Kistenposition einzustellen
    local TestTruck = nil

    local function removeTestTruck()
        deleteProps(CargoProps)
        setCargoVehicle(nil)
        resetCargoRows()
        if TestTruck and DoesEntityExist(TestTruck) then
            DeleteEntity(TestTruck)
        end
        TestTruck = nil
    end

    RegisterCommand('bnshop_cargotest', function()
        if Job then
            return
        end

        CreateThread(function()
            if TestTruck then
                removeTestTruck()
                return
            end

            local hash = loadModel(Config.Delivery.Truck.Model)
            if not hash then
                return
            end

            local ped = PlayerPedId()
            local position = GetOffsetFromEntityInWorldCoords(ped, 0.0, 7.0, 0.0)
            TestTruck = CreateVehicle(hash, position.x, position.y, position.z, GetEntityHeading(ped), false, false)
            SetEntityAsMissionEntity(TestTruck, true, true)
            SetVehicleOnGroundProperly(TestTruck)
            SetModelAsNoLongerNeeded(hash)

            resetCargoRows()
            setCargoVehicle(TestTruck)
            setDoorsOf(TestTruck, true)
            syncCargo(cargoCapacity())
            print('^2[bn_shop]^7 Testwagen steht vor dir. Einstellen mit /bnshop_cargo <floor|rear|x|y|z> <Wert>')
        end)
    end, false)

    RegisterCommand('bnshop_cargo', function(_, args)
        local field = args[1]
        local value = tonumber((args[2] or ''):gsub(',', '.'))

        if field and value and CargoTune[field] ~= nil then
            CargoTune[field] = value
            rebuildCargo()
        end

        local cargo = Config.Delivery.Cargo
        print(('^2[bn_shop]^7 Aktuelle Werte für die config.lua (Config.Delivery.Cargo):'))
        print(('    Floor = %.2f,'):format(cargo.Floor + CargoTune.floor))
        print(('    RearInset = %.2f,'):format(cargo.RearInset + CargoTune.rear))
        print(('    Offset = vector3(%.2f, %.2f, %.2f),'):format(cargo.Offset.x + CargoTune.x, cargo.Offset.y + CargoTune.y, cargo.Offset.z + CargoTune.z))
        print('    Die Zahlen hinter floor, rear, x, y, z, die du eingibst, werden zu den Werten oben addiert.')
    end, false)

    AddEventHandler('onResourceStop', function(resourceName)
        if resourceName == GetCurrentResourceName() then
            removeTestTruck()
        end
    end)

    CreateThread(function()
        while true do
            if DebugOn then
                local depot = Config.Delivery.Depot
                BNClient.drawMarker(depot.pile, MarkerYellow)

                for _, shop in ipairs(Config.Shops) do
                    BNClient.drawMarker(shop.delivery.storage, MarkerBlue)
                    for _, point in ipairs(shop.delivery.shelves) do
                        BNClient.drawMarker(point, MarkerYellow)
                    end
                end
                Wait(0)
            else
                Wait(1000)
            end
        end
    end)
end

AddEventHandler('onResourceStop', function(resourceName)
    if resourceName ~= GetCurrentResourceName() then
        return
    end

    stopCarry()
    if Job then
        local truck = Job.truck
        cleanupJob()
        if truck and DoesEntityExist(truck) then
            DeleteEntity(truck)
        end
    end
    hudHide()
end)
