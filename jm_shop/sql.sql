-- =============================================================================
--  bn_shop | sql.sql
--  Einmalig in die Datenbank importieren (z. B. über HeidiSQL oder phpMyAdmin).
--
--  Hast du bn_shop schon in der ersten Version importiert? Dann führst du den Befehl
--  im Abschnitt "Update von Version 1" ganz unten einmal aus. Alles andere kannst du
--  unverändert erneut importieren, bestehende Tabellen bleiben erhalten.
-- =============================================================================

-- Gekaufte Läden. Ein Eintrag existiert nur, solange der Laden einen Besitzer hat.
CREATE TABLE IF NOT EXISTS `bn_shops` (
    `id`            VARCHAR(64)   NOT NULL,                    -- Laden-ID aus der config.lua
    `owner`         VARCHAR(80)   NOT NULL,                    -- Identifier des Besitzers (z. B. license, citizenid, char:<id>)
    `owner_name`    VARCHAR(100)  NOT NULL DEFAULT '',         -- Anzeigename des Besitzers
    `custom_name`   VARCHAR(80)   NULL DEFAULT NULL,           -- vom Besitzer vergebener Ladenname
    `balance`       BIGINT        NOT NULL DEFAULT 0,          -- Ladenkasse in Euro
    `revenue_total` BIGINT        NOT NULL DEFAULT 0,          -- Gesamtumsatz (brutto) in Euro
    `vat_total`     DECIMAL(14,2) NOT NULL DEFAULT 0.00,       -- darin enthaltene MwSt.
    `purchased_at`  TIMESTAMP     NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    KEY `idx_bn_shops_owner` (`owner`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Regalbestand und aktueller Verkaufspreis (brutto) je Laden und Artikel.
CREATE TABLE IF NOT EXISTS `bn_shop_stock` (
    `shop_id` VARCHAR(64) NOT NULL,
    `item`    VARCHAR(64) NOT NULL,
    `amount`  INT         NOT NULL DEFAULT 0,
    `price`   INT         NOT NULL DEFAULT 1,
    PRIMARY KEY (`shop_id`, `item`),
    CONSTRAINT `fk_bn_shop_stock_shop`
        FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`)
        ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Lager im Hinterzimmer: gelieferte Ware, die noch nicht im Regal steht.
CREATE TABLE IF NOT EXISTS `bn_shop_backroom` (
    `shop_id` VARCHAR(64) NOT NULL,
    `item`    VARCHAR(64) NOT NULL,
    `amount`  INT         NOT NULL DEFAULT 0,
    PRIMARY KEY (`shop_id`, `item`),
    CONSTRAINT `fk_bn_shop_backroom_shop`
        FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`)
        ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Bezahlte Bestellungen, deren Ware noch beim Großhandel abgeholt werden muss.
-- `crates` enthält die noch offenen Kisten als JSON, z. B. [{"item":"bier","qty":20}].
CREATE TABLE IF NOT EXISTS `bn_shop_orders` (
    `id`         INT          NOT NULL AUTO_INCREMENT,
    `shop_id`    VARCHAR(64)  NOT NULL,
    `crates`     LONGTEXT     NOT NULL,
    `units`      INT          NOT NULL DEFAULT 0,              -- Stückzahl der ganzen Bestellung
    `cost`       INT          NOT NULL DEFAULT 0,              -- bezahlter Betrag in Euro
    `created_by` VARCHAR(100) NOT NULL DEFAULT '',
    `created_at` TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    KEY `idx_bn_shop_orders_shop` (`shop_id`),
    CONSTRAINT `fk_bn_shop_orders_shop`
        FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`)
        ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Mitarbeiter je Laden.
CREATE TABLE IF NOT EXISTS `bn_shop_employees` (
    `shop_id`    VARCHAR(64)  NOT NULL,
    `identifier` VARCHAR(80)  NOT NULL,
    `name`       VARCHAR(100) NOT NULL DEFAULT '',
    `hired_at`   TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`shop_id`, `identifier`),
    KEY `idx_bn_shop_employees_identifier` (`identifier`),
    CONSTRAINT `fk_bn_shop_employees_shop`
        FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`)
        ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Gekaufte Shop-Upgrades je Laden. Fehlt eine Zeile, ist die Verbesserung auf Stufe 0.
CREATE TABLE IF NOT EXISTS `bn_shop_upgrades` (
    `shop_id`     VARCHAR(64) NOT NULL,
    `upgrade_key` VARCHAR(32) NOT NULL,
    `level`       INT         NOT NULL DEFAULT 0,
    PRIMARY KEY (`shop_id`, `upgrade_key`),
    CONSTRAINT `fk_bn_shop_upgrades_shop`
        FOREIGN KEY (`shop_id`) REFERENCES `bn_shops` (`id`)
        ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- Update von Version 1 (nur nötig, wenn `bn_shops` schon ohne `custom_name` existiert)
-- Zeile entkommentieren und einmal ausführen:
-- -----------------------------------------------------------------------------
-- ALTER TABLE `bn_shops` ADD COLUMN `custom_name` VARCHAR(80) NULL DEFAULT NULL AFTER `owner_name`;
