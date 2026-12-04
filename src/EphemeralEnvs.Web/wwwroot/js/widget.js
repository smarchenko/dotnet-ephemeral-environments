// Product widget: calls the API from the browser. No framework, no build step.
// The only config is <meta name="api-base-url"> written by the layout (Api__PublicBaseUrl), so the same
// image works in every environment.
// Every API call sends its own W3C traceparent (a new trace per call); error messages show that trace id, so the
// failed call can be found in the telemetry dashboard. The browser itself sends no spans, so a call that got no
// answer from the API (network or CORS error, or Traefik's own 503 while the API is unhealthy) has no trace: its
// message shows no id rather than one that leads nowhere.
(() => {
    'use strict';

    const baseUrl = document.querySelector('meta[name="api-base-url"]').content.replace(/\/+$/, '');
    const list = document.getElementById('product-list');
    const form = document.getElementById('product-form');
    const errorBox = document.getElementById('widget-error');
    const statsBar = document.getElementById('product-stats');
    const content = document.getElementById('widget-content');
    const unavailable = 'API is unavailable';
    const pager = {
        newest: document.getElementById('pager-newest'),
        newer: document.getElementById('pager-newer'),
        older: document.getElementById('pager-older'),
    };

    const statsUnavailable = 'Statistics are unavailable right now.';
    const featuresTimeoutMs = 2000;

    // Random lowercase hex of the given byte length, never all zeros (an invalid W3C id).
    // crypto.getRandomValues also works on http:// origins; crypto.randomUUID needs a secure context.
    const randomHex = (bytes) => {
        const values = new Uint8Array(bytes);
        do {
            crypto.getRandomValues(values);
        } while (values.every((b) => b === 0));
        return Array.from(values, (b) => b.toString(16).padStart(2, '0')).join('');
    };

    // fetch with a fresh traceparent. Resolves to { response, traceId }; response is null on a network failure.
    const apiFetch = async (path, init = {}) => {
        const traceId = randomHex(16);
        const headers = { ...init.headers, traceparent: `00-${traceId}-${randomHex(8)}-01` };
        try {
            return { response: await fetch(`${baseUrl}${path}`, { ...init, headers }), traceId };
        } catch {
            return { response: null, traceId };
        }
    };

    const withTrace = (message, traceId) => (traceId ? `${message} (trace ${traceId})` : message);

    // GET JSON, or data null on any failure (network, non-2xx, bad JSON). Flags and stats are optional extras:
    // their failures never reach the error box. traceId is null when the API did not answer (no trace exists).
    const getJsonOrNull = async (path) => {
        const { response, traceId } = await apiFetch(path);
        const answered = response ? traceId : null;
        try {
            return { data: response?.ok ? await response.json() : null, traceId: answered };
        } catch {
            return { data: null, traceId: answered };
        }
    };

    // Layout depends on flags, not on which data arrives first:
    // 1. Client flags (allow-listed by the API) are fetched once, in parallel with the products. The first render
    //    waits for them, at most featuresTimeoutMs; failed or late = all flags off, and a late answer is ignored.
    // 2. A flagged block gets its place (with a placeholder) before any data is shown, so nothing shifts later.
    // 3. Products and stats then fill their places independently; a stats failure keeps the place with a message.
    const features = Promise.race([
        getJsonOrNull('/features').then((result) => result.data),
        new Promise((resolve) => setTimeout(() => resolve(null), featuresTimeoutMs)),
    ]).then((flags) => flags ?? {});

    let statsEnabled = false;

    const layout = features.then((flags) => {
        statsEnabled = flags.productStats === true;
        if (statsEnabled) {
            statsBar.textContent = 'Loading statistics…';
            statsBar.classList.remove('d-none');
        }
        content.classList.remove('invisible');
    });

    const formatTime = (iso) => new Date(iso).toISOString().replace('T', ' ').slice(0, 19) + ' UTC';

    const loadStats = async () => {
        if (!statsEnabled) return;
        const { data: stats, traceId } = await getJsonOrNull('/products/stats');
        if (!stats || typeof stats.count !== 'number') {
            statsBar.textContent = withTrace(statsUnavailable, traceId);
            return;
        }
        const parts = [`${stats.count} products`];
        if (stats.averagePrice != null) parts.push(`average ${Number(stats.averagePrice).toFixed(2)}`);
        if (stats.newestCreatedAt != null) parts.push(`newest ${formatTime(stats.newestCreatedAt)}`);
        statsBar.textContent = parts.join(' · ');
    };

    // Text only (textContent), never innerHTML: product names come from users.
    const cell = (text, className) => {
        const td = document.createElement('td');
        td.textContent = text;
        if (className) td.className = className;
        return td;
    };

    const showError = (lines) => {
        errorBox.replaceChildren(...lines.map((line) => {
            const div = document.createElement('div');
            div.textContent = line;
            return div;
        }));
        errorBox.classList.remove('d-none');
    };

    const clearError = () => errorBox.classList.add('d-none');

    // ProblemDetails (RFC 9457): the title plus every field error from ValidationProblemDetails. A server error
    // (5xx) also shows the trace id: that is a failure to look up, a validation error is not.
    const problemLines = async (response, traceId) => {
        const title = (text) => (response.status >= 500 ? withTrace(text, traceId) : text);
        try {
            const problem = await response.json();
            const fieldErrors = Object.entries(problem.errors ?? {})
                .flatMap(([field, messages]) => messages.map((message) => `${field}: ${message}`));
            return [title(problem.title ?? `HTTP ${response.status}`), ...fieldErrors];
        } catch {
            return [title(`HTTP ${response.status}`)];
        }
    };

    // The cursor of the page on screen (null = the newest). Cursors are the API's: sent back as they are.
    let cursor = null;

    const showPager = ({ items, newerCursor, olderCursor }) => {
        const set = (button, target) => {
            button.classList.toggle('d-none', !target);
            button.dataset.cursor = target ?? '';
        };
        // Same rule as the server-side list: nothing newer = already the newest page, unless the page is empty.
        pager.newest.classList.toggle('d-none', !(cursor && (newerCursor || items.length === 0)));
        set(pager.newer, newerCursor);
        set(pager.older, olderCursor);
    };

    const render = (page) => {
        showPager(page);
        const products = page.items;
        if (products.length === 0) {
            const empty = cell(cursor ? 'Nothing more here.' : 'No products yet.', 'text-muted');
            empty.colSpan = 3;
            const tr = document.createElement('tr');
            tr.append(empty);
            list.replaceChildren(tr);
            return;
        }
        list.replaceChildren(...products.map((p) => {
            const tr = document.createElement('tr');
            tr.append(
                cell(p.name),
                cell(Number(p.price).toFixed(2), 'text-end'),
                cell(formatTime(p.createdAt)));
            return tr;
        }));
    };

    // The request starts at once; drawing waits for the layout (flags known), so nothing is drawn before its place.
    const loadProducts = async () => {
        const asked = cursor;
        const query = asked ? `?${new URLSearchParams({ cursor: asked })}` : '';
        const { response, traceId } = await apiFetch(`/products${query}`);
        await layout;
        // A slower answer to an earlier click must not overwrite the page asked for last.
        if (asked !== cursor) return;
        if (!response) {
            showError([unavailable]);
            list.replaceChildren();
            return;
        }
        if (!response.ok) {
            showError(await problemLines(response, traceId));
            return;
        }
        render(await response.json());
    };

    // Products and stats in parallel; stats start as soon as the flags are known.
    const load = () => Promise.all([loadProducts(), layout.then(loadStats)]);

    const goTo = (next) => {
        cursor = next;
        clearError();
        return loadProducts();
    };

    pager.newest.addEventListener('click', () => goTo(null));
    pager.newer.addEventListener('click', () => goTo(pager.newer.dataset.cursor));
    pager.older.addEventListener('click', () => goTo(pager.older.dataset.cursor));

    form.addEventListener('submit', async (event) => {
        event.preventDefault();
        clearError();
        const body = {
            name: form.elements.name.value,
            price: Number(form.elements.price.value),
        };
        const { response, traceId } = await apiFetch('/products', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(body),
        });
        if (!response) {
            showError([unavailable]);
            return;
        }
        if (!response.ok) {
            showError(await problemLines(response, traceId));
            return;
        }
        form.reset();
        // The new product is the newest: show the page it is on.
        cursor = null;
        await load();
    });

    load();
})();
