const state = {
  token: localStorage.getItem('ra_token') || '',
  user: null,
  company: null,
  devices: [],
  alerts: [],
  companies: [],
  users: [],
  releases: [],
  activeTab: 'fleet',
  selectedDeviceId: null,
};

const $ = (id) => document.getElementById(id);

async function api(path, opts = {}) {
  const headers = { ...(opts.headers || {}) };
  if (state.token) headers.Authorization = `Bearer ${state.token}`;
  if (opts.body && !(opts.body instanceof FormData)) {
    headers['Content-Type'] = 'application/json';
    opts.body = JSON.stringify(opts.body);
  }
  const res = await fetch(path, { ...opts, headers });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = new Error(data.error || `HTTP ${res.status}`);
    err.status = res.status;
    if (res.status === 401 && state.token && state.user) {
      logout();
      toast('Your session has expired. Please sign in again.', 'error');
    }
    throw err;
  }
  return data;
}

function toast(message, kind = 'ok') {
  const el = document.createElement('div');
  el.className = `toast ${kind === 'error' ? 'error' : ''}`;
  el.textContent = message;
  $('toasts').appendChild(el);
  setTimeout(() => el.remove(), kind === 'error' ? 7000 : 3500);
}

/** Runs an async UI action: disables its button, and surfaces any failure as a toast. */
async function run(btn, fn) {
  if (btn) btn.disabled = true;
  try {
    return await fn();
  } catch (err) {
    toast(err.message || 'Something went wrong', 'error');
    return undefined;
  } finally {
    if (btn) btn.disabled = false;
  }
}

async function copyText(text, btn) {
  let ok = false;
  try {
    await navigator.clipboard.writeText(text);
    ok = true;
  } catch {
    // Clipboard API needs HTTPS + permission; fall back to a hidden textarea.
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.style.cssText = 'position:fixed;opacity:0';
    document.body.appendChild(ta);
    ta.select();
    ok = document.execCommand('copy');
    ta.remove();
  }
  if (!ok) {
    toast('Copy failed. Select the text and copy it manually.', 'error');
    return;
  }
  const label = btn.dataset.label || btn.textContent;
  btn.dataset.label = label;
  btn.textContent = 'Copied ✓';
  btn.classList.add('copied');
  setTimeout(() => {
    btn.textContent = label;
    btn.classList.remove('copied');
  }, 1800);
}

const isAdminUser = () => state.user && (state.user.role === 'superadmin' || state.user.role === 'company_admin');

function escapeHtml(s) {
  return String(s ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function fmtTime(iso) {
  if (!iso) return 'Never';
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? iso : d.toLocaleString();
}

function timeAgo(iso) {
  const ms = Date.now() - Date.parse(iso);
  if (!iso || Number.isNaN(ms)) return 'never';
  const min = Math.floor(ms / 60000);
  if (min < 1) return 'just now';
  if (min < 60) return `${min} min ago`;
  const h = Math.floor(min / 60);
  if (h < 48) return `${h} h ago`;
  return `${Math.floor(h / 24)} days ago`;
}

function logout() {
  state.token = '';
  state.user = null;
  localStorage.removeItem('ra_token');
  document.querySelectorAll('.modal').forEach((m) => m.classList.add('hidden'));
  init();
}

/** Retries while the server is unreachable or starting (free Render plans sleep when idle). */
async function withWakeup(fn) {
  for (let attempt = 0; ; attempt++) {
    try {
      const out = await fn();
      $('auth-status').classList.add('hidden');
      return out;
    } catch (err) {
      const transient = !err.status || err.status >= 502;
      if (!transient || attempt >= 20) throw err;
      $('app-view').classList.add('hidden');
      $('auth-view').classList.remove('hidden');
      $('auth-status').textContent = 'Connecting to the server. This can take up to a minute if it was asleep…';
      $('auth-status').classList.remove('hidden');
      await new Promise((r) => setTimeout(r, 4000));
    }
  }
}

async function init() {
  if (state.token) {
    try {
      const me = await withWakeup(() => api('/api/auth/me'));
      state.user = me.user;
      state.company = me.company;
      showApp();
      return;
    } catch (err) {
      if (err.status !== 401) {
        showConnectionError(err);
        return;
      }
      state.token = '';
      localStorage.removeItem('ra_token');
    }
  }
  $('app-view').classList.add('hidden');
  $('auth-view').classList.remove('hidden');
  let status;
  try {
    status = await withWakeup(() => api('/api/auth/status'));
  } catch (err) {
    showConnectionError(err);
    return;
  }
  if (status.needsSetup) {
    $('setup-form').classList.remove('hidden');
    $('login-form').classList.add('hidden');
  } else {
    $('setup-form').classList.add('hidden');
    $('login-form').classList.remove('hidden');
  }
}

function showConnectionError(err) {
  $('app-view').classList.add('hidden');
  $('auth-view').classList.remove('hidden');
  $('auth-status').textContent = `Cannot reach the server (${err.message}). Reload the page to try again.`;
  $('auth-status').classList.remove('hidden');
}

function showApp() {
  $('auth-view').classList.add('hidden');
  $('app-view').classList.remove('hidden');
  $('user-name').textContent = state.user.name;
  $('user-meta').textContent = `${state.company?.name || ''} · ${state.user.role}`;

  const isSuper = state.user.role === 'superadmin';
  const isAdmin = isSuper || state.user.role === 'company_admin';

  $('nav-companies').classList.toggle('hidden', !isAdmin);
  $('nav-firmware').classList.toggle('hidden', !isAdmin);
  $('open-register-device-btn').classList.toggle('hidden', !isAdmin);
  $('create-company-form').classList.toggle('hidden', !isSuper);
  $('upload-fw-card').classList.toggle('hidden', !isSuper);
  $('reg-company-wrap').classList.toggle('hidden', !isSuper);
  $('role-superadmin').hidden = !isSuper;
  $('role-superadmin').disabled = !isSuper;

  refreshAll();
}

async function refreshAll({ quiet = false } = {}) {
  if (!state.user) return;
  try {
    await loadAll({ quiet });
    $('last-refresh').textContent = `Updated ${new Date().toLocaleTimeString()}`;
  } catch (err) {
    if (!state.user) return; // signed out meanwhile
    $('last-refresh').textContent = 'Update failed, retrying…';
    if (!quiet) toast(`Could not refresh: ${err.message}`, 'error');
  }
}

async function loadAll({ quiet }) {
  const isAdmin = isAdminUser();
  const [devRes, alertRes, relRes] = await Promise.all([
    api('/api/devices'),
    api(`/api/alerts?unacknowledged=${$('alerts-open-only').checked ? '1' : '0'}`),
    api('/api/firmware/releases'),
  ]);
  state.devices = devRes.devices || [];
  state.alerts = alertRes.alerts || [];
  state.releases = relRes.releases || [];

  // Background refreshes skip the admin forms so they never reset what someone is typing.
  if (isAdmin && !quiet) {
    const [compRes, userRes] = await Promise.all([api('/api/companies'), api('/api/users')]);
    state.companies = compRes.companies || [];
    state.users = userRes.users || [];
  }

  renderFleet();
  renderAlerts();
  if (isAdmin) {
    if (!quiet) renderCompaniesAndUsers();
    renderFirmware();
  }
}

function renderFleet() {
  const q = ($('device-search').value || '').trim().toLowerCase();
  const filtered = state.devices.filter((d) => {
    if (!q) return true;
    return [d.name, d.deviceId, d.location, d.companyName, d.model]
      .join(' ')
      .toLowerCase()
      .includes(q);
  });

  const onlineCount = state.devices.filter((d) => d.online).length;
  const openAlerts = state.alerts.filter((a) => !a.acknowledged).length;
  const activeFw = state.releases.find((r) => r.is_active);

  $('kpi-total').textContent = String(state.devices.length);
  $('kpi-online').textContent = String(onlineCount);
  $('kpi-alerts').textContent = String(openAlerts);
  $('kpi-fw').textContent = activeFw ? `v${activeFw.version}` : 'None';

  const badge = $('nav-alert-badge');
  badge.textContent = String(openAlerts);
  badge.classList.toggle('hidden', openAlerts === 0);

  if (filtered.length === 0) {
    $('devices-grid').innerHTML = `
      <div class="panel-card" style="grid-column:1/-1;text-align:center;padding:40px;">
        <p class="muted">${
          q
            ? 'No devices match your search.'
            : isAdminUser()
              ? 'No devices yet. Click <strong>+ Register Device</strong> to add your first RoomAlert unit.'
              : 'No devices yet. Ask your company administrator to register one.'
        }</p>
      </div>`;
    return;
  }

  $('devices-grid').innerHTML = filtered
    .map((d) => {
      const sensors = d.latestReading?.sensors || [];
      const min = d.thresholds?.min ?? -55;
      const max = d.thresholds?.max ?? 125;
      const pills = sensors.length
        ? sensors
            .map((s) => {
              const alarm = s.conn && s.temp !== null && (s.temp > max || s.temp < min);
              const val = s.conn && s.temp !== null ? `${Number(s.temp).toFixed(1)}°C` : 'OFF';
              return `<div class="sensor-pill ${alarm ? 'alarm' : ''} ${!s.conn ? 'offline' : ''}">
                <span>${escapeHtml(s.name || `P${s.port}`)}</span>
                <strong>${val}</strong>
              </div>`;
            })
            .join('')
        : '<div class="muted small" style="margin:10px 0;">Waiting for first telemetry upload...</div>';

      const status = !d.lastSeenAt
        ? ['badge-info', 'WAITING']
        : d.online
          ? ['badge-online', 'ONLINE']
          : ['badge-danger', 'OFFLINE'];
      return `<div class="device-card" role="button" tabindex="0" data-device-id="${escapeHtml(d.deviceId)}">
        <div class="device-card-head">
          <div>
            <div class="device-title">${escapeHtml(d.name)}</div>
            <div class="device-sub">${escapeHtml(d.companyName)} · ${escapeHtml(d.location || d.deviceId)}</div>
          </div>
          <span class="badge ${status[0]}">${status[1]}</span>
        </div>
        <div class="sensor-pills">${pills}</div>
        <div class="device-foot">
          <span>${escapeHtml(d.model || 'RoomAlert')} · fw ${escapeHtml(d.fwVersion || '—')}</span>
          <span title="${escapeHtml(fmtTime(d.lastSeenAt))}">Seen ${escapeHtml(timeAgo(d.lastSeenAt))}</span>
        </div>
      </div>`;
    })
    .join('');

  document.querySelectorAll('.device-card').forEach((el) => {
    el.addEventListener('click', () => openDeviceDetail(el.dataset.deviceId));
    el.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        openDeviceDetail(el.dataset.deviceId);
      }
    });
  });
}

function renderAlerts() {
  if (state.alerts.length === 0) {
    $('alerts-tbody').innerHTML =
      '<tr><td colspan="7" class="muted" style="text-align:center;padding:24px;">No alerts to display.</td></tr>';
    return;
  }
  const canAck = isAdminUser();
  $('alerts-tbody').innerHTML = state.alerts
    .map((a) => {
      const offline = a.threshold_type === 'offline';
      const condition = offline
        ? `<span class="badge badge-warning">OFFLINE (over ${a.threshold_value} min)</span>`
        : `<span class="badge badge-danger">${a.threshold_type === 'high' ? 'TOO HOT' : 'TOO COLD'} (${a.threshold_type === 'high' ? 'above' : 'below'} ${a.threshold_value}°C)</span>`;
      const live = a.resolved_at
        ? `<span class="badge badge-online" title="${escapeHtml(fmtTime(a.resolved_at))}">Recovered</span>`
        : '<span class="badge badge-danger">Ongoing</span>';
      const ack = a.acknowledged
        ? '<span class="badge badge-offline">Acknowledged</span>'
        : canAck
          ? `<button class="btn btn-secondary btn-sm" data-ack="${a.id}">Acknowledge</button>`
          : '';
      return `<tr>
      <td>${escapeHtml(fmtTime(a.created_at))}</td>
      <td>${escapeHtml(a.company_name)}</td>
      <td><strong>${escapeHtml(a.device_name || a.device_id)}</strong><div class="muted small">${escapeHtml(a.device_id)}</div></td>
      <td>${offline ? 'Whole device' : `${escapeHtml(a.zone_name)} (P${a.port})`}</td>
      <td><strong>${a.temp !== null && a.temp !== undefined ? `${Number(a.temp).toFixed(1)}°C` : '—'}</strong></td>
      <td>${condition}</td>
      <td>${live} ${ack}</td>
    </tr>`;
    })
    .join('');

  document.querySelectorAll('[data-ack]').forEach((btn) => {
    btn.addEventListener('click', () =>
      run(btn, async () => {
        await api(`/api/alerts/${btn.dataset.ack}/ack`, { method: 'POST' });
        await refreshAll({ quiet: true });
      }),
    );
  });
}

function renderCompaniesAndUsers() {
  $('companies-tbody').innerHTML = state.companies
    .map(
      (c) => `<tr>
      <td><strong>${escapeHtml(c.name)}</strong><div class="muted small">${escapeHtml(c.slug)}</div></td>
      <td><span class="badge badge-info">${escapeHtml(c.plan)}</span></td>
      <td>${c.device_count}</td>
      <td>${c.user_count}</td>
      <td><span class="copy-row" style="justify-content:flex-start;">
        <input class="minutes-input" type="number" min="0" max="10080" value="${Number(c.offline_alert_minutes ?? 15)}"
          data-offline-company="${c.id}" aria-label="Minutes without data before an offline alert (0 turns it off)"
          title="Minutes without data before an offline alert. 0 turns it off." />
        <span class="muted small">min</span></span></td>
    </tr>`,
    )
    .join('');
  document.querySelectorAll('[data-offline-company]').forEach((input) => {
    input.addEventListener('change', () =>
      run(null, async () => {
        const minutes = Number(input.value);
        await api(`/api/companies/${input.dataset.offlineCompany}`, {
          method: 'PATCH',
          body: { offlineAlertMinutes: minutes },
        });
        toast(minutes === 0 ? 'Offline alerts turned off' : `Offline alerts after ${minutes} minutes`);
      }),
    );
  });

  const opts = state.companies
    .map((c) => `<option value="${c.id}">${escapeHtml(c.name)}</option>`)
    .join('');
  $('new-user-company').innerHTML = opts;
  $('reg-company').innerHTML = opts;

  $('users-tbody').innerHTML = state.users
    .map(
      (u) => `<tr>
      <td><strong>${escapeHtml(u.name)}</strong></td>
      <td>${escapeHtml(u.email)}</td>
      <td>${escapeHtml(u.company_name)}</td>
      <td><span class="badge badge-info">${escapeHtml(u.role)}</span></td>
      <td>${
        u.id === state.user.userId || (u.role === 'superadmin' && state.user.role !== 'superadmin')
          ? ''
          : `<button class="btn btn-danger btn-sm" data-del-user="${u.id}" data-email="${escapeHtml(u.email)}">Remove</button>`
      }</td>
    </tr>`,
    )
    .join('');
  document.querySelectorAll('[data-del-user]').forEach((btn) => {
    btn.addEventListener('click', () => {
      if (!confirm(`Remove ${btn.dataset.email}? They will no longer be able to sign in.`)) return;
      run(btn, async () => {
        await api(`/api/users/${btn.dataset.delUser}`, { method: 'DELETE' });
        toast('User removed');
        await refreshAll();
      });
    });
  });
}

function renderFirmware() {
  const isSuper = state.user.role === 'superadmin';
  if (state.releases.length === 0) {
    $('fw-tbody').innerHTML =
      '<tr><td colspan="5" class="muted" style="text-align:center;padding:20px;">No OTA releases published yet.</td></tr>';
    return;
  }
  $('fw-tbody').innerHTML = state.releases
    .map(
      (r) => `<tr>
      <td><strong>v${escapeHtml(r.version)}</strong><div class="muted small">${escapeHtml(r.notes || '')}</div></td>
      <td><code>${escapeHtml(r.model_filter)}</code></td>
      <td>${r.size_bytes ? `${Math.round(r.size_bytes / 1024)} KB` : 'External'}<div class="muted small"><code>${escapeHtml(r.md5.slice(0, 12))}…</code></div></td>
      <td><span class="badge ${r.is_active ? 'badge-online' : 'badge-offline'}">${r.is_active ? 'ACTIVE' : 'PAUSED'}</span></td>
      <td>${
        isSuper
          ? `<button class="btn btn-secondary btn-sm" data-toggle-fw="${r.id}" data-active="${r.is_active ? '0' : '1'}">${r.is_active ? 'Pause' : 'Activate'}</button>`
          : '—'
      }</td>
    </tr>`,
    )
    .join('');

  document.querySelectorAll('[data-toggle-fw]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const activate = btn.dataset.active === '1';
      if (activate && !confirm('Activate this release? Matching devices will install it at their next check.')) return;
      run(btn, async () => {
        await api(`/api/firmware/releases/${btn.dataset.toggleFw}`, {
          method: 'PATCH',
          body: { isActive: activate },
        });
        await refreshAll({ quiet: true });
      });
    });
  });
}

async function openDeviceDetail(deviceId) {
  state.selectedDeviceId = deviceId;
  const dev = state.devices.find((d) => d.deviceId === deviceId);
  if (!dev) return;

  $('detail-title').textContent = dev.name;
  $('detail-sub').textContent = `${dev.deviceId} · ${dev.companyName} · ${dev.model} · fw ${dev.fwVersion || '—'}`;
  $('detail-meta').textContent = `MAC: ${dev.mac || '—'} · Key Prefix: ${dev.apiKeyPrefix || '—'} · Relay: ${dev.relayState ? 'ON' : 'OFF'}${
    dev.rssi !== null && dev.rssi !== undefined ? ` · Wi-Fi: ${dev.rssi} dBm` : ''
  }${dev.lastIp ? ` · LAN IP: ${dev.lastIp}` : ''} · Last seen ${timeAgo(dev.lastSeenAt)}`;

  const sensors = dev.latestReading?.sensors || [];
  $('detail-sensors').innerHTML = sensors.length
    ? sensors
        .map(
          (s) => `<div class="sensor-pill">
          <span>${escapeHtml(s.name)}</span>
          <strong>${s.conn && s.temp !== null ? `${Number(s.temp).toFixed(1)}°C` : 'OFF'}</strong>
        </div>`,
        )
        .join('')
    : '<div class="muted small">No readings yet.</div>';

  const isAdmin = isAdminUser();
  $('edit-device-form').classList.toggle('hidden', !isAdmin);
  $('edit-name').value = dev.name;
  $('edit-location').value = dev.location || '';
  $('rotate-key-btn').classList.toggle('hidden', !isAdmin);
  $('delete-device-btn').classList.toggle('hidden', !isAdmin);

  $('detail-modal').classList.remove('hidden');

  chart.hidden = new Set();
  await loadHistory();
}

// ---------------------------------------------------------------------------
// History chart: one line per zone. Colour is fixed per probe port (never
// re-assigned when a zone is hidden). Palette checked for colour-blind safety.
// ---------------------------------------------------------------------------
const PORT_COLORS = ['#257de0', '#f47230', '#00b894', '#f2a600', '#ee7fac', '#008a17'];
const portColor = (port) => PORT_COLORS[(port - 1) % PORT_COLORS.length];
const chart = { range: '24h', readings: [], thresholds: null, hidden: new Set(), stride: 1, req: 0 };

/** Selected range as { from, to } ISO strings, or null while a custom range is incomplete. */
function currentRange() {
  if (chart.range === 'custom') {
    const from = $('range-from').value;
    const to = $('range-to').value;
    if (!from || !to || from > to) return null;
    return { from: new Date(`${from}T00:00:00`).toISOString(), to: new Date(`${to}T23:59:59.999`).toISOString() };
  }
  const hours = { '24h': 24, '7d': 168, '30d': 720 }[chart.range];
  const now = Date.now();
  return { from: new Date(now - hours * 3600e3).toISOString(), to: new Date(now).toISOString() };
}

async function loadHistory() {
  const range = currentRange();
  $('export-csv-btn').disabled = !range;
  if (!range) {
    $('detail-chart-note').textContent = 'Pick a start and end date.';
    return;
  }
  const deviceId = state.selectedDeviceId;
  const req = ++chart.req; // ignore replies for a device/range the user already left
  $('detail-chart-note').textContent = 'Loading…';
  try {
    const qs = new URLSearchParams({ deviceId, ...range, limit: '500', sample: '1' });
    const tel = await api(`/api/telemetry?${qs}`);
    if (req !== chart.req) return;
    chart.readings = (tel.readings || []).reverse();
    chart.stride = tel.stride || 1;
    chart.thresholds = state.devices.find((d) => d.deviceId === deviceId)?.thresholds || null;
    renderHistory();
  } catch (err) {
    if (req === chart.req) $('detail-chart-note').textContent = `Could not load history: ${err.message}`;
  }
}

function chartSeries() {
  const byPort = new Map();
  chart.readings.forEach((r, i) => {
    const t = Date.parse(r.createdAt);
    for (const s of r.sensors || []) {
      if (!byPort.has(s.port)) byPort.set(s.port, { port: s.port, name: s.name, points: [] });
      const e = byPort.get(s.port);
      e.name = s.name || `Port ${s.port}`;
      if (s.conn && s.temp !== null) e.points.push({ t, i, v: Number(s.temp) });
    }
  });
  return [...byPort.values()].filter((e) => e.points.length).sort((a, b) => a.port - b.port);
}

function niceTicks(min, max, count) {
  const raw = (max - min) / count;
  const mag = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 5, 10].map((m) => m * mag).find((x) => x >= raw);
  const ticks = [];
  for (let v = Math.ceil(min / step) * step; v <= max + 1e-9; v += step) ticks.push(Number(v.toFixed(6)));
  return ticks;
}

function renderHistory() {
  const series = chartSeries();
  $('detail-legend').innerHTML = series
    .map(
      (s) => `<button type="button" data-port="${s.port}" aria-pressed="${!chart.hidden.has(s.port)}"
        class="${chart.hidden.has(s.port) ? 'off' : ''}" title="Show or hide this zone">
        <i style="background:${portColor(s.port)}"></i>${escapeHtml(s.name)}</button>`,
    )
    .join('');
  $('detail-legend').querySelectorAll('button').forEach((b) =>
    b.addEventListener('click', () => {
      const port = Number(b.dataset.port);
      if (chart.hidden.has(port)) chart.hidden.delete(port);
      else chart.hidden.add(port);
      renderHistory();
    }),
  );
  renderHistoryTable(series);

  const box = $('detail-chart');
  const visible = series.filter((s) => !chart.hidden.has(s.port));
  if (!series.length || chart.readings.length < 2) {
    box.innerHTML = '';
    $('detail-chart-note').textContent = 'Not enough readings in this period yet.';
    return;
  }
  $('detail-chart-note').textContent =
    chart.stride > 1
      ? `Showing 1 of every ${chart.stride} readings. Short spikes may be missing here; the CSV has every reading.`
      : `${chart.readings.length} readings.`;
  if (!visible.length) {
    box.innerHTML = '<div class="muted small">All zones are hidden. Click a zone above to show it.</div>';
    return;
  }

  const w = Math.max(320, box.clientWidth || 680);
  const h = 250;
  const m = { l: 40, r: 14, t: 14, b: 26 };
  const t0 = Date.parse(chart.readings[0].createdAt);
  const t1 = Math.max(Date.parse(chart.readings.at(-1).createdAt), t0 + 1000);
  const vals = visible.flatMap((s) => s.points.map((p) => p.v));
  let lo = Math.min(...vals);
  let hi = Math.max(...vals);
  // Draw a limit only when it is near the data, so a far-off one can't flatten the lines.
  const span = Math.max(hi - lo, 2);
  const limits = [];
  if (chart.thresholds) {
    const { min, max } = chart.thresholds;
    if (Number.isFinite(max) && max > lo - span * 1.5 && max < hi + span * 1.5) limits.push(['Max', max]);
    if (Number.isFinite(min) && min > lo - span * 1.5 && min < hi + span * 1.5) limits.push(['Min', min]);
  }
  for (const [, v] of limits) {
    lo = Math.min(lo, v);
    hi = Math.max(hi, v);
  }
  const padV = Math.max((hi - lo) * 0.08, 0.5);
  lo -= padV;
  hi += padV;
  const x = (t) => m.l + ((t - t0) / (t1 - t0)) * (w - m.l - m.r);
  const y = (v) => h - m.b - ((v - lo) / (hi - lo)) * (h - m.t - m.b);

  // A silence much longer than the usual interval is a gap, not a straight line.
  const times = chart.readings.map((r) => Date.parse(r.createdAt));
  const steps = times.slice(1).map((t, i) => t - times[i]).sort((a, b) => a - b);
  const gap = Math.max((steps[Math.floor(steps.length / 2)] || 0) * 4, 60e3);

  const long = t1 - t0 > 36 * 3600e3;
  const fmtTick = (t) =>
    new Date(t).toLocaleString([], long ? { month: 'short', day: 'numeric' } : { hour: '2-digit', minute: '2-digit' });
  const nx = w < 480 ? 3 : 5;
  const xTicks = Array.from({ length: nx }, (_, i) => t0 + ((t1 - t0) * i) / (nx - 1));
  const text = 'font-size="11" fill="#666666"';

  const lines = visible
    .map((s) => {
      let d = '';
      let dots = '';
      s.points.forEach((p, i) => {
        const prev = s.points[i - 1];
        const next = s.points[i + 1];
        const broken = !prev || p.t - prev.t > gap;
        d += `${broken ? 'M' : 'L'}${x(p.t).toFixed(1)},${y(p.v).toFixed(1)}`;
        if (broken && (!next || next.t - p.t > gap)) {
          dots += `<circle cx="${x(p.t).toFixed(1)}" cy="${y(p.v).toFixed(1)}" r="4" fill="${portColor(s.port)}" />`;
        }
      });
      return `<path d="${d}" fill="none" stroke="${portColor(s.port)}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round" />${dots}`;
    })
    .join('');

  box.innerHTML = `
    <svg viewBox="0 0 ${w} ${h}" height="${h}" role="img" aria-label="Temperature history for ${visible.length} zones">
      ${niceTicks(lo, hi, 5)
        .map(
          (v) => `<line x1="${m.l}" x2="${w - m.r}" y1="${y(v)}" y2="${y(v)}" stroke="#eceff3" />
          <text x="${m.l - 7}" y="${y(v) + 4}" text-anchor="end" ${text}>${v}°</text>`,
        )
        .join('')}
      ${xTicks
        .map(
          (t, i) =>
            `<text x="${x(t)}" y="${h - 8}" text-anchor="${i === 0 ? 'start' : i === nx - 1 ? 'end' : 'middle'}" ${text}>${escapeHtml(fmtTick(t))}</text>`,
        )
        .join('')}
      ${limits
        .map(
          ([label, v]) => `<line x1="${m.l}" x2="${w - m.r}" y1="${y(v)}" y2="${y(v)}" stroke="#dc3c3d" stroke-dasharray="5 4" />
          <text x="${w - m.r}" y="${label === 'Max' ? y(v) - 5 : y(v) + 13}" text-anchor="end" ${text}>${label} limit ${v}°C</text>`,
        )
        .join('')}
      ${lines}
      <g id="chart-cursor" visibility="hidden"></g>
    </svg>
    <div id="chart-tip" class="chart-tip hidden"></div>`;

  const svg = box.querySelector('svg');
  const cursor = $('chart-cursor');
  const tip = $('chart-tip');
  const hide = () => {
    cursor.setAttribute('visibility', 'hidden');
    tip.classList.add('hidden');
  };
  svg.addEventListener('pointermove', (e) => {
    const rect = svg.getBoundingClientRect();
    const t = t0 + (((e.clientX - rect.left) * (w / rect.width) - m.l) / (w - m.l - m.r)) * (t1 - t0);
    let best = 0;
    times.forEach((v, i) => {
      if (Math.abs(v - t) < Math.abs(times[best] - t)) best = i;
    });
    const px = x(times[best]);
    const at = visible.map((s) => ({ s, p: s.points.find((p) => p.i === best) }));
    cursor.innerHTML =
      `<line x1="${px}" x2="${px}" y1="${m.t}" y2="${h - m.b}" stroke="#94a3b8" />` +
      at
        .filter((a) => a.p)
        .map(({ s, p }) => `<circle cx="${px}" cy="${y(p.v)}" r="4.5" fill="${portColor(s.port)}" stroke="#fff" stroke-width="2" />`)
        .join('');
    cursor.setAttribute('visibility', 'visible');
    tip.innerHTML =
      `<div class="muted">${escapeHtml(new Date(times[best]).toLocaleString())}</div>` +
      at
        .map(
          ({ s, p }) =>
            `<div><i style="background:${portColor(s.port)}"></i>${escapeHtml(s.name)}<strong>${p ? `${p.v.toFixed(1)}°C` : 'No reading'}</strong></div>`,
        )
        .join('');
    tip.classList.remove('hidden');
    const cx = (px / w) * rect.width;
    tip.style.left = `${cx + tip.offsetWidth + 16 > rect.width ? Math.max(0, cx - tip.offsetWidth - 12) : cx + 12}px`;
  });
  svg.addEventListener('pointerleave', hide);
}

function renderHistoryTable(series) {
  const rows = chart.readings.slice(-100).reverse();
  $('detail-table').innerHTML = rows.length
    ? `<table><thead><tr><th>Time</th>${series.map((s) => `<th>${escapeHtml(s.name)}</th>`).join('')}</tr></thead><tbody>${rows
        .map((r) => {
          const by = new Map((r.sensors || []).map((s) => [s.port, s]));
          return `<tr><td>${escapeHtml(fmtTime(r.createdAt))}</td>${series
            .map((s) => {
              const v = by.get(s.port);
              return `<td>${v && v.conn && v.temp !== null ? Number(v.temp).toFixed(1) : '—'}</td>`;
            })
            .join('')}</tr>`;
        })
        .join('')}</tbody></table>`
    : '<p class="muted small">No readings in this period.</p>';
}

async function exportCsv() {
  const range = currentRange();
  if (!range) return;
  const qs = new URLSearchParams({ deviceId: state.selectedDeviceId, ...range });
  const res = await fetch(`/api/telemetry/export?${qs}`, { headers: { Authorization: `Bearer ${state.token}` } });
  if (!res.ok) {
    const data = await res.json().catch(() => ({}));
    throw new Error(data.error || `Export failed (HTTP ${res.status})`);
  }
  const url = URL.createObjectURL(await res.blob());
  const a = document.createElement('a');
  a.href = url;
  a.download = /filename="([^"]+)"/.exec(res.headers.get('Content-Disposition') || '')?.[1] || 'telemetry.csv';
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
  const cap = res.headers.get('X-Export-Truncated');
  if (cap) toast(`Only the first ${Number(cap).toLocaleString()} readings were exported. Choose a shorter period for the rest.`, 'error');
  else toast('CSV downloaded');
}

/** Shows URL / ID / one-time key with copy buttons (after registering or rotating). */
function showCredentials(title, deviceId, deviceKey) {
  $('reg-title').textContent = title;
  $('reg-success-title').textContent = title === 'New Device Key' ? 'New key created.' : 'Device Registered!';
  $('register-device-form').classList.add('hidden');
  $('reg-success').classList.remove('hidden');
  $('reg-out-url').textContent = window.location.origin;
  $('reg-out-id').textContent = deviceId;
  $('reg-out-key').textContent = deviceKey;
  $('register-modal').classList.remove('hidden');
}

// Event Listeners
$('setup-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  $('setup-error').classList.add('hidden');
  try {
    const res = await api('/api/auth/setup', {
      method: 'POST',
      body: {
        companyName: $('setup-company').value,
        name: $('setup-name').value,
        email: $('setup-email').value,
        password: $('setup-password').value,
      },
    });
    state.token = res.token;
    localStorage.setItem('ra_token', res.token);
    init();
  } catch (err) {
    $('setup-error').textContent = err.message;
    $('setup-error').classList.remove('hidden');
  }
});

$('login-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  $('login-error').classList.add('hidden');
  try {
    const res = await api('/api/auth/login', {
      method: 'POST',
      body: { email: $('login-email').value, password: $('login-password').value },
    });
    state.token = res.token;
    localStorage.setItem('ra_token', res.token);
    init();
  } catch (err) {
    $('login-error').textContent = err.message;
    $('login-error').classList.remove('hidden');
  }
});

$('logout-btn').addEventListener('click', logout);
$('refresh-btn').addEventListener('click', () => run($('refresh-btn'), refreshAll));
$('device-search').addEventListener('input', renderFleet);
$('alerts-open-only').addEventListener('change', () => refreshAll({ quiet: true }));

document.querySelectorAll('[data-copy]').forEach((btn) => {
  btn.addEventListener('click', () => copyText($(btn.dataset.copy).textContent, btn));
});
$('copy-all-btn').addEventListener('click', () =>
  copyText(
    `Cloud Server URL: ${$('reg-out-url').textContent}\nDevice ID: ${$('reg-out-id').textContent}\nDevice Key: ${$('reg-out-key').textContent}`,
    $('copy-all-btn'),
  ),
);

document.querySelectorAll('[data-range]').forEach((btn) => {
  btn.addEventListener('click', () => {
    chart.range = btn.dataset.range;
    document.querySelectorAll('[data-range]').forEach((b) => b.classList.toggle('active', b === btn));
    $('custom-range').classList.toggle('hidden', chart.range !== 'custom');
    loadHistory();
  });
});
$('range-from').addEventListener('change', loadHistory);
$('range-to').addEventListener('change', loadHistory);
$('export-csv-btn').addEventListener('click', () => run($('export-csv-btn'), exportCsv));

$('edit-device-form').addEventListener('submit', (e) => {
  e.preventDefault();
  run(e.submitter, async () => {
    await api(`/api/devices/${encodeURIComponent(state.selectedDeviceId)}`, {
      method: 'PATCH',
      body: { name: $('edit-name').value, location: $('edit-location').value },
    });
    $('detail-title').textContent = $('edit-name').value;
    toast('Device updated');
    await refreshAll({ quiet: true });
  });
});

$('open-password-btn').addEventListener('click', () => {
  $('password-form').reset();
  $('pw-error').classList.add('hidden');
  $('password-modal').classList.remove('hidden');
});
$('password-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const fail = (msg) => {
    $('pw-error').textContent = msg;
    $('pw-error').classList.remove('hidden');
  };
  if ($('pw-new').value !== $('pw-confirm').value) return fail('The new passwords do not match.');
  try {
    await api('/api/auth/password', {
      method: 'POST',
      body: { currentPassword: $('pw-current').value, newPassword: $('pw-new').value },
    });
    $('password-modal').classList.add('hidden');
    toast('Password updated');
  } catch (err) {
    fail(err.message);
  }
});

function closeModal(id) {
  $(id).classList.add('hidden');
  if (id === 'register-modal') $('reg-out-key').textContent = ''; // don't leave the secret in the page
}
document.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape') return;
  const open = [...document.querySelectorAll('.modal:not(.hidden)')].pop();
  // Never dismiss a one-time key by accident; that dialog closes with its Done button.
  if (open && !(open.id === 'register-modal' && !$('reg-success').classList.contains('hidden'))) closeModal(open.id);
});
window.addEventListener('resize', () => {
  if (!$('detail-modal').classList.contains('hidden') && chart.readings.length) renderHistory();
});
// Keep the fleet view live while the tab is visible.
setInterval(() => {
  if (state.user && !document.hidden) refreshAll({ quiet: true });
}, 30_000);

document.querySelectorAll('.nav-item').forEach((btn) => {
  btn.addEventListener('click', () => {
    const tab = btn.dataset.tab;
    state.activeTab = tab;
    document.querySelectorAll('.nav-item').forEach((b) => b.classList.toggle('active', b === btn));
    document.querySelectorAll('.tab-panel').forEach((p) => p.classList.add('hidden'));
    $(`tab-${tab}`).classList.remove('hidden');
    const titles = {
      fleet: ['Fleet Overview', 'Real-time multi-site temperature monitoring'],
      alerts: ['Alerts', 'Temperature limits exceeded and devices that stopped reporting'],
      companies: ['Companies & Access', 'Manage client organizations and user accounts'],
      firmware: ['OTA Firmware', 'Publish and manage remote ESP32 software updates'],
    };
    $('page-title').textContent = titles[tab][0];
    $('page-subtitle').textContent = titles[tab][1];
  });
});

$('open-register-device-btn').addEventListener('click', () => {
  $('register-device-form').reset();
  $('reg-title').textContent = 'Register RoomAlert Device';
  $('register-device-form').classList.remove('hidden');
  $('reg-success').classList.add('hidden');
  $('reg-error').classList.add('hidden');
  $('register-modal').classList.remove('hidden');
});

document.querySelectorAll('[data-close-modal]').forEach((btn) => {
  btn.addEventListener('click', () => closeModal(btn.dataset.closeModal));
});

$('register-device-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  $('reg-error').classList.add('hidden');
  try {
    const res = await api('/api/devices', {
      method: 'POST',
      body: {
        companyId: $('reg-company').value || undefined,
        deviceId: $('reg-device-id').value,
        name: $('reg-name').value,
        location: $('reg-location').value,
        numSensors: Number($('reg-sensors').value),
      },
    });
    showCredentials('Device Registered', res.device.deviceId, res.deviceKey);
    refreshAll();
  } catch (err) {
    $('reg-error').textContent = err.message;
    $('reg-error').classList.remove('hidden');
  }
});

$('create-company-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  await run(e.submitter, async () => {
    await api('/api/companies', {
      method: 'POST',
      body: { name: $('new-company-name').value, plan: $('new-company-plan').value },
    });
    $('new-company-name').value = '';
    toast('Company added');
    await refreshAll();
  });
});

$('create-user-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const companyId = $('new-user-company').value;
  await run(e.submitter, async () => {
    await api(`/api/companies/${companyId}/users`, {
      method: 'POST',
      body: {
        name: $('new-user-name').value,
        email: $('new-user-email').value,
        password: $('new-user-password').value,
        role: $('new-user-role').value,
      },
    });
    $('create-user-form').reset();
    toast('User created');
    await refreshAll();
  });
});

$('upload-fw-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  $('fw-error').classList.add('hidden');
  const file = $('fw-file').files[0];
  if (!file) return;
  const fd = new FormData();
  fd.append('version', $('fw-version').value);
  fd.append('modelFilter', $('fw-model').value);
  fd.append('notes', $('fw-notes').value);
  fd.append('firmware', file);
  try {
    await api('/api/firmware/releases', { method: 'POST', body: fd });
    $('upload-fw-form').reset();
    toast('Firmware release published');
    refreshAll();
  } catch (err) {
    $('fw-error').textContent = err.message;
    $('fw-error').classList.remove('hidden');
  }
});

$('rotate-key-btn').addEventListener('click', () => {
  if (!state.selectedDeviceId) return;
  if (!confirm('Create a new key? The device stops reporting until you enter the new key on it.')) return;
  run($('rotate-key-btn'), async () => {
    const res = await api(`/api/devices/${encodeURIComponent(state.selectedDeviceId)}/rotate-key`, { method: 'POST' });
    $('detail-modal').classList.add('hidden');
    showCredentials('New Device Key', res.deviceId, res.deviceKey);
    await refreshAll({ quiet: true });
  });
});

$('delete-device-btn').addEventListener('click', () => {
  if (!state.selectedDeviceId) return;
  if (!confirm(`Delete device ${state.selectedDeviceId} and stop accepting its data? This cannot be undone.`)) return;
  run($('delete-device-btn'), async () => {
    await api(`/api/devices/${encodeURIComponent(state.selectedDeviceId)}`, { method: 'DELETE' });
    $('detail-modal').classList.add('hidden');
    toast('Device deleted');
    await refreshAll({ quiet: true });
  });
});

init();
