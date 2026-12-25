/* =============================================================================
   bn_shop | html/script.js
   Vanilla-JS ohne Abhängigkeiten.
   Ansichten: Laden kaufen, Verkauf (Kunden), Kasse, Preise, Großhandel, Mitarbeiter.
   Alle Beträge sind ganze Euro. Preise sind Bruttopreise inklusive MwSt.
   ========================================================================== */
'use strict';

const RESOURCE = typeof GetParentResourceName === 'function' ? GetParentResourceName() : 'bn_shop';

/* ---------- Helfer ---------- */
const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => Array.from(root.querySelectorAll(selector));

const euroFormat = new Intl.NumberFormat('de-DE', { style: 'currency', currency: 'EUR' });
const numberFormat = new Intl.NumberFormat('de-DE');
const money = (value) => euroFormat.format(Number(value) || 0);
const round2 = (value) => Math.round(value * 100) / 100;
const clamp = (value, min, max) => Math.min(Math.max(value, min), max);

const esc = (value) =>
    String(value ?? '').replace(/[&<>"']/g, (ch) => ({
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        '"': '&quot;',
        "'": '&#39;',
    }[ch]));

const normalize = (value) =>
    String(value ?? '')
        .toLowerCase()
        .normalize('NFD')
        .replace(/[\u0300-\u036f]/g, '');

const initials = (name) =>
    String(name || '?')
        .split(/\s+/)
        .filter(Boolean)
        .slice(0, 2)
        .map((part) => part[0].toUpperCase())
        .join('');

/* ---------- Zustand ---------- */
const state = {
    data: null,
    tab: 'shop',
    category: 'Alle',
    search: '',
    method: 'cash',
    cart: {},     // Verkauf: Artikel -> Menge
    order: {},    // Großhandel: Artikel -> Menge
    busy: false,
};

const TAB_DEFS = [
    { id: 'shop', label: 'Shop', visible: (d) => Boolean(d && d.isShopMenu) },
    { id: 'buy', label: 'Shop Kaufen', visible: (d) => Boolean(d && !d.owned && (d.npc || d.forSale)) },
    { id: 'storage', label: 'Lager', visible: (d) => Boolean(d && d.owned && d.isStorageMenu) },
    { id: 'cash', label: 'Kasse', visible: (d) => Boolean(d && d.owned && d.isManagementMenu && d.perms) },
    { id: 'prices', label: 'Preise', visible: (d) => Boolean(d && d.owned && d.isManagementMenu && d.perms && d.perms.prices) },
    { id: 'wholesale', label: 'Großhandel', visible: (d) => Boolean(d && d.owned && d.isManagementMenu && d.perms && d.perms.wholesale) },
    { id: 'deliveries', label: 'Lieferungen', visible: (d) => Boolean(d && d.owned && d.isManagementMenu && d.perms && d.perms.deliveries && d.delivery && d.delivery.enabled) },
    { id: 'staff', label: 'Mitarbeiter', visible: (d) => Boolean(d && d.owned && d.isManagementMenu && d.perms && d.perms.employees) },
    { id: 'upgrades', label: 'Upgrades', visible: (d) => Boolean(d && d.owned && d.isManagementMenu && d.perms && d.perms.upgrades && Array.isArray(d.upgrades) && d.upgrades.length > 0) },
    { id: 'settings', label: 'Management', visible: (d) => Boolean(d && d.owned && d.isManagementMenu && d.perms && (d.perms.rename || d.perms.sell)) },
];

/* ---------- Kommunikation mit dem Client-Script ---------- */
async function post(endpoint, body = {}) {
    try {
        const response = await fetch(`https://${RESOURCE}/${endpoint}`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json; charset=UTF-8' },
            body: JSON.stringify(body),
        });
        return await response.json();
    } catch (error) {
        return { ok: false, msg: 'Keine Verbindung zum Server. Versuch es gleich noch einmal.' };
    }
}

async function act(name, params = {}, { rerender = true } = {}) {
    if (state.busy) {
        return null;
    }
    state.busy = true;
    document.body.classList.add('busy');

    const result = await post('action', { name, params });

    state.busy = false;
    document.body.classList.remove('busy');

    if (!result) {
        return null;
    }
    if (result.msg) {
        toast(result.msg, result.ok ? 'ok' : 'err');
    }
    if (result.close) {
        hideUi();
        post('close');
        return result;
    }
    if (result.data) {
        applyData(result.data, rerender);
    }
    return result;
}

/* ---------- Hinweise und Dialoge ---------- */
let modalResolve = null;

function toast(message, type = 'info') {
    const element = document.createElement('div');
    element.className = `toast ${type}`;
    element.textContent = message;
    $('#toasts').appendChild(element);
    setTimeout(() => element.classList.add('leave'), 3800);
    setTimeout(() => element.remove(), 4300);
}

function modalOpen() {
    return $('#modal-root').childElementCount > 0;
}

function openModal(html, extraClass = '') {
    $('#modal-root').innerHTML = `<div class="modal-backdrop"><div class="modal ${extraClass}">${html}</div></div>`;
}

function closeModal(result = false) {
    const root = $('#modal-root');
    root.innerHTML = '';
    root.onclick = null;
    if (modalResolve) {
        const resolve = modalResolve;
        modalResolve = null;
        resolve(result);
    }
}

function confirmDialog({ title, text, confirm = 'Bestätigen', danger = false }) {
    return new Promise((resolve) => {
        modalResolve = resolve;
        openModal(`
            <h3>${esc(title)}</h3>
            <p class="modal-text">${esc(text)}</p>
            <div class="modal-actions">
                <button class="btn ghost" type="button" data-m="cancel">Abbrechen</button>
                <button class="btn ${danger ? 'danger' : 'primary'}" type="button" data-m="ok">${esc(confirm)}</button>
            </div>`);
        $('#modal-root').onclick = (event) => {
            const button = event.target.closest('[data-m]');
            if (button) {
                closeModal(button.dataset.m === 'ok');
            } else if (event.target.classList.contains('modal-backdrop')) {
                closeModal(false);
            }
        };
    });
}

function showReceipt(receipt) {
    if (!receipt) {
        return;
    }

    const lines = receipt.lines
        .map((line) => `
            <tr>
                <td>${line.qty} x ${esc(line.label)}<br><span style="opacity:.65">${line.qty > 1 ? `je ${money(line.price)}` : ''}</span></td>
                <td class="r">${money(line.total)}</td>
            </tr>`)
        .join('');

    const vatRows = receipt.rates
        .map((rate) => `
            <tr>
                <td>MwSt. ${rate.rate} % auf ${money(rate.net)}</td>
                <td class="r">${money(rate.vat)}</td>
            </tr>`)
        .join('');

    openModal(`
        <div class="receipt">
            <div class="receipt-head">
                <strong>${esc(receipt.shop)}</strong>
                <span>Vielen Dank für Ihren Einkauf!</span>
            </div>
            <table class="receipt-table">${lines}</table>
            <table class="receipt-table">
                <tr><td>Netto</td><td class="r">${money(receipt.net)}</td></tr>
                ${vatRows}
                <tr class="sum"><td>Summe</td><td class="r">${money(receipt.total)}</td></tr>
                <tr><td>Gezahlt per ${receipt.method === 'cash' ? 'Bargeld' : 'Karte'}</td><td class="r">${money(receipt.total)}</td></tr>
            </table>
            <div class="receipt-foot">${esc(receipt.date)}</div>
            <button class="btn primary receipt-close" type="button" data-m="ok" style="background:var(--ink);color:var(--paper)">Schließen</button>
        </div>`, 'bon');

    $('#modal-root').onclick = (event) => {
        if (event.target.closest('[data-m]') || event.target.classList.contains('modal-backdrop')) {
            closeModal(true);
        }
    };
}

/* ---------- Öffnen, Schließen, Daten übernehmen ---------- */
function openUi(data, tab) {
    state.tab = tab || 'shop';
    state.category = 'Alle';
    state.search = '';
    state.cart = {};
    state.order = {};
    state.method = data.settings.cashEnabled ? 'cash' : 'card';
    $('#app').classList.remove('hidden');
    applyData(data);
}

function hideUi() {
    closeModal(false);
    $('#app').classList.add('hidden');
    state.data = null;
}

function closeUi() {
    hideUi();
    post('close');
}

function orderLimit(item) {
    const settings = state.data.settings;
    return Math.max(0, Math.min(settings.maxOrder, settings.maxStock - item.inStock));
}

let itemImages = false;

function applyData(data, rerender = true) {
    state.data = data;
    if (Object.prototype.hasOwnProperty.call(data, 'inventory')) {
        itemImages = data.inventory === 'ox_inventory';
    }

    if (data.stock) {
        for (const [name, qty] of Object.entries(state.cart)) {
            const item = data.stock.find((entry) => entry.item === name);
            const limit = item ? Math.min(item.amount, data.settings.maxBuy) : 0;
            if (limit <= 0) {
                delete state.cart[name];
            } else if (qty > limit) {
                state.cart[name] = limit;
            }
        }
    }

    if (data.catalog) {
        for (const [name, qty] of Object.entries(state.order)) {
            const item = data.catalog.find((entry) => entry.item === name);
            const limit = item ? orderLimit(item) : 0;
            if (limit <= 0) {
                delete state.order[name];
            } else if (qty > limit) {
                state.order[name] = limit;
            }
        }
    }

    if (rerender) {
        render();
    } else {
        updateHeader();
    }
}

/* ---------- Kopfzeile ---------- */
function visibleTabs() {
    const d = state.data;
    if (!d) {
        return [];
    }
    return TAB_DEFS.filter((tab) => tab.visible(d));
}

function updateHeader() {
    const d = state.data;
    if (!d) {
        return;
    }

    $('#shop-name').textContent = d.label;

    const status = $('#shop-status');
    status.textContent = d.owned ? 'Geöffnet' : 'Zu verkaufen';
    status.classList.toggle('free', !d.owned);

    let meta = `${d.kind} ohne Inhaber`;
    if (d.owned) {
        if (d.role === 'owner') {
            meta = `${d.kind}, du bist Inhaber`;
        } else if (d.role === 'employee') {
            meta = `${d.kind} von ${d.ownerName}, du arbeitest hier`;
        } else {
            meta = `${d.kind} von ${d.ownerName}`;
        }
    }
    $('#shop-meta').textContent = meta;

    $('#wallet-cash').textContent = money(d.wallet.cash);
    $('#wallet-bank').textContent = money(d.wallet.bank);

    const tabs = visibleTabs();
    const nav = $('#tabs');
    nav.classList.toggle('hidden', tabs.length === 0);
    nav.innerHTML = tabs
        .map((tab) => `<button type="button" class="tab${state.tab === tab.id ? ' active' : ''}" data-tab="${tab.id}">${tab.label}</button>`)
        .join('');
}

function render() {
    const d = state.data;
    if (!d) {
        return;
    }

    const tabs = visibleTabs();
    if (tabs.length && !tabs.some((tab) => tab.id === state.tab)) {
        state.tab = tabs[0].id;
    }

    updateHeader();
    const content = $('#content');
    content.onclick = null;
    content.oninput = null;
    content.onkeydown = null;

    if (!d.owned) {
        if (state.tab === 'buy') {
            renderForSale(content);
            return;
        }
        renderShop(content);
        return;
    }

    if (d.owned && d.isShopMenu) {
        renderShop(content);
        return;
    }

    if (d.isStorageMenu) {
        if (state.tab === 'storage') {
            renderStorage(content);
            return;
        }
        renderStorage(content);
        return;
    }

    switch (state.tab) {
        case 'cash':
            renderCash(content);
            break;
        case 'prices':
            renderPrices(content);
            break;
        case 'wholesale':
            renderWholesale(content);
            break;
        case 'staff':
            renderStaff(content);
            break;
        case 'deliveries':
            renderDeliveries(content);
            break;
        case 'upgrades':
            renderUpgrades(content);
            break;
        case 'settings':
            renderSettings(content);
            break;
        default:
            renderShop(content);
    }
}

/* ---------- Gemeinsame Bausteine ---------- */
function thumb(item) {
    const icon = esc(item.icon || '🛍️');
    if (!itemImages) {
        return `<div class="thumb"><span class="emoji">${icon}</span></div>`;
    }
    const source = `nui://ox_inventory/web/images/${encodeURIComponent(item.item)}.png`;
    return `<div class="thumb"><img src="${source}" alt="" data-icon="${icon}"></div>`;
}

function hookImages(root) {
    $$('img[data-icon]', root).forEach((image) => {
        const fallback = () => {
            const holder = image.parentElement;
            if (holder) {
                holder.innerHTML = `<span class="emoji">${esc(image.dataset.icon)}</span>`;
            }
        };
        if (image.complete && image.naturalWidth === 0) {
            fallback();
            return;
        }
        image.addEventListener('error', fallback, { once: true });
    });
}

function emptyState(title, text) {
    return `<div class="empty"><strong>${esc(title)}</strong><span>${esc(text)}</span></div>`;
}

function filterItems(items) {
    const query = normalize(state.search.trim());
    return items.filter((item) => {
        const inCategory = state.category === 'Alle' || item.category === state.category;
        const matches = !query || normalize(item.label).includes(query) || normalize(item.category).includes(query);
        return inCategory && matches;
    });
}

function drawChips(items) {
    const categories = ['Alle', ...Array.from(new Set(items.map((item) => item.category)))];
    $('#chips').innerHTML = categories
        .map((category) => {
            const count = category === 'Alle' ? items.length : items.filter((item) => item.category === category).length;
            return `<button type="button" class="chip${state.category === category ? ' on' : ''}" data-cat="${esc(category)}">${esc(category)}<small>${count}</small></button>`;
        })
        .join('');
}

function browserSkeleton() {
    const hint = state.data.owned ? '' : `
                <div class="hint-bar">
                    <span>Dieser Laden hat keinen Inhaber. Die Ware ist unbegrenzt verfügbar.</span>
                    <button type="button" class="hint-link" data-goto="buy">Laden kaufen</button>
                </div>`;

    return `
        <section class="shop-layout">
            <div class="browser">${hint}
                <div class="toolbar">
                    <label class="search">
                        <svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true">
                            <circle cx="11" cy="11" r="7" fill="none" stroke="currentColor" stroke-width="2"/>
                            <path d="M20 20l-3.5-3.5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>
                        </svg>
                        <input id="search" type="text" placeholder="Produkt oder Kategorie suchen" autocomplete="off" value="${esc(state.search)}">
                    </label>
                    <div id="chips" class="chips"></div>
                </div>
                <div id="grid" class="grid"></div>
            </div>
            <aside id="cart" class="slip"></aside>
        </section>`;
}

/* ---------- Laden zu verkaufen ---------- */
function renderForSale(content) {
    const d = state.data;
    const sale = d.forSale || {};

    content.innerHTML = `
        <section class="forsale">
            <div class="forsale-card">
                <div>
                    <h2>${esc(d.label)}</h2>
                    <p class="lead">Dieser Laden hat noch keinen Inhaber und verkauft Standardware ohne Limit. Als Inhaber setzt du die Preise selbst, bestellst Ware im Großhandel, stellst Mitarbeiter ein und behältst die Einnahmen.</p>
                </div>
                <dl class="facts">
                    <div><dt>Kaufpreis</dt><dd>${money(sale.price || 0)}</dd></div>
                    <div><dt>Dein Bankkonto</dt><dd>${money(d.wallet.bank)}</dd></div>
                    <div><dt>Bezahlung</dt><dd>Überweisung vom Bankkonto</dd></div>
                </dl>
                ${sale.reason ? `<p class="notice err">${esc(sale.reason)}</p>` : ''}
                <button class="btn primary big" type="button" data-act="buy-shop" ${sale.canBuy ? '' : 'disabled'}>Laden kaufen für ${money(sale.price || 0)}</button>
            </div>
        </section>`;

    content.onclick = async (event) => {
        const button = event.target.closest('[data-act="buy-shop"]');
        if (!button) {
            return;
        }
        const confirmed = await confirmDialog({
            title: `${d.label} kaufen?`,
            text: `${money(sale.price || 0)} werden von deinem Bankkonto abgebucht.`,
            confirm: 'Jetzt kaufen',
        });
        if (confirmed) {
            const result = await act('buyShop');
            if (result && result.ok) {
                state.tab = 'shop';
                render();
            }
        }
    };
}

/* ---------- Verkauf (Kundenansicht) ---------- */
function productCard(item) {
    const qty = state.cart[item.item] || 0;
    const soldOut = item.amount <= 0;
    const limit = Math.min(item.amount, state.data.settings.maxBuy);
    const stockClass = soldOut ? 'out' : !item.unlimited && item.amount <= 5 ? 'low' : '';
    const stockText = soldOut ? 'Ausverkauft' : item.unlimited ? 'Immer verfügbar' : `Bestand: ${item.amount}`;
    const vatText = item.vat > 0 ? `inkl. ${item.vat} % MwSt.` : 'ohne MwSt.';

    return `
        <article class="card${soldOut ? ' is-soldout' : ''}${qty ? ' is-selected' : ''}" data-item="${esc(item.item)}">
            ${thumb(item)}
            <div>
                <h3 class="card-title">${esc(item.label)}</h3>
                <p class="card-note">${esc(item.category)}</p>
                <p class="card-note">${vatText}</p>
            </div>
            <div class="card-foot">
                <div>
                    <span class="price">${money(item.price)}</span>
                    <span class="stock ${stockClass}">${stockText}</span>
                </div>
                <div class="stepper">
                    <button type="button" data-act="dec" aria-label="Eins weniger" ${qty ? '' : 'disabled'}>&minus;</button>
                    <span class="stepper-value">${qty}</span>
                    <button type="button" data-act="inc" aria-label="Eins mehr" ${qty >= limit ? 'disabled' : ''}>+</button>
                </div>
            </div>
        </article>`;
}

function drawProducts() {
    const d = state.data;
    const grid = $('#grid');

    if (!d.stock.length) {
        const staff = d.role !== 'customer';
        grid.innerHTML = emptyState(
            'Das Regal ist leer',
            staff ? 'Bestelle Ware im Großhandel, dann erscheint sie hier.' : 'Hier gibt es gerade nichts zu kaufen. Schau später noch einmal vorbei.'
        );
        return;
    }

    const items = filterItems(d.stock);
    if (!items.length) {
        grid.innerHTML = emptyState('Nichts gefunden', 'Prüfe die Schreibweise oder wähle eine andere Kategorie.');
        return;
    }

    grid.innerHTML = items.map(productCard).join('');
    hookImages(grid);
}

function updateCard(name) {
    const item = state.data.stock.find((entry) => entry.item === name);
    const element = $(`.card[data-item="${CSS.escape(name)}"]`, $('#grid'));
    if (!item || !element) {
        return;
    }
    element.outerHTML = productCard(item);
    hookImages($(`.card[data-item="${CSS.escape(name)}"]`, $('#grid')));
}

function cartLines() {
    return Object.entries(state.cart)
        .map(([name, qty]) => ({ item: state.data.stock.find((entry) => entry.item === name), qty }))
        .filter((line) => line.item && line.qty > 0);
}

function cartTotals(lines) {
    let gross = 0;
    let vatSum = 0;
    let count = 0;
    const byRate = {};

    for (const { item, qty } of lines) {
        const lineGross = item.price * qty;
        const lineVat = item.vat > 0 ? round2(lineGross - lineGross / (1 + item.vat / 100)) : 0;
        gross += lineGross;
        vatSum = round2(vatSum + lineVat);
        count += qty;
        if (item.vat > 0) {
            byRate[item.vat] = round2((byRate[item.vat] || 0) + lineVat);
        }
    }

    return { gross, vatSum, net: round2(gross - vatSum), count, byRate };
}

function drawCart() {
    const d = state.data;
    const lines = cartLines();
    const totals = cartTotals(lines);
    const funds = state.method === 'cash' ? d.wallet.cash : d.wallet.bank;

    let problem = '';
    if (lines.length) {
        if (state.method === 'card' && d.settings.cardMinimum > 0 && totals.gross < d.settings.cardMinimum) {
            problem = `Kartenzahlung ist erst ab ${money(d.settings.cardMinimum)} möglich.`;
        } else if (funds < totals.gross) {
            problem = state.method === 'cash'
                ? `Dir fehlen ${money(totals.gross - funds)} Bargeld.`
                : `Auf deinem Konto fehlen ${money(totals.gross - funds)}.`;
        }
    }

    const lineHtml = lines.map(({ item, qty }) => {
        const limit = Math.min(item.amount, d.settings.maxBuy);
        return `
            <div class="slip-line" data-item="${esc(item.item)}">
                <span class="slip-line-name">${esc(item.label)}</span>
                <span class="slip-line-sum">${money(item.price * qty)}</span>
                <div class="slip-line-detail">
                    <span>${qty} x ${money(item.price)}</span>
                    <div class="stepper">
                        <button type="button" data-act="dec" aria-label="Eins weniger">&minus;</button>
                        <span class="stepper-value">${qty}</span>
                        <button type="button" data-act="inc" aria-label="Eins mehr" ${qty >= limit ? 'disabled' : ''}>+</button>
                    </div>
                </div>
            </div>`;
    }).join('');

    const vatRows = Object.keys(totals.byRate)
        .sort((a, b) => a - b)
        .map((rate) => `<div class="slip-row"><span>MwSt. ${rate} %</span><span>${money(totals.byRate[rate])}</span></div>`)
        .join('');

    const methods = [];
    if (d.settings.cashEnabled) {
        methods.push(`<button type="button" class="seg-btn${state.method === 'cash' ? ' on' : ''}" data-method="cash">Bar<small>${money(d.wallet.cash)}</small></button>`);
    }
    if (d.settings.cardEnabled) {
        methods.push(`<button type="button" class="seg-btn${state.method === 'card' ? ' on' : ''}" data-method="card">Karte<small>${money(d.wallet.bank)}</small></button>`);
    }

    $('#cart').innerHTML = `
        <div class="slip-head">
            <h2 class="slip-title">Warenkorb</h2>
            <span class="slip-count">${totals.count} ${totals.count === 1 ? 'Artikel' : 'Artikel'}</span>
        </div>
        <div class="slip-lines">
            ${lines.length ? lineHtml : '<div class="slip-empty"><strong>Noch nichts im Korb</strong><span>Tippe auf ein Produkt, um es hinzuzufügen.</span></div>'}
        </div>
        <div class="slip-totals">
            <div class="slip-row"><span>Netto</span><span>${money(totals.net)}</span></div>
            ${vatRows}
            <div class="slip-row total"><span>Summe</span><span>${money(totals.gross)}</span></div>
        </div>
        <div class="slip-foot">
            <div class="seg">${methods.join('')}</div>
            ${problem ? `<p class="slip-problem">${esc(problem)}</p>` : ''}
            <button type="button" class="slip-btn" data-act="pay" ${lines.length && !problem ? '' : 'disabled'}>Bezahlen ${lines.length ? money(totals.gross) : ''}</button>
            ${lines.length ? '<button type="button" class="slip-link" data-act="clear">Warenkorb leeren</button>' : ''}
        </div>`;
}

function changeCart(name, delta) {
    const item = state.data.stock.find((entry) => entry.item === name);
    if (!item) {
        return;
    }
    const limit = Math.min(item.amount, state.data.settings.maxBuy);
    const next = clamp((state.cart[name] || 0) + delta, 0, limit);

    if (next === 0) {
        delete state.cart[name];
    } else {
        state.cart[name] = next;
    }
    updateCard(name);
    drawCart();
}

async function pay() {
    const lines = Object.entries(state.cart)
        .filter(([, qty]) => qty > 0)
        .map(([item, qty]) => ({ item, qty }));

    const result = await act('purchase', { cart: lines, method: state.method });
    if (result && result.ok) {
        state.cart = {};
        render();
        showReceipt(result.receipt);
    }
}

function renderShop(content) {
    const d = state.data;
    content.innerHTML = browserSkeleton();

    drawChips(d.stock);
    drawProducts();
    drawCart();

    const goto = $('[data-goto]', content);
    if (goto) {
        goto.addEventListener('click', () => {
            state.tab = goto.dataset.goto;
            state.category = 'Alle';
            state.search = '';
            render();
        });
    }

    $('#search').addEventListener('input', (event) => {
        state.search = event.target.value;
        drawProducts();
    });

    $('#chips').onclick = (event) => {
        const chip = event.target.closest('[data-cat]');
        if (!chip) {
            return;
        }
        state.category = chip.dataset.cat;
        drawChips(d.stock);
        drawProducts();
    };

    $('#grid').onclick = (event) => {
        const card = event.target.closest('.card[data-item]');
        if (!card || card.classList.contains('is-soldout')) {
            return;
        }
        const button = event.target.closest('[data-act]');
        const delta = button && button.dataset.act === 'dec' ? -1 : 1;
        changeCart(card.dataset.item, delta);
    };

    $('#cart').onclick = (event) => {
        const method = event.target.closest('[data-method]');
        if (method) {
            state.method = method.dataset.method;
            drawCart();
            return;
        }

        const button = event.target.closest('[data-act]');
        if (!button) {
            return;
        }

        const line = button.closest('.slip-line');
        switch (button.dataset.act) {
            case 'inc':
                if (line) changeCart(line.dataset.item, 1);
                break;
            case 'dec':
                if (line) changeCart(line.dataset.item, -1);
                break;
            case 'clear': {
                const names = Object.keys(state.cart);
                state.cart = {};
                names.forEach(updateCard);
                drawCart();
                break;
            }
            case 'pay':
                pay();
                break;
        }
    };
}

/* ---------- Kasse ---------- */
function cashForm({ kind, title, text, max, allowed, button }) {
    const quick = [100, 500, 1000]
        .map((value) => `<button type="button" class="quick-btn" data-fill="${value}">${numberFormat.format(value)} €</button>`)
        .join('');

    return `
        <div class="form-card" data-form="${kind}" data-max="${max}">
            <h3>${title}</h3>
            <p>${text}</p>
            <div class="amount-row">
                <input type="number" min="1" step="1" inputmode="numeric" placeholder="Betrag in Euro" ${allowed ? '' : 'disabled'}>
                <span>€</span>
            </div>
            <div class="quick">
                ${quick}
                <button type="button" class="quick-btn" data-fill="max">Alles</button>
            </div>
            <button class="btn primary" type="button" data-act="${kind}" ${allowed ? '' : 'disabled'}>${button}</button>
            ${allowed ? '' : '<p>Dafür fehlt dir die Berechtigung.</p>'}
        </div>`;
}

function renderCash(content) {
    const d = state.data;
    const maxTransaction = 1000000;

    content.innerHTML = `
        <section class="cash-layout">
            <div class="stat-grid">
                <div class="stat main">
                    <span class="stat-label">Kassenstand</span>
                    <strong class="stat-value">${money(d.balance)}</strong>
                    <span class="stat-sub">Verfügbar für Auszahlung und Großhandel</span>
                </div>
                <div class="stat">
                    <span class="stat-label">Gesamtumsatz</span>
                    <strong class="stat-value">${money(d.revenue)}</strong>
                    <span class="stat-sub">Brutto seit Eröffnung</span>
                </div>
                <div class="stat">
                    <span class="stat-label">Enthaltene MwSt.</span>
                    <strong class="stat-value">${money(d.vatTotal)}</strong>
                    <span class="stat-sub">Im Gesamtumsatz enthalten</span>
                </div>
                <div class="stat">
                    <span class="stat-label">Inhaber</span>
                    <strong class="stat-value small">${esc(d.ownerName)}</strong>
                    <span class="stat-sub">${d.employees.length} von ${d.settings.maxEmployees} Mitarbeitern</span>
                </div>
            </div>

            <div class="cash-forms">
                ${cashForm({
                    kind: 'deposit',
                    title: 'Bargeld einzahlen',
                    text: 'Lege Bargeld aus deiner Tasche in die Ladenkasse.',
                    max: Math.min(d.wallet.cash, maxTransaction),
                    allowed: d.perms.cash_deposit,
                    button: 'Einzahlen',
                })}
                ${cashForm({
                    kind: 'withdraw',
                    title: 'Bargeld auszahlen',
                    text: 'Nimm Bargeld aus der Ladenkasse in dein Inventar.',
                    max: Math.min(d.balance, maxTransaction),
                    allowed: d.perms.cash_withdraw,
                    button: 'Auszahlen',
                })}
            </div>

        </section>`;

    content.onclick = async (event) => {
        const quick = event.target.closest('[data-fill]');
        if (quick) {
            const form = quick.closest('[data-form]');
            const input = $('input', form);
            if (!input.disabled) {
                input.value = quick.dataset.fill === 'max' ? form.dataset.max : quick.dataset.fill;
                input.focus();
            }
            return;
        }

        const button = event.target.closest('[data-act]');
        if (!button) {
            return;
        }

        if (button.dataset.act === 'deposit' || button.dataset.act === 'withdraw') {
            const form = button.closest('[data-form]');
            const amount = Math.floor(Number($('input', form).value));
            if (!Number.isFinite(amount) || amount < 1) {
                toast('Bitte gib einen Betrag in ganzen Euro ein.', 'err');
                return;
            }
            await act(button.dataset.act, { amount });
        }
    };

    content.onkeydown = (event) => {
        if (event.key === 'Enter' && event.target.matches('.amount-row input')) {
            $('[data-act]', event.target.closest('[data-form]')).click();
        }
    };
}

/* ---------- Preise ---------- */
function renderPrices(content) {
    const d = state.data;

    if (!d.stock.length) {
        content.innerHTML = `<div class="empty">${emptyState('Noch keine Ware im Sortiment', 'Bestelle zuerst im Großhandel. Danach kannst du hier die Preise festlegen.')}</div>`;
        return;
    }

    const rows = d.stock.map((item) => `
        <tr data-item="${esc(item.item)}">
            <td><div class="cell-item">${thumb(item)}<div><strong>${esc(item.label)}</strong><small>${esc(item.category)}</small></div></div></td>
            <td>${money(item.wholesale)}</td>
            <td>${money(item.suggested)}</td>
            <td>${item.amount}</td>
            <td>
                <div class="price-input">
                    <input type="number" min="${d.settings.minPrice}" max="${item.maxPrice}" step="1" value="${item.price}" aria-label="Verkaufspreis für ${esc(item.label)}">
                    <span>€</span>
                </div>
            </td>
            <td data-margin class="${item.price - item.wholesale >= 0 ? 'pos' : 'neg'}">${money(item.price - item.wholesale)}</td>
            <td><button class="btn ghost small" type="button" data-act="save-price">Speichern</button></td>
        </tr>`).join('');

    content.innerHTML = `
        <div class="table-wrap">
            <table class="table">
                <thead>
                    <tr>
                        <th>Artikel</th>
                        <th>Einkauf</th>
                        <th>Empfohlen</th>
                        <th>Lager</th>
                        <th>Verkaufspreis (brutto)</th>
                        <th>Gewinn pro Stück</th>
                        <th></th>
                    </tr>
                </thead>
                <tbody>${rows}</tbody>
            </table>
        </div>`;

    hookImages(content);

    const save = async (row) => {
        const price = Math.floor(Number($('input', row).value));
        const result = await act('setPrice', { item: row.dataset.item, price }, { rerender: false });
        if (result && result.ok) {
            row.classList.add('row-saved');
            setTimeout(() => row.classList.remove('row-saved'), 1200);
        }
    };

    content.onclick = (event) => {
        const button = event.target.closest('[data-act="save-price"]');
        if (button) {
            save(button.closest('tr'));
        }
    };

    content.oninput = (event) => {
        const row = event.target.closest('tr[data-item]');
        if (!row) {
            return;
        }
        const item = d.stock.find((entry) => entry.item === row.dataset.item);
        const margin = Math.floor(Number(event.target.value) || 0) - item.wholesale;
        const cell = $('[data-margin]', row);
        cell.textContent = money(margin);
        cell.className = margin >= 0 ? 'pos' : 'neg';
    };

    content.onkeydown = (event) => {
        if (event.key === 'Enter' && event.target.matches('.price-input input')) {
            save(event.target.closest('tr'));
        }
    };
}

/* ---------- Großhandel ---------- */
function catalogCard(item) {
    const qty = state.order[item.item] || 0;
    const limit = orderLimit(item);

    return `
        <article class="card catalog${qty ? ' is-selected' : ''}${limit === 0 ? ' is-soldout' : ''}" data-item="${esc(item.item)}">
            ${thumb(item)}
            <div>
                <h3 class="card-title">${esc(item.label)}</h3>
                <p class="card-note">${esc(item.category)}</p>
            </div>
            <dl class="kv">
                <div><dt>Einkauf</dt><dd>${money(item.wholesale)}</dd></div>
                <div><dt>Empfohlener Preis</dt><dd>${money(item.suggested)}</dd></div>
                <div><dt>Im Lager</dt><dd>${item.inStock}</dd></div>
            </dl>
            <div class="card-foot">
                <div class="stepper">
                    <button type="button" data-act="dec" aria-label="Eins weniger" ${qty ? '' : 'disabled'}>&minus;</button>
                    <span class="stepper-value">${qty}</span>
                    <button type="button" data-act="inc" aria-label="Eins mehr" ${qty >= limit ? 'disabled' : ''}>+</button>
                </div>
                <button class="btn ghost small" type="button" data-act="inc10" ${qty >= limit ? 'disabled' : ''}>+10</button>
            </div>
        </article>`;
}

function drawCatalog() {
    const grid = $('#grid');
    const items = filterItems(state.data.catalog);

    if (!items.length) {
        grid.innerHTML = emptyState('Nichts gefunden', 'Prüfe die Schreibweise oder wähle eine andere Kategorie.');
        return;
    }
    grid.innerHTML = items.map(catalogCard).join('');
    hookImages(grid);
}

function updateCatalogCard(name) {
    const item = state.data.catalog.find((entry) => entry.item === name);
    const element = $(`.card[data-item="${CSS.escape(name)}"]`, $('#grid'));
    if (!item || !element) {
        return;
    }
    element.outerHTML = catalogCard(item);
    hookImages($(`.card[data-item="${CSS.escape(name)}"]`, $('#grid')));
}

function orderLines() {
    return Object.entries(state.order)
        .map(([name, qty]) => ({ item: state.data.catalog.find((entry) => entry.item === name), qty }))
        .filter((line) => line.item && line.qty > 0);
}

function crateCount(lines) {
    const delivery = state.data.delivery;
    if (!delivery || !delivery.enabled) {
        return 0;
    }
    return lines.reduce((sum, { qty }) => sum + Math.ceil(qty / delivery.crateSize), 0);
}

function drawOrder() {
    const d = state.data;
    const delivery = Boolean(d.delivery && d.delivery.enabled);
    const lines = orderLines();
    const cost = lines.reduce((sum, { item, qty }) => sum + item.wholesale * qty, 0);
    const pieces = lines.reduce((sum, { qty }) => sum + qty, 0);
    const missing = cost - d.balance;
    const crates = crateCount(lines);

    let problem = '';
    if (lines.length) {
        if (missing > 0) {
            problem = `In der Kasse fehlen ${money(missing)}. Zahle erst Geld ein.`;
        } else if (delivery && crates > d.delivery.maxCrates) {
            problem = `Eine Bestellung darf höchstens ${d.delivery.maxCrates} Kisten umfassen.`;
        } else if (delivery && d.orders.length >= d.delivery.maxOpen) {
            problem = `Es sind schon ${d.delivery.maxOpen} Lieferungen offen. Schließe erst eine ab.`;
        }
    }

    const lineHtml = lines.map(({ item, qty }) => `
        <div class="slip-line" data-item="${esc(item.item)}">
            <span class="slip-line-name">${esc(item.label)}</span>
            <span class="slip-line-sum">${money(item.wholesale * qty)}</span>
            <div class="slip-line-detail">
                <span>${qty} x ${money(item.wholesale)}</span>
                <div class="stepper">
                    <button type="button" data-act="dec" aria-label="Eins weniger">&minus;</button>
                    <span class="stepper-value">${qty}</span>
                    <button type="button" data-act="inc" aria-label="Eins mehr" ${qty >= orderLimit(item) ? 'disabled' : ''}>+</button>
                </div>
            </div>
        </div>`).join('');

    $('#cart').innerHTML = `
        <div class="slip-head">
            <h2 class="slip-title">Bestellung</h2>
            <span class="slip-count">${pieces} Stück</span>
        </div>
        <div class="slip-lines">
            ${lines.length ? lineHtml : '<div class="slip-empty"><strong>Noch nichts bestellt</strong><span>Wähle Artikel aus, die ins Lager sollen.</span></div>'}
        </div>
        <div class="slip-totals">
            <div class="slip-row"><span>Kasse jetzt</span><span>${money(d.balance)}</span></div>
            ${delivery ? `<div class="slip-row"><span>Kisten</span><span>${crates}</span></div>` : ''}
            <div class="slip-row total"><span>Warenwert</span><span>${money(cost)}</span></div>
            <div class="slip-row"><span>Kasse danach</span><span>${money(d.balance - cost)}</span></div>
        </div>
        <div class="slip-foot">
            ${problem ? `<p class="slip-problem">${esc(problem)}</p>` : ''}
            <button type="button" class="slip-btn" data-act="order" ${lines.length && !problem ? '' : 'disabled'}>${delivery ? 'Bestellung aufgeben' : 'Jetzt bestellen'}</button>
            <p class="slip-count">${delivery
                ? 'Bezahlt wird aus der Ladenkasse. Die Ware holst du danach mit dem Transporter beim Großhandel ab.'
                : 'Bezahlt wird aus der Ladenkasse. Die Lieferung kommt sofort ins Lager.'}</p>
            ${lines.length ? '<button type="button" class="slip-link" data-act="clear">Bestellung leeren</button>' : ''}
        </div>`;
}

function changeOrder(name, delta) {
    const item = state.data.catalog.find((entry) => entry.item === name);
    if (!item) {
        return;
    }
    const next = clamp((state.order[name] || 0) + delta, 0, orderLimit(item));
    if (next === 0) {
        delete state.order[name];
    } else {
        state.order[name] = next;
    }
    updateCatalogCard(name);
    drawOrder();
}

function renderWholesale(content) {
    const d = state.data;
    content.innerHTML = browserSkeleton();

    drawChips(d.catalog);
    drawCatalog();
    drawOrder();

    $('#search').addEventListener('input', (event) => {
        state.search = event.target.value;
        drawCatalog();
    });

    $('#chips').onclick = (event) => {
        const chip = event.target.closest('[data-cat]');
        if (!chip) {
            return;
        }
        state.category = chip.dataset.cat;
        drawChips(d.catalog);
        drawCatalog();
    };

    $('#grid').onclick = (event) => {
        const button = event.target.closest('[data-act]');
        const card = event.target.closest('.card[data-item]');
        if (!button || !card) {
            return;
        }
        const step = { inc: 1, dec: -1, inc10: 10 }[button.dataset.act];
        if (step) {
            changeOrder(card.dataset.item, step);
        }
    };

    $('#cart').onclick = async (event) => {
        const button = event.target.closest('[data-act]');
        if (!button) {
            return;
        }
        const line = button.closest('.slip-line');

        switch (button.dataset.act) {
            case 'inc':
                if (line) changeOrder(line.dataset.item, 1);
                break;
            case 'dec':
                if (line) changeOrder(line.dataset.item, -1);
                break;
            case 'clear': {
                const names = Object.keys(state.order);
                state.order = {};
                names.forEach(updateCatalogCard);
                drawOrder();
                break;
            }
            case 'order': {
                const cart = orderLines().map(({ item, qty }) => ({ item: item.item, qty }));
                const result = await act('order', { cart });
                if (result && result.ok) {
                    state.order = {};
                    if (result.ordered) {
                        state.tab = 'deliveries';
                    }
                    render();
                }
                break;
            }
        }
    };
}

/* ---------- Mitarbeiter ---------- */
function renderStaff(content) {
    const d = state.data;
    const full = d.employees.length >= d.settings.maxEmployees;

    const rows = d.employees.map((employee) => `
        <li class="staff-row">
            <div class="avatar">${esc(initials(employee.name))}</div>
            <div class="staff-info">
                <strong>${esc(employee.name)}</strong>
                <small>${esc(employee.identifier)}</small>
            </div>
            <button class="btn danger small" type="button" data-act="fire" data-identifier="${esc(employee.identifier)}" data-name="${esc(employee.name)}">Entlassen</button>
        </li>`).join('');

    content.innerHTML = `
        <section class="staff-layout">
            <div class="staff-col">
                <div class="staff-head">
                    <h2>Mitarbeiter</h2>
                    <span>${d.employees.length} von ${d.settings.maxEmployees} Plätzen belegt</span>
                </div>
                ${d.employees.length
                    ? `<ul class="staff-list">${rows}</ul>`
                    : emptyState('Noch keine Mitarbeiter', 'Stelle jemanden ein, damit Kasse, Preise und Lager auch ohne dich betreut werden.')}
            </div>
            <div class="hire-card">
                <h2>Mitarbeiter einstellen</h2>
                <p>Mitarbeiter dürfen Geld einzahlen, Preise ändern und Ware bestellen. Auszahlungen und Personal bleiben bei dir.</p>
                <label class="field">
                    Identifier oder Server-ID
                    <input id="hire-input" type="text" autocomplete="off" placeholder="z. B. char1:110000112345678" ${full ? 'disabled' : ''}>
                </label>
                <button class="btn primary" type="button" data-act="hire" ${full ? 'disabled' : ''}>Einstellen</button>
                ${full ? '<p>Alle Plätze sind belegt. Entlasse zuerst jemanden.</p>' : ''}
            </div>
        </section>`;

    const hire = async () => {
        const input = $('#hire-input');
        const value = input.value.trim();
        if (!value) {
            toast('Bitte gib einen Identifier oder eine Server-ID ein.', 'err');
            return;
        }
        await act('hire', { identifier: value });
    };

    content.onclick = async (event) => {
        const button = event.target.closest('[data-act]');
        if (!button) {
            return;
        }

        if (button.dataset.act === 'hire') {
            await hire();
        } else if (button.dataset.act === 'fire') {
            const confirmed = await confirmDialog({
                title: `${button.dataset.name} entlassen?`,
                text: 'Die Person verliert sofort den Zugriff auf kassenbezogene Funktionen deines Ladens.',
                confirm: 'Entlassen',
                danger: true,
            });
            if (confirmed) {
                await act('fire', { identifier: button.dataset.identifier });
            }
        }
    };

    content.onkeydown = (event) => {
        if (event.key === 'Enter' && event.target.id === 'hire-input') {
            hire();
        }
    };
}

/* ---------- Upgrades ---------- */
function renderUpgrades(content) {
    const d = state.data;
    const upgrades = Array.isArray(d.upgrades) ? [...d.upgrades].sort((a, b) => (a.order || 0) - (b.order || 0)) : [];

    if (!upgrades.length) {
        content.innerHTML = `<div class="empty">${emptyState('Keine Upgrades verfügbar', 'In der Config sind keine Shop-Upgrades hinterlegt.')}</div>`;
        return;
    }

    const cards = upgrades.map((up) => {
        const maxed = up.maxed || up.level >= up.maxLevel;
        return `
            <div class="form-card">
                <div style="display:flex;justify-content:space-between;gap:12px;align-items:flex-start">
                    <div>
                        <h3>${esc(up.label)}</h3>
                        <p>${esc(up.description || '')}</p>
                    </div>
                    <div style="text-align:right">
                        <div style="color:var(--muted);font-size:13px">Stufe</div>
                        <div style="font-family:var(--font-num);font-size:20px;font-weight:700">${up.level} / ${up.maxLevel}</div>
                    </div>
                </div>
                <div class="slip-row"><span>Aktueller Wert</span><span>${up.current}</span></div>
                ${maxed ? '' : `<div class="slip-row"><span>Nächster Wert</span><span>${up.next} (+${up.amount})</span></div>`}
                <div class="slip-row total"><span>${maxed ? 'Maximal ausgebaut' : 'Preis'}</span><span>${maxed ? '-' : money(up.price || 0)}</span></div>
                <button class="btn primary" type="button" data-act="buy-upgrade" data-key="${esc(up.key)}" ${maxed ? 'disabled' : ''}>${maxed ? 'Ausgebaut' : 'Upgrade kaufen'}</button>
            </div>`;
    }).join('');

    content.innerHTML = `
        <section class="cash-layout">
            <div class="cash-forms" style="grid-template-columns:repeat(auto-fit,minmax(280px,1fr))">
                ${cards}
            </div>
        </section>`;

    content.onclick = async (event) => {
        const button = event.target.closest('[data-act="buy-upgrade"]');
        if (!button || button.disabled) {
            return;
        }
        const key = button.dataset.key;
        const up = upgrades.find((u) => u.key === key);
        if (!up) {
            return;
        }
        const confirmed = await confirmDialog({
            title: `${up.label} kaufen?`,
            text: `Stufe ${up.level + 1} für ${money(up.price || 0)} aus der Ladenkasse kaufen.`,
            confirm: 'Kaufen',
        });
        if (confirmed) {
            await act('buyUpgrade', { key });
        }
    };
}

/* ---------- Lieferungen ---------- */
function renderDeliveries(content) {
    const d = state.data;
    const delivery = d.delivery;

    const cards = d.orders.map((order) => {
        const badge = order.active ? (order.mine ? 'Du bist unterwegs' : 'Wird gerade geliefert') : 'Wartet beim Großhandel';
        const items = order.items.map((item) => `<li><span>${item.qty} x</span> ${esc(item.label)}</li>`).join('');
        return `
            <li class="order-card${order.active ? ' is-active' : ''}">
                <div class="order-head">
                    <strong>Bestellung ${order.id}</strong>
                    <span class="order-badge${order.active ? ' on' : ''}">${badge}</span>
                </div>
                <p class="order-meta">${order.crates} ${order.crates === 1 ? 'Kiste' : 'Kisten'} mit zusammen ${order.units} Stück</p>
                <ul class="order-items">${items}</ul>
                <div class="order-actions">
                    <button class="btn primary small" type="button" data-act="start-delivery" data-id="${order.id}" ${order.active || delivery.working ? 'disabled' : ''}>Lieferung starten</button>
                    <button class="btn ghost small" type="button" data-act="cancel-order" data-id="${order.id}" ${order.active ? 'disabled' : ''}>Stornieren</button>
                </div>
            </li>`;
    }).join('');

    const lastStep = delivery.manual
        ? 'Öffne das Lager, hol die Kisten einzeln heraus und räume sie in die Regale. Erst dann ist die Ware im Verkauf.'
        : 'Die Kisten, die du im Lager abstellst, stehen sofort im Regal und sind im Verkauf.';

    content.innerHTML = `
        <section class="staff-layout">
            <div class="staff-col">
                <div class="staff-head">
                    <h2>Offene Lieferungen</h2>
                    <span>${d.orders.length} von ${delivery.maxOpen} Plätzen belegt</span>
                </div>
                ${d.orders.length
                    ? `<ul class="staff-list">${cards}</ul>`
                    : emptyState('Keine offene Lieferung', 'Bestelle im Großhandel. Danach erscheint die Bestellung hier und wartet auf dich.')}
            </div>
            <div class="hire-card">
                <h2>So läuft eine Lieferung</h2>
                <ol class="steps">
                    <li>Starte die Lieferung. Dein Transporter steht dann in der Nähe des Ladens.</li>
                    <li>Fahre zum ${esc(delivery.depot)} und parke nah am Kistenstapel.</li>
                    <li>Nimm die Kisten einzeln vom Stapel und lade sie hinten in den Transporter.</li>
                    <li>Fahre zurück zum Laden und parke in der Nähe.</li>
                    <li>Hol die Kisten aus dem Transporter und trag sie ins Lager.</li>
                    <li>${lastStep}</li>
                </ol>
                <p>Mit X legst du eine Kiste zurück. Mit dem Befehl /lieferung_abbrechen brichst du die Lieferung ab, die Ware bleibt dann bestellt.</p>
            </div>
        </section>`;

    content.onclick = async (event) => {
        const button = event.target.closest('[data-act]');
        if (!button) {
            return;
        }
        const orderId = Number(button.dataset.id);

        if (button.dataset.act === 'start-delivery') {
            await act('startDelivery', { orderId });
        } else if (button.dataset.act === 'cancel-order') {
            const confirmed = await confirmDialog({
                title: `Bestellung ${orderId} stornieren?`,
                text: 'Der Betrag für die noch nicht gelieferte Ware geht zurück in die Ladenkasse.',
                confirm: 'Stornieren',
                danger: true,
            });
            if (confirmed) {
                await act('cancelOrder', { orderId });
            }
        }
    };
}

/* ---------- Lager ---------- */
function renderStorage(content) {
    const d = state.data;
    const delivery = d.delivery;

    const rows = d.backroom.map((item) => {
        const crateQty = Math.min(delivery.crateSize, item.amount);
        const shelfFull = item.onShelf + crateQty > d.settings.maxStock;
        return `
            <li class="staff-row">
                <div class="row-thumb">${thumb(item)}</div>
                <div class="staff-info">
                    <strong>${esc(item.label)}</strong>
                    <small>${item.amount} Stück in ${item.crates} ${item.crates === 1 ? 'Kiste' : 'Kisten'} im Lager</small>
                    <small>Im Regal: ${item.onShelf} von ${d.settings.maxStock}</small>
                </div>
                <button class="btn primary small" type="button" data-act="take-crate" data-item="${esc(item.item)}" ${delivery.working || shelfFull ? 'disabled' : ''}>${shelfFull ? 'Regal voll' : 'Kiste holen'}</button>
            </li>`;
    }).join('');

    content.innerHTML = `
        <section class="staff-layout">
            <div class="staff-col">
                <div class="staff-head">
                    <h2>Lager im Hinterzimmer</h2>
                    <span>${d.backroom.length} ${d.backroom.length === 1 ? 'Artikel' : 'Artikel'}</span>
                </div>
                ${d.backroom.length
                    ? `<ul class="staff-list">${rows}</ul>`
                    : emptyState('Das Lager ist leer', 'Neue Ware kommt mit einer Lieferung hierher. Danach räumst du sie in die Regale.')}
            </div>
            <div class="hire-card">
                <h2>Regale auffüllen</h2>
                <p>Eine Kiste fasst bis zu ${delivery.crateSize} Stück. Hol sie hier, trag sie zu einem Regal im Laden und räume sie ein. Erst dann können Kunden die Ware kaufen.</p>
                <p>Das Menü schließt sich, sobald du die Kiste in der Hand hast. Mit X legst du sie zurück ins Lager.</p>
            </div>
        </section>`;

    hookImages(content);

    content.onclick = async (event) => {
        const button = event.target.closest('[data-act="take-crate"]');
        if (button) {
            await act('takeCrate', { item: button.dataset.item });
        }
    };
}

/* ---------- Einstellungen ---------- */
function renderSettings(content) {
    const d = state.data;

    const renameCard = d.perms.rename ? `
        <div class="form-card">
            <h3>Ladenname</h3>
            <p>Der Name steht auf der Karte, an der Kasse, auf dem Kassenbon und in diesem Menü.</p>
            <label class="field">
                Neuer Name
                <input id="rename-input" type="text" maxlength="${d.rename.max}" value="${esc(d.label)}" autocomplete="off">
            </label>
            <p class="field-hint">${d.rename.min} bis ${d.rename.max} Zeichen${d.rename.fee > 0 ? `. Das Umbenennen kostet ${money(d.rename.fee)} aus der Kasse` : ''}.</p>
            <button class="btn primary" type="button" data-act="rename">Name speichern</button>
        </div>` : '';

    const sellCard = d.perms.sell ? `
        <div class="danger-zone">
            <div>
                <strong>Laden verkaufen</strong>
                <p>Du bekommst ${money(d.sellBack)} Rückkaufwert plus den Kassenstand von ${money(d.balance)} aufs Bankkonto. Die Ware im Lager und in den Regalen geht verloren, offene Lieferungen verfallen und alle Mitarbeiter werden entlassen.</p>
            </div>
            <button class="btn danger" type="button" data-act="sell-shop">Laden verkaufen</button>
        </div>` : '';

    content.innerHTML = `<section class="settings-layout">${renameCard}${sellCard}</section>`;

    const rename = async () => {
        const input = $('#rename-input');
        const name = input.value.trim();
        if (name.length < d.rename.min) {
            toast(`Der Name braucht mindestens ${d.rename.min} Zeichen.`, 'err');
            return;
        }
        await act('rename', { name });
    };

    content.onclick = async (event) => {
        const button = event.target.closest('[data-act]');
        if (!button) {
            return;
        }

        if (button.dataset.act === 'rename') {
            await rename();
        } else if (button.dataset.act === 'sell-shop') {
            const confirmed = await confirmDialog({
                title: `${d.label} verkaufen?`,
                text: `Du erhältst ${money(d.sellBack + d.balance)} aufs Bankkonto. Das lässt sich nicht rückgängig machen.`,
                confirm: 'Laden verkaufen',
                danger: true,
            });
            if (confirmed) {
                await act('sellShop');
            }
        }
    };

    content.onkeydown = (event) => {
        if (event.key === 'Enter' && event.target.id === 'rename-input') {
            rename();
        }
    };
}

/* ---------- Lieferanzeige am Bildschirmrand ---------- */
let workTimer = null;

function showHud(data) {
    const hud = $('#hud');
    if (!data) {
        hud.classList.add('hidden');
        return;
    }
    $('#hud-title').textContent = data.title || '';
    $('#hud-step').textContent = data.step || '';
    $('#hud-progress').textContent = data.progress || '';
    $('#hud-hint').textContent = data.hint || '';
    hud.classList.remove('hidden');
}

function runProgress(label, duration) {
    const box = $('#work');
    const fill = $('#work-fill');

    $('#work-label').textContent = label || '';
    fill.style.transition = 'none';
    fill.style.width = '0%';
    box.classList.remove('hidden');

    void fill.offsetWidth;
    fill.style.transition = `width ${duration}ms linear`;
    fill.style.width = '100%';

    clearTimeout(workTimer);
    workTimer = setTimeout(() => box.classList.add('hidden'), duration + 150);
}

/* ---------- Start ---------- */
$('#tabs').addEventListener('click', (event) => {
    const tab = event.target.closest('[data-tab]');
    if (!tab || state.busy) {
        return;
    }
    state.tab = tab.dataset.tab;
    state.category = 'Alle';
    state.search = '';
    render();
});

$('#btn-close').addEventListener('click', function() {
    if (modalOpen()) {
        closeModal(false);
        return;
    }
    if (!$('#app').classList.contains('hidden')) {
        closeUi();
    }
});

document.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') {
        return;
    }
    if (modalOpen()) {
        closeModal(false);
        return;
    }
    if (!$('#app').classList.contains('hidden')) {
        closeUi();
    }
});

window.addEventListener('message', (event) => {
    const message = event.data || {};
    if (message.action === 'open' && message.data) {
        openUi(message.data, message.tab);
    } else if (message.action === 'close') {
        hideUi();
    } else if (message.action === 'hud') {
        showHud(message.data);
    } else if (message.action === 'progress') {
        runProgress(message.label, message.duration);
    } else if (message.action === 'openAdmin' && message.data) {
        renderAdmin(message.data);
    }
});

let adminData = null;

function renderAdmin(data) {
    adminData = data;
    state.data = { ...data, label: 'Shop Verwaltung', owned: true, isManagementMenu: false };
    $('#app').classList.remove('hidden');
    const content = $('#content');
    content.onclick = null;
    content.oninput = null;
    content.onkeydown = null;

    $('#shop-name').textContent = 'Shop Verwaltung';
    $('#shop-status').textContent = 'Admin';
    $('#shop-status').classList.remove('free');
    $('#shop-meta').textContent = 'Server Administration';
    $('#wallet-cash').textContent = money(data.wallet && data.wallet.cash || 0);
    $('#wallet-bank').textContent = money(data.wallet && data.wallet.bank || 0);
    const nav = $('#tabs');
    nav.classList.add('hidden');
    nav.innerHTML = '';

    const shops = Array.isArray(data.shops) ? data.shops : [];
    const rows = shops.map((shop) => `
        <tr data-id="${esc(shop.id)}">
            <td><strong>${esc(shop.label)}</strong><br><small>${esc(shop.id)}</small></td>
            <td>${shop.owned ? 'Besetzt' : 'Frei'}</td>
            <td>${esc(shop.ownerName || shop.owner || '-')}</td>
            <td>${money(shop.balance || 0)}</td>
            <td>${money(shop.revenue || 0)}</td>
            <td>
                <div style="display:flex;gap:6px;flex-wrap:wrap">
                    <button class="btn ghost small" type="button" data-act="admin-rename" ${shop.owned ? '' : 'disabled'}>Umbenennen</button>
                    <button class="btn danger small" type="button" data-act="admin-free" ${shop.owned ? '' : 'disabled'}>Freigeben</button>
                </div>
            </td>
        </tr>`).join('');

    content.innerHTML = `
        <div class="table-wrap">
            <table class="table">
                <thead>
                    <tr>
                        <th>Laden</th>
                        <th>Status</th>
                        <th>Besitzer</th>
                        <th>Kasse</th>
                        <th>Umsatz</th>
                        <th>Aktionen</th>
                    </tr>
                </thead>
                <tbody>${rows.length ? rows : `<tr><td colspan="6"><div class="empty"><strong>Keine Läden</strong><span>Konfiguriere Shops in config.lua</span></div></td></tr>`}</tbody>
            </table>
        </div>`;

    content.onclick = async (event) => {
        const renameBtn = event.target.closest('[data-act="admin-rename"]');
        if (renameBtn && !renameBtn.disabled) {
            const tr = renameBtn.closest('tr');
            const shopId = tr.dataset.id;
            const shop = shops.find((s) => s.id === shopId);
            if (!shop) return;
            openModal(`
                <h3>Laden umbenennen</h3>
                <p class="modal-text">${esc(shop.label)} (${esc(shop.id)})</p>
                <label class="field">Neuer Name<input id="admin-rename-input" type="text" maxlength="${data.renameMax || 28}" value="${esc(shop.label)}"></label>
                <div class="modal-actions">
                    <button class="btn ghost" type="button" data-m="cancel">Abbrechen</button>
                    <button class="btn primary" type="button" data-m="ok">Speichern</button>
                </div>`);
            $('#modal-root').onclick = async (e) => {
                const btn = e.target.closest('[data-m]');
                if (!btn) return;
                if (btn.dataset.m === 'ok') {
                    const input = document.getElementById('admin-rename-input');
                    const name = (input && input.value || '').trim();
                    if (name) {
                        try {
                            const res = await fetch(`https://${RESOURCE}/adminAction`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name: 'renameShop', shopId, params: { name } }) });
                            const result = await res.json();
                            if (result && result.msg) toast(result.msg, result.ok ? 'ok' : 'err');
                            if (result && result.data) renderAdmin(result.data);
                        } catch(e) {
                            toast('Fehler beim Admin-Request', 'err');
                        }
                    }
                }
                closeModal(btn.dataset.m === 'ok');
            };
            return;
        }

        const freeBtn = event.target.closest('[data-act="admin-free"]');
        if (freeBtn && !freeBtn.disabled) {
            const tr = freeBtn.closest('tr');
            const shopId = tr.dataset.id;
            const shop = shops.find((s) => s.id === shopId);
            if (!shop) return;
            const confirmed = await confirmDialog({ title: `${shop.label} freigeben?`, text: 'Der Laden wird ohne Entschädigung freigegeben.', confirm: 'Freigeben', danger: true });
            if (confirmed) {
                try {
                    const res = await fetch(`https://${RESOURCE}/adminAction`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name: 'freeShop', shopId, params: {} }) });
                    const result = await res.json();
                    if (result && result.msg) toast(result.msg, result.ok ? 'ok' : 'err');
                    if (result && result.data) renderAdmin(result.data);
                } catch(e) {
                    toast('Fehler beim Admin-Request', 'err');
                }
            }
        }
    };
}
