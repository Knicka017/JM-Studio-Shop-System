fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'jm_shop'
author 'JM Studios'
description 'Player-Owned Shop-System'
version '2.1.0'

dependencies {
}

shared_scripts {
    'config.lua'
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/bridge.lua',
    'server/main.lua',
    'server/delivery.lua',
    'server/customers.lua'
}

client_scripts {
    'main/bridge.lua',
    'main/main.lua',
    'main/delivery.lua'
}

ui_page 'html/index.html'

files {
    'html/index.html',
    'html/style.css',
    'html/script.js'
}

escrow_ignore {
    'config.lua',
    'sql.sql'
}
