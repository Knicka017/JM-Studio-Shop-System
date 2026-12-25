-- =============================================================================
--  bn_shop | config.lua
--  Wird von Client und Server geladen (shared_script).
--  Alle Geldbeträge sind ganze Euro. Preise im Laden sind Bruttopreise (inkl. MwSt.).
-- =============================================================================

Config = {}

-- -----------------------------------------------------------------------------
-- Allgemein
-- -----------------------------------------------------------------------------
Config.Debug = false

-- true = bn_shop legt fehlende Tabellen beim Start selbst an und ergänzt neue Spalten
-- (nützlich bei Updates). Der Datenbankbenutzer braucht dafür CREATE- und ALTER-Rechte.
-- Ohne diese Rechte stattdessen sql.sql von Hand importieren.
Config.AutoMigrate = true

-- -----------------------------------------------------------------------------
-- Framework und Inventar
--   'auto' erkennt die gestarteten Ressourcen automatisch.
--   Mögliche Frameworks: 'auto', 'esx', 'qbcore', 'qbx', 'oxcore'
--     esx    -> es_extended (ESX Legacy)
--     qbcore -> qb-core
--     qbx    -> qbx_core
--     oxcore -> ox_core
--   Mögliche Inventare: 'auto', 'ox_inventory', 'qs-inventory',
--                       'qb-inventory', 'ps-inventory', 'esx'
--     'esx' = das eingebaute ESX-Inventar (kein ox_inventory nötig)
--
--   Bargeld: Bei ox_inventory (und qs-inventory, wenn das Item 'money' existiert)
--            wird Config.CashItem als Bargeld-Item verwendet. Bei allen anderen
--            Inventaren wird das Bargeld des Frameworks genutzt (ESX money,
--            QB/QBX money.cash, ox_core Konto).
-- -----------------------------------------------------------------------------
Config.Framework = 'auto'
Config.Inventory = 'auto'

Config.CashItem = 'money'

Config.InteractKey = 38            -- 38 = E
Config.InteractDistance = 1.8      -- Meter bis zur Kasse, ab denen E funktioniert
Config.DrawDistance = 12.0         -- Meter, ab denen der Marker gezeichnet wird
Config.MaxBuyPerItem = 20          -- maximale Stückzahl pro Artikel und Einkauf

-- Marker an der Kasse (Position = Boden vor dem Tresen)
Config.Marker = {
    Type = 29,                                         -- Dollarzeichen wie ox_inventory
    ZOffset = 0.0,
    Size = vector3(0.5, 0.5, 0.5),
    Rotate = true,                                     -- Marker dreht sich
    Bob = false,                                       -- nicht auf und ab hüpfen
    ColourFree = { r = 30, g = 150, b = 30, a = 222 },    -- ox-grün: Laden steht zum Verkauf
    ColourOwned = { r = 255, g = 210, b = 63, a = 222 },  -- gelb: Laden ist in Betrieb
    ColourManagement = { r = 180, g = 100, b = 255, a = 222 }, -- lila: Verwaltungspunkt
    Normal = {
        Type = 21,                                     -- normaler Marker für Verwaltung/Lager
        ZOffset = 0.05,
        Size = vector3(0.9, 0.9, 0.9),
        Rotate = false,
        Bob = false,
    },
}

-- Karten-Blips
Config.Blip = {
    Enabled = true,
    Sprite = 52,
    Scale = 0.75,
    ColourFree = 2,                -- grün
    ColourOwned = 5,               -- gelb
}

-- Zahlungsarten für Kunden
Config.Payment = {
    Cash = true,
    Card = true,
    CardMinimum = 5,               -- Kartenzahlung erst ab diesem Betrag (0 = immer möglich)
}

-- Mehrwertsteuer
--   Enabled      : false = überall 0 % MwSt.
--   RemitToState : true  = der MwSt.-Anteil jedes Verkaufs geht (ganze Euro, abgerundet) an das
--                          Konto 'Society' statt in die Ladenkasse. Unterstützt wird
--                          esx_addonaccount (ESX) und ein ox_core-Gruppenkonto.
--                          Fehlt das Konto, bleibt der Betrag in der Ladenkasse.
Config.Tax = {
    Enabled = true,
    RemitToState = false,
    Society = 'society_government',
}

-- Ladenbesitz
Config.Ownership = {
    MaxShopsPerPlayer = 1,
    SellBackPercent = 60,          -- Prozent des Kaufpreises, die beim Verkauf zurückfließen
}

-- Läden ohne Inhaber verkaufen trotzdem Ware (unbegrenzter Bestand, Standardpreis).
--   Enabled         : false = Läden ohne Inhaber zeigen nur das Kaufangebot
--   PriceMultiplier : Faktor auf den empfohlenen Preis aus dem Katalog (1.0 = empfohlener Preis)
-- Das Geld aus diesen Verkäufen verschwindet aus dem Spiel. Nur wenn Config.Tax.RemitToState
-- aktiv ist, geht der MwSt.-Anteil an das Staatskonto.
Config.NpcShop = {
    Enabled = true,
    PriceMultiplier = 1.0,
}

-- -----------------------------------------------------------------------------
-- NPC-EINNAHMEN (ohne sichtbare NPCs)
--   Gekaufte Läden verkaufen automatisch kleine Mengen aus dem Regal. Es werden
--   keine Pedes gespawnt und keine Routen abgespielt. Der Verkauf wird wie ein
--   normaler Kundeneinkauf verbucht: Ware wird abgezogen, das Geld landet in
--   der Ladenkasse, Umsatz und MwSt. werden aktualisiert.
--
--   Chance          : Wahrscheinlichkeit pro Prüfung, dass ein Verkauf stattfindet (%)
--   MinInterval     : früheste nächste Prüfung je Laden in Sekunden
--   MaxInterval     : späteste nächste Prüfung je Laden in Sekunden
--   ItemsMin/Max    : verschiedene Artikel pro Verkauf
--   QuantityMin/Max : Stückzahl je Artikel
--   Command         : Admin-Testbefehl /bnshop_income <Laden-ID>
--
--   Ohne verkaufbare Ware im Regal gibt es keine Einnahme. Zum Testen
--   Chance = 100, MinInterval = 10, MaxInterval = 20 und Config.Debug = true
--   setzen oder als Admin /bnshop_income <Laden-ID> nutzen.
-- -----------------------------------------------------------------------------
Config.PassiveIncome = {
    Enabled = true,
    Chance = 35,
    MinInterval = 60,
    MaxInterval = 150,
    ItemsMin = 1,
    ItemsMax = 3,
    QuantityMin = 1,
    QuantityMax = 2,
    Command = 'bnshop_income',
}

-- Mitarbeiter
Config.Staff = {
    MaxEmployees = 5,
}

-- Kasse
Config.Cash = {
    MaxTransaction = 1000000,      -- maximaler Betrag pro Ein- oder Auszahlung
}

-- Lager, Großhandel, Preise
Config.Stock = { MaxPerItem = 250 }                 -- maximaler Lagerbestand je Artikel
Config.Wholesale = { MaxOrderPerItem = 100 }        -- maximale Bestellmenge je Artikel und Bestellung
Config.Price = {
    Min = 1,                       -- niedrigster erlaubter Verkaufspreis
    MaxMultiplier = 3.0,           -- höchster Preis = empfohlener Preis x Faktor
}

-- Rechte
Config.Permissions = {
    owner = {
        cash_deposit = true,
        cash_withdraw = true,
        prices = true,
        wholesale = true,
        deliveries = true,       -- Lieferungen fahren und Regale einräumen
        employees = true,
        rename = true,
        sell = true,
        upgrades = true,       -- Shop-Upgrades kaufen (nur Besitzer)
    },
    employee = {
        cash_deposit = true,
        cash_withdraw = false,
        prices = true,
        wholesale = true,
        deliveries = true,
        employees = false,
        rename = false,
        sell = false,
        upgrades = false,
    },
}

-- Admin-Menü: nur für diese Framework-Gruppen und/oder ACE-Permissions.
-- Das normale Ladenmenü bleibt davon unberührt. Das Admin-Menü wird mit dem
-- Befehl `Command` geöffnet (Chat) und serverseitig geprüft.
--   ACE-Beispiel in der server.cfg:
--     add_ace group.admin bn_shop.admin allow
--     add_ace group.admin command.bnshop_admin allow
Config.Admin = {
    Groups = { 'admin', 'superadmin' },
    Ace = 'bn_shop.admin',
    Command = 'bnshop_admin',
}

-- Umbenennen (nur für Rollen mit Recht 'rename')
Config.Rename = {
    MinLength = 3,
    MaxLength = 28,
    Fee = 0,                       -- Gebühr in Euro, wird aus der Ladenkasse bezahlt (0 = kostenlos)
}

-- -----------------------------------------------------------------------------
-- Lieferungen
--   Enabled        : true  = Bestellungen werden per Transporter beim Großhandel abgeholt
--                    false = Bestellungen landen sofort im Regal (wie in Version 1)
--   ManualShelving : true  = Kisten kommen erst ins Lager und müssen von Hand ins Regal geräumt werden
--                    false = Kisten, die im Laden abgestellt werden, stehen sofort im Regal
-- Ablauf: Bestellung bezahlen, Transporter nehmen, zum Depot fahren, Kisten verladen,
--         zurück zum Laden, Kisten ins Lager tragen, Kisten aus dem Lager in die Regale räumen.
-- -----------------------------------------------------------------------------
Config.Delivery = {
    Enabled = true,
    ManualShelving = true,

    CrateSize = 20,                -- Stück pro Kiste (die letzte Kiste je Artikel kann kleiner sein)
    MaxCratesPerOrder = 12,        -- Basiskisten pro Bestellung (Kistenlimit-Upgrade erhöht den Wert)
    MaxOpenOrders = 3,             -- Basiszahl gleichzeitig offener Bestellungen je Laden

    DropoffRadius = 45.0,          -- Der Transporter muss so nah am Laden stehen, um entladen zu können
    TruckInteractDistance = 6.5,   -- Abstand zum Transporter für Laden und Entladen (Server-Prüfung)

    Truck = {
        Model = 'speedo',          -- Lieferwagen mit Hecktüren
        RearDoors = { 2, 3 },      -- Türindizes der Hecktüren
        Despawn = 90,              -- Sekunden bis der Transporter nach der Lieferung abgeholt wird
        Blip = { Sprite = 477, Colour = 5, Scale = 0.85 },
    },

    -- Großhandelsdepot (Kistenstapel). Die Höhe wird im Spiel automatisch an den Boden angepasst.
    Depot = {
        label = 'Großhandel Hafen',
        pile = vector3(1203.0, -3114.0, 5.5),
        pileRadius = 4.0,          -- Abstand zum Stapel, in dem Kisten genommen werden können
        radius = 70.0,             -- Der Transporter muss so nah am Stapel stehen, um beladen zu werden
        blip = { Sprite = 478, Colour = 5, Scale = 0.9 },
    },

    -- Kisten: Prop, Trage-Animation und Position in der Hand
    Crate = {
        model = 'prop_cs_cardbox_01',
        height = 0.45,
        anim = { dict = 'anim@heists@box_carry@', clip = 'idle' },
        attach = {
            bone = 60309,
            pos = vector3(0.025, 0.08, 0.255),
            rot = vector3(-145.0, 290.0, 0.0),
        },
    },

    -- Anordnung der Kisten im Laderaum. Gefüllt wird zuerst die untere Lage (Reihe für Reihe vom
    -- Heck aus), danach die zweite Lage. Rows ist die Basisanzahl; bei mehr Kisten durch das
    -- Kistenlimit-Upgrade werden automatisch zusätzliche Reihen ergänzt. Spalten x Reihen x Lagen
    -- sollten mindestens MaxCratesPerOrder ergeben, sonst bleiben überzählige Kisten unsichtbar.
    -- Sitzen die Kisten schief oder schweben, stell Config.Debug = true, tippe /bnshop_cargotest
    -- und stell die Werte mit /bnshop_cargo live ein.
    Cargo = {
        Visible = true,            -- false = keine Kisten im Laderaum anzeigen
        Columns = 2,
        Rows = 3,
        Levels = 2,
        ColumnSpacing = 0.65,
        RowSpacing = 0.6,
        Floor = 0.55,              -- Höhe des Laderaumbodens über der Fahrzeugunterkante
        RearInset = 0.7,           -- Abstand der ersten Reihe vom Heck
        Offset = vector3(0.0, 0.0, 0.0),  -- Feinjustierung (seitlich, nach vorn, nach oben)
    },

    -- Wird nach dem Erstellen des Transporters aufgerufen (nur Client).
    -- Hier kannst du ein Schlüsselsystem anbinden, z. B.:
    --   exports['qs-vehiclekeys']:GiveKeys(plate, 'speedo')
    OnTruckSpawned = function(vehicle, plate)
    end,
}

-- -----------------------------------------------------------------------------
-- Shop-Upgrades
--   Jeder Eintrag ist eine eigene Verbesserung. Die Stufen werden pro Laden in der
--   Datenbank gespeichert und mit der Ladenkasse bezahlt. Leere Tabelle = keine Upgrades.
--
--   label       : Anzeigename im Menü
--   description : kurze Erklärung
--   stat        : Basiswert, der erhöht wird
--   amount      : Erhöhung pro Stufe
--   maxLevel    : maximale Stufe (0 = nicht ausbaubar)
--   basePrice   : Preis für Stufe 1
--   priceStep   : zusätzlicher Preis pro bereits gekaufter Stufe
--   order       : Sortierung im Menü
--
--   Mögliche stats: maxStock, maxCrates, maxOpenOrders, maxEmployees
-- -----------------------------------------------------------------------------
Config.Upgrades = {
    storage = {
        label = 'Lagerkapazität',
        description = 'Mehr Ware pro Artikel im Regal und im Lager.',
        stat = 'maxStock',
        amount = 50,
        maxLevel = 5,
        basePrice = 25000,
        priceStep = 15000,
        order = 1,
    },
    crates = {
        label = 'Kistenlimit',
        description = 'Mehr Kisten pro Lieferung. Der Laderaum wird automatisch erweitert.',
        stat = 'maxCrates',
        amount = 2,
        maxLevel = 2,
        basePrice = 30000,
        priceStep = 20000,
        order = 2,
    },
    orders = {
        label = 'Offene Bestellungen',
        description = 'Mehr Lieferungen können gleichzeitig offen sein.',
        stat = 'maxOpenOrders',
        amount = 1,
        maxLevel = 3,
        basePrice = 20000,
        priceStep = 15000,
        order = 3,
    },
    employees = {
        label = 'Mitarbeiterplätze',
        description = 'Mehr Mitarbeiter können im Laden arbeiten.',
        stat = 'maxEmployees',
        amount = 2,
        maxLevel = 3,
        basePrice = 35000,
        priceStep = 20000,
        order = 4,
    },
}

-- -----------------------------------------------------------------------------
-- Läden
--   id     : eindeutig, nur Kleinbuchstaben/Zahlen/Unterstrich (wird in der DB gespeichert)
--   label  : Name auf Karte und im Menü
--   kind   : Ladenart (Anzeige im Menü)
--   price  : Kaufpreis in Euro (wird vom Bankkonto abgebucht)
--   coords : Kassenposition (Bodenhöhe)
--   management : Verwaltungspunkt für Kasse, Preise, Großhandel usw.
--   delivery.storage : Lagerpunkt im Hinterzimmer (hier werden Kisten abgestellt und geholt)
--   delivery.shelves : Regalpunkte, an denen Kisten ins Regal geräumt werden
--
-- WICHTIG: Diese Punkte sind Pflicht und werden ausschließlich hier vom Server-Owner
-- eingestellt. Besitzer und Mitarbeiter können sie nicht im Menü ändern.
-- Die Koordinaten unten sind Startwerte/Platzhalter und müssen für jeden Laden an den
-- tatsächlichen Innenraum angepasst werden. Mit Config.Debug = true zeigt /bnshop_pos
-- die aktuelle Position als vector3 in der Konsole an.
-- -----------------------------------------------------------------------------
Config.Shops = {
    {
        id = 'laden1',
        label = 'Laden 1',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(25.7, -1347.3, 29.49),
        management = vector3(28.8143, -1339.6053, 29.4970),
        delivery = {
            storage = vector3(25.8671, -1339.2350, 29.4970),
            shelves = {
                vector3(27.4395, -1345.2698, 29.4970),
                vector3(29.1491, -1342.6608, 29.4970),
                vector3(25.7045, -1345.6547, 29.4970),
                vector3(33.7061, -1346.8761, 29.4970),
            },
        },
    },
    {
        id = 'laden2',
        label = 'Laden 2',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(-3038.71, 585.9, 7.9),
        management = vector3(-3047.6729, 586.3185, 7.9089),
        delivery = {
            storage = vector3(-3047.1028, 583.4120, 7.9089),
            shelves = {
                vector3(-3041.0791, 585.1971, 7.9089),
                vector3(-3041.9421, 586.6522, 7.9089),
            },
        },
    },
    {
        id = 'laden3',
        label = 'Laden 3',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(-3241.47, 1001.14, 12.83),
        management = vector3(-3249.4763, 1005.5448, 12.8307),
        delivery = {
            storage = vector3(-3250.1746, 1002.0741, 12.8307),
            shelves = {
                vector3(-3244.1462, 1001.4252, 12.8307),
                vector3(-3244.0806, 1002.9405, 12.8307),
            },
        },
    },
    {
        id = 'laden4',
        label = 'Laden 4',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(1728.66, 6414.16, 35.03),
        management = vector3(1728.66, 6412.16, 35.03),
        delivery = {
            storage = vector3(1730.66, 6414.16, 35.03),
            shelves = {
                vector3(1726.66, 6414.16, 35.03),
                vector3(1728.66, 6416.16, 35.03),
            },
        },
    },
    {
        id = 'laden5',
        label = 'Laden 5',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(1697.99, 4924.4, 42.06),
        management = vector3(1735.3308, 6420.1045, 35.0372),
        delivery = {
            storage = vector3(1732.7461, 6421.7031, 35.0372),
            shelves = {
                vector3(1730.0175, 6416.6772, 35.0372),
                vector3(1731.3425, 6415.8052, 35.0372),
            },
        },
    },
    {
        id = 'laden6',
        label = 'Laden 6',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(1961.48, 3739.96, 32.34),
        management = vector3(1960.5697, 3749.0078, 32.3437),
        delivery = {
            storage = vector3(1957.3694, 3747.7258, 32.3437),
            shelves = {
                vector3(1960.2358, 3742.4719, 32.3437),
                vector3(1961.4631, 3743.3254, 32.3437),
            },
        },
    },
    {
        id = 'laden7',
        label = 'Laden 7',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(547.79, 2671.79, 42.15),
        management = vector3(545.0354, 2663.1672, 42.1565),
        delivery = {
            storage = vector3(548.6772, 2663.2075, 42.1565),
            shelves = {
                vector3(548.0456, 2668.7729, 42.1565),
                vector3(546.6810, 2668.8809, 42.1565),
            },
        },
    },
    {
        id = 'laden8',
        label = 'Laden 8',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(2679.25, 3280.12, 55.24),
        management = vector3(2673.8752, 3287.1636, 55.2411),
        delivery = {
            storage = vector3(2671.5825, 3284.6187, 55.2411),
            shelves = {
                vector3(2676.7463, 3281.7651, 55.2411),
                vector3(2677.4741, 3282.8979, 55.2411),
            },
        },
    },
    {
        id = 'laden9',
        label = 'Laden 9',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(2557.94, 382.05, 108.62),
        management = vector3(2549.6746, 385.7226, 108.6229),
        delivery = {
            storage = vector3(2549.3057, 382.9247, 108.6229),
            shelves = {
                vector3(2554.9685, 382.2925, 108.6229),
                vector3(2555.1228, 383.6162, 108.6229),
            },
        },
    },
    {
        id = 'laden10',
        label = 'Laden 10',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(373.55, 325.56, 103.56),
        management = vector3(378.8878, 332.7842, 103.5664),
        delivery = {
            storage = vector3(375.9015, 334.0986, 103.5664),
            shelves = {
                vector3(374.4383, 328.3073, 103.5664),
                vector3(375.7362, 327.8521, 103.5664),
            },
        },
    },
    {
        id = 'laden11',
        label = 'Laden 11',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(-48.0818, -1757.5238, 29.421),
        management = vector3(-44.0022, -1749.3890, 29.4210),
        delivery = {
            storage = vector3(-40.9138, -1751.3263, 29.4210),
            shelves = {
                vector3(-52.2681, -1753.3356, 29.4210),
                vector3(-53.5670, -1747.4780, 29.4210),
            },
        },
    },
    {
        id = 'laden12',
        label = 'Laden 12',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(-707.4124, -914.4107, 19.2156),
        management = vector3(-709.1709, -905.0799, 19.2156),
        delivery = {
            storage = vector3(-705.8414, -905.1878, 19.2156),
            shelves = {
                vector3(-713.1399, -913.4451, 19.2156),
                vector3(-718.0846, -910.2463, 19.2156),
            },
        },
    },
    {
        id = 'laden13',
        label = 'Laden 13',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(1163.6289, -323.7743, 69.205),
        management = vector3(1160.0468, -314.7791, 69.2051),
        delivery = {
            storage = vector3(1163.4293, -314.3412, 69.2051),
            shelves = {
                vector3(1157.5281, -324.1587, 69.2051),
                vector3(1152.2935, -321.4135, 69.2051),
            },
        },
    },
    {
        id = 'laden14',
        label = 'Laden 14',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(1135.808, -982.281, 46.415),
        management = vector3(1127.0208, -980.6219, 45.4157),
        delivery = {
            storage = vector3(1133.3362, -984.6442, 46.4158),
            shelves = {
                vector3(1138.7992, -984.2980, 46.4158),
                vector3(1138.3074, -978.5768, 46.4158),
            },
        },
    },
    {
        id = 'laden15',
        label = 'Laden 15',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(-1222.915, -906.983, 12.326),
        management = vector3(-1220.5846, -915.6224, 11.3263),
        delivery = {
            storage = vector3(-1219.9386, -908.3032, 12.3263),
            shelves = {
                vector3(-1227.0579, -906.3112, 12.3263),
                vector3(-1222.5936, -903.2625, 12.3263),
            },
        },
    },
    {
        id = 'laden16',
        label = 'Laden 16',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(-1487.553, -379.107, 40.163),
        management = vector3(-1479.3605, -375.2499, 39.1633),
        delivery = {
            storage = vector3(-1486.8734, -376.0623, 40.1634),
            shelves = {
                vector3(-1487.2938, -383.2259, 40.1634),
                vector3(-1491.1511, -379.4729, 40.1634),
            },
        },
    },
    {
        id = 'laden17',
        label = 'Laden 17',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(-2968.243, 390.91, 15.043),
        management = vector3(-2959.5713, 387.3256, 14.0433),
        delivery = {
            storage = vector3(-2965.1685, 392.4264, 15.0433),
            shelves = {
                vector3(-2970.4885, 393.5919, 15.0433),
                vector3(-2971.1538, 387.8855, 15.0433),
            },
        },
    },
    {
        id = 'laden18',
        label = 'Laden 18',
        kind = 'Laden',
        price = 10000000,
        coords = vector3(1166.024, 2708.93, 38.157),
        management = vector3(1168.7911, 2717.6475, 37.1576),
        delivery = {
            storage = vector3(1164.4131, 2712.0396, 38.1577),
            shelves = {
                vector3(1169.0892, 2706.3362, 38.1577),
                vector3(1163.7006, 2706.4707, 38.1577),
            },
        },
    },
}

-- -----------------------------------------------------------------------------
-- Pflichtpunkte prüfen: Bei fehlenden Einträgen startet der Server nicht.
for _, shop in ipairs(Config.Shops) do
    local missing = {}

    if not shop.management then
        missing[#missing + 1] = 'management'
    end
    if not shop.delivery or not shop.delivery.storage then
        missing[#missing + 1] = 'delivery.storage'
    end
    if not shop.delivery or not shop.delivery.shelves or #shop.delivery.shelves == 0 then
        missing[#missing + 1] = 'delivery.shelves'
    end

    if #missing > 0 and IsDuplicityVersion and IsDuplicityVersion() then
        error(('[bn_shop] Bei "%s" fehlen die Pflichtpunkte: %s'):format(shop.id, table.concat(missing, ', ')))
    end
end

-- -----------------------------------------------------------------------------
-- Großhandelskatalog
--   item      : Name des Inventar-Items (muss existieren, sonst wird der Eintrag beim Start übersprungen)
--   label     : Anzeigename
--   category  : Kategorie im Menü
--   wholesale : Einkaufspreis pro Stück (wird aus der Ladenkasse bezahlt)
--   suggested : empfohlener Verkaufspreis (Startpreis, brutto)
--   vat       : MwSt.-Satz in Prozent (7 = Lebensmittel zum Mitnehmen, Zeitungen; 19 = Regelsatz)
--   icon      : Emoji, falls das Inventar kein Bild für das Item hat
-- -----------------------------------------------------------------------------
Config.Catalog = {
    -- Getränke
    { item = 'water',           label = 'Mineralwasser 0,5 l',    category = 'Getränke',  wholesale = 1,    suggested = 2,    vat = 19 },
    { item = 'icetea',          label = 'Eistee 0,5 l',           category = 'Getränke',  wholesale = 1,    suggested = 3,    vat = 19 },
    { item = 'power_adered',    label = 'Powerade Red 0,5 l',     category = 'Getränke',  wholesale = 2,    suggested = 4,    vat = 19 },
    { item = 'power_adeblue',   label = 'Powerade Blue 0,5 l',    category = 'Getränke',  wholesale = 2,    suggested = 4,    vat = 19 },
    { item = 'power_adeyellow', label = 'Powerade Yellow 0,5 l',  category = 'Getränke',  wholesale = 2,    suggested = 4,    vat = 19 },
    { item = 'slush',           label = 'Slush Ice',              category = 'Getränke',  wholesale = 1,    suggested = 2,    vat = 19 },
    { item = 'hot_bull',        label = 'Hot Bull Energy',        category = 'Getränke',  wholesale = 1,    suggested = 3,    vat = 19 },

    -- Alkohol
    { item = 'beer',            label = 'Bier 0,5 l',             category = 'Alkohol',   wholesale = 18,   suggested = 30,   vat = 19 },
    { item = 'rum',             label = 'Rum 0,7 l',              category = 'Alkohol',   wholesale = 18,   suggested = 30,   vat = 19 },
    { item = 'vodka',           label = 'Wodka 0,7 l',            category = 'Alkohol',   wholesale = 60,   suggested = 100,  vat = 19 },
    { item = 'whiskey',         label = 'Whiskey 0,7 l',          category = 'Alkohol',   wholesale = 60,   suggested = 100,  vat = 19 },
    { item = 'wine',            label = 'Wein 0,75 l',            category = 'Alkohol',   wholesale = 30,   suggested = 50,   vat = 19 },

    -- Snacks
    { item = 'bigdoublecheese', label = 'Big Double Cheese Burger', category = 'Snacks',  wholesale = 4,    suggested = 7,    vat = 7 },
    { item = 'bigcrispybbq',    label = 'Big Crispy BBQ Burger',  category = 'Snacks',    wholesale = 6,    suggested = 10,   vat = 7 },
    { item = 'bigchickensupreme', label = 'Big Chicken Supreme',  category = 'Snacks',    wholesale = 5,    suggested = 9,    vat = 7 },
    { item = 'hotdog',          label = 'Hot Dog',                category = 'Snacks',    wholesale = 9,    suggested = 15,   vat = 7 },

    -- Technik
    { item = 'phone',           label = 'Handy',                  category = 'Technik',   wholesale = 900,  suggested = 1500, vat = 19 },
    { item = 'radio',           label = 'Funkgerät',              category = 'Technik',   wholesale = 900,  suggested = 1500, vat = 19 },

    -- Taschen
    { item = 'aktentasche',     label = 'Aktentasche',            category = 'Taschen',   wholesale = 450,  suggested = 750,  vat = 19 },
    { item = 'outfit_bag',      label = 'Outfit-Tasche',          category = 'Taschen',   wholesale = 60,   suggested = 100,  vat = 19 },

    -- Dokumente
    { item = 'paper_blank',     label = 'Blankopapier',           category = 'Dokumente', wholesale = 1,    suggested = 1,    vat = 7 },
    { item = 'document',        label = 'Dokument',               category = 'Dokumente', wholesale = 1,    suggested = 1,    vat = 7 },

    -- Werkzeug
    { item = 'lockpick',        label = 'Dietrich',               category = 'Werkzeug',  wholesale = 6,    suggested = 10,   vat = 19 },
    { item = 'fixkit',          label = 'Reparaturkit',           category = 'Werkzeug',  wholesale = 2100, suggested = 3500, vat = 19 },
}

-- -----------------------------------------------------------------------------
-- Texte (Deutsch)
-- -----------------------------------------------------------------------------
Config.Lang = {
    -- Allgemein
    not_ready          = 'Das Shop-System startet noch. Versuch es in ein paar Sekunden erneut.',
    busy               = 'Einen Moment bitte, deine letzte Aktion läuft noch.',
    invalid_request    = 'Ungültige Anfrage.',
    internal_error     = 'Interner Fehler. Bitte melde das dem Serverteam.',
    shop_unknown       = 'Diesen Laden gibt es nicht.',
    shop_not_owned     = 'Dieser Laden ist gerade nicht in Betrieb.',
    shop_already_owned = 'Dieser Laden gehört bereits jemand anderem.',
    too_far            = 'Du bist zu weit von der Kasse entfernt.',
    no_permission      = 'Dafür fehlt dir die Berechtigung in diesem Laden.',

    -- Ladenkauf und Ladenverkauf
    limit_reached      = 'Du besitzt bereits die maximale Anzahl an Läden (%d).',
    not_enough_bank    = 'Auf deinem Konto fehlen noch %s.',
    shop_bought        = 'Glückwunsch! Du hast "%s" für %s übernommen.',
    shop_sold          = 'Laden verkauft. %s wurden deinem Konto gutgeschrieben.',

    -- Einkauf
    payment_disabled   = 'Diese Zahlungsart wird hier nicht angeboten.',
    cart_empty         = 'Dein Warenkorb ist leer.',
    item_unavailable   = '"%s" ist in diesem Laden nicht verfügbar.',
    max_buy            = 'Du kannst höchstens %d Stück von "%s" auf einmal kaufen.',
    not_enough_stock   = 'Von "%s" sind nur noch %d Stück da.',
    card_minimum       = 'Kartenzahlung ist erst ab %s möglich.',
    not_enough_money   = 'Dir fehlen %s für diesen Einkauf.',
    cannot_carry       = 'Du kannst "%s" nicht mehr tragen. Mach Platz in deinem Inventar.',
    cannot_carry_all   = 'Du kannst nicht alles tragen. Der Einkauf wurde abgebrochen und dein Geld zurückgebucht.',
    payment_failed     = 'Die Zahlung ist fehlgeschlagen.',
    purchase_ok        = 'Zahlung über %s per %s erfolgreich. Danke für deinen Einkauf!',
    method_cash        = 'Bargeld',
    method_card        = 'Karte',

    -- Kasse
    invalid_amount     = 'Bitte gib einen gültigen Betrag in ganzen Euro ein.',
    not_enough_cash    = 'So viel Bargeld hast du nicht dabei.',
    deposit_ok         = '%s in die Ladenkasse eingezahlt.',
    withdraw_ok        = '%s aus der Ladenkasse entnommen.',
    till_low           = 'In der Ladenkasse fehlen %s.',
    cannot_carry_cash  = 'Du kannst das Bargeld nicht tragen.',

    -- Preise und Großhandel
    price_range        = 'Der Preis muss zwischen %s und %s liegen.',
    price_set          = 'Neuer Preis für "%s": %s.',
    max_order          = 'Pro Bestellung sind höchstens %d Stück von "%s" erlaubt.',
    stock_full         = 'Das Lager fasst von "%s" höchstens %d Stück.',
    order_ok           = 'Bestellung geliefert. %s wurden aus der Kasse abgebucht.',

    -- Mitarbeiter
    invalid_identifier = 'Bitte gib einen gültigen Identifier oder eine Server-ID ein.',
    player_offline     = 'Zu dieser Server-ID ist kein Spieler online.',
    identifier_unknown = 'Zu diesem Identifier gibt es keinen Spieler in der Datenbank.',
    is_owner           = 'Der Inhaber kann nicht als Mitarbeiter eingestellt werden.',
    already_employee   = 'Diese Person arbeitet bereits hier.',
    staff_full         = 'Mehr als %d Mitarbeiter sind nicht möglich.',
    hired              = '%s wurde eingestellt.',
    hired_notify       = 'Du arbeitest jetzt bei "%s".',
    not_employee       = 'Diese Person arbeitet nicht in deinem Laden.',
    fired              = '%s wurde entlassen.',
    fired_notify       = 'Du arbeitest nicht mehr bei "%s".',

    -- Shop-Upgrades
    upgrade_unknown    = 'Diese Verbesserung ist nicht verfügbar.',
    upgrade_maxed      = '%s ist bereits voll ausgebaut.',
    upgrade_bought     = '%s wurde auf Stufe %d von %d verbessert.',

    -- Umbenennen
    invalid_name       = 'Der Name muss %d bis %d Zeichen lang sein und darf kein ~ < > " ` ^ oder \\ enthalten.',
    name_unchanged     = 'So heißt dein Laden bereits.',
    renamed            = 'Dein Laden heißt jetzt "%s".',

    -- Bestellungen und Lieferungen
    delivery_disabled  = 'Lieferungen sind auf diesem Server abgeschaltet.',
    too_many_crates    = 'Eine Bestellung darf höchstens %d Kisten umfassen. Bestelle weniger oder teile sie auf.',
    too_many_orders    = 'Es dürfen höchstens %d Lieferungen gleichzeitig offen sein.',
    order_placed       = 'Bestellung bezahlt: %d Kisten warten beim Großhandel. Starte die Lieferung im Tab "Lieferungen".',
    order_unknown      = 'Diese Bestellung gibt es nicht mehr.',
    order_active       = 'Diese Lieferung ist gerade unterwegs.',
    order_cancelled    = 'Bestellung storniert. %s wurden der Kasse gutgeschrieben.',
    job_running        = 'Du bist schon mit einer Lieferung oder einer Kiste beschäftigt.',
    job_started        = 'Lieferung gestartet: %d Kisten. Dein Transporter steht in der Nähe des Ladens.',
    no_job             = 'Du hast gerade keine aktive Lieferung.',
    truck_not_found    = 'Der Transporter wurde noch nicht gefunden. Versuch es gleich noch einmal.',
    already_carrying   = 'Du trägst schon eine Kiste.',
    not_carrying       = 'Du trägst keine Kiste.',
    nothing_to_take    = 'Hier liegt nichts mehr zum Mitnehmen.',
    wrong_place        = 'Das ist nicht der richtige Ort dafür.',
    truck_far          = 'Der Transporter ist zu weit weg.',
    truck_not_depot    = 'Parke den Transporter in der Nähe des Großhandels.',
    truck_not_shop     = 'Parke den Transporter in der Nähe des Ladens.',
    not_all_loaded     = 'Es sind noch nicht alle Kisten verladen.',
    stored_backroom    = 'Kiste im Lager abgestellt (%d von %d).',
    stored_shelf       = 'Kiste ins Regal geräumt (%d von %d).',
    delivery_done      = 'Lieferung abgeschlossen. Der Transporter wird gleich abgeholt.',
    job_aborted        = 'Die Lieferung wurde abgebrochen. Die Ware wartet weiter beim Großhandel.',

    -- Lager und Regale
    not_at_storage     = 'Du musst im Lager stehen, um eine Kiste zu holen.',
    backroom_empty     = 'Von "%s" liegt nichts mehr im Lager.',
    shelf_full         = 'Das Regal ist voll: Von "%s" passen höchstens %d Stück hinein.',
    shelf_far          = 'Stell dich direkt vor ein Regal.',
    crate_taken        = 'Du hast eine Kiste mit %d x %s. Bring sie zu einem Regal.',
    shelved            = '%d x %s ins Regal geräumt.',

    -- Admin-Befehl
    admin_usage        = 'Benutzung: /bnshop_free <Laden-ID>',
    admin_not_owned    = 'Dieser Laden hat keinen Besitzer.',
    admin_freed        = 'Laden "%s" wurde freigegeben.',

    -- Client
    help_free          = '~INPUT_CONTEXT~ "%s" betreten (zu verkaufen)',
    help_management    = '~INPUT_CONTEXT~ "%s" verwalten',
    help_storage       = '~INPUT_CONTEXT~ Lager von "%s" öffnen',
    help_take          = '~INPUT_CONTEXT~ Kiste vom Stapel nehmen',
    help_load          = '~INPUT_CONTEXT~ Kiste in den Transporter laden',
    help_unload        = '~INPUT_CONTEXT~ Kiste aus dem Transporter nehmen',
    help_store         = '~INPUT_CONTEXT~ Kiste im Lager abstellen',
    help_shelf         = '~INPUT_CONTEXT~ Kiste ins Regal räumen',
    hud_title          = 'Lieferung für %s',
    hud_title_shelf    = 'Regale auffüllen',
    step_truck         = 'Steig in den Transporter',
    step_depot         = 'Fahre zum %s',
    step_load          = 'Lade die Kisten hinten in den Transporter',
    step_shop          = 'Fahre zu %s',
    step_unload        = 'Hol die Kisten hinten aus dem Transporter und bring sie ins Lager',
    step_shelf         = 'Bring die Kiste (%d x %s) zu einem Regal',
    hint_carry         = 'X: Kiste zurücklegen',
    hint_cancel        = '/lieferung_abbrechen: Lieferung abbrechen',
    progress_take      = 'Kiste nehmen',
    progress_load      = 'Kiste verladen',
    progress_unload    = 'Kiste ausladen',
    progress_store     = 'Kiste abstellen',
    progress_shelf     = 'Regal einräumen',
    truck_lost         = 'Der Transporter ist weg oder zerstört. Die Lieferung wurde abgebrochen.',
    truck_name         = 'Lieferwagen',
    depot_pos_copied   = 'Position in die Konsole (F8) geschrieben.',
    help_open          = '~INPUT_CONTEXT~ "%s" betreten',
    blip_free          = '%s (zu verkaufen)',
}

-- -----------------------------------------------------------------------------
-- Hilfsfunktionen (Client und Server)
-- -----------------------------------------------------------------------------

-- Text aus Config.Lang holen und mit string.format befüllen
function L(key, ...)
    local text = Config.Lang[key] or key
    if select('#', ...) > 0 then
        local ok, result = pcall(string.format, text, ...)
        if ok then
            return result
        end
    end
    return text
end

-- Betrag im deutschen Format: 1.234,56 €
function FormatEuro(amount)
    amount = tonumber(amount) or 0
    local negative = amount < 0
    amount = math.abs(amount)

    local whole = math.floor(amount)
    local cents = math.floor((amount - whole) * 100 + 0.5)
    if cents >= 100 then
        whole = whole + 1
        cents = cents - 100
    end

    local digits = tostring(whole):reverse():gsub('(%d%d%d)', '%1.'):reverse()
    digits = digits:gsub('^%.', '')

    return string.format('%s%s,%02d €', negative and '-' or '', digits, cents)
end
