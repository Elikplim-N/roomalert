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
    if (res.status === 401 && state.token) logout();
    throw new Error(data.error || `HTTP ${res.status}`);
  }
  return data;
}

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

function logout() {
  state.token = '';
  state.user = null;
  localStorage.removeItem('ra_token');
  init();
}

async function init() {
  if (state.token) {
    try {
      const me = await api('/api/auth/me');
      state.user = me.user;
      state.company = me.company;
      showApp();
      return;
    } catch {
      state.token = '';
      localStorage.removeItem('ra_token');
    }
  }
  $('app-view').classList.add('hidden');
  $('auth-view').classList.remove('hidden');
  const status = await api('/api/auth/status');
  if (status.needsSetup) {
    $('setup-form').classList.remove('hidden');
    $('login-form').classList.add('hidden');
  } else {
    $('setup-form').classList.add('hidden');
    $('login-form').classList.remove('hidden');
  }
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

  refreshAll();
}

async function refreshAll() {
  const isAdmin = state.user.role === 'superadmin' || state.user.role === 'company_admin';
  const [devRes, alertRes, relRes] = await Promise.all([
    api('/api/devices'),
    api(`/api/alerts?unacknowledged=${$('alerts-open-only').checked ? '1' : '0'}`),
    api('/api/firmware/releases'),
  ]);
  state.devices = devRes.devices || [];
  state.alerts = alertRes.alerts || [];
  state.releases = relRes.releases || [];

  if (isAdmin) {
    const [compRes, userRes] = await Promise.all([api('/api/companies'), api('/api/users')]);
    state.companies = compRes.companies || [];
    state.users = userRes.users || [];
  }

  renderFleet();
  renderAlerts();
  if (isAdmin) {
    renderCompaniesAndUsers();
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
        <p class="muted">No devices found. Click <strong>+ Register Device</strong> to onboard a RoomAlert unit.</p>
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

      return `<div class="device-card" data-device-id="${escapeHtml(d.deviceId)}">
        <div class="device-card-head">
          <div>
            <div class="device-title">${escapeHtml(d.name)}</div>
            <div class="device-sub">${escapeHtml(d.companyName)} · ${escapeHtml(d.location || d.deviceId)}</div>
          </div>
          <span class="badge ${d.online ? 'badge-online' : 'badge-offline'}">${d.online ? 'ONLINE' : 'OFFLINE'}</span>
        </div>
        <div class="sensor-pills">${pills}</div>
        <div class="device-foot">
          <span>${escapeHtml(d.model || 'RoomAlert')} · fw ${escapeHtml(d.fwVersion || '—')}</span>
          <span>Seen: ${escapeHtml(fmtTime(d.lastSeenAt))}</span>
        </div>
      </div>`;
    })
    .join('');

  document.querySelectorAll('.device-card').forEach((el) => {
    el.addEventListener('click', () => openDeviceDetail(el.dataset.deviceId));
  });
}

function renderAlerts() {
  if (state.alerts.length === 0) {
    $('alerts-tbody').innerHTML =
      '<tr><td colspan="7" class="muted" style="text-align:center;padding:24px;">No alerts to display.</td></tr>';
    return;
  }
  $('alerts-tbody').innerHTML = state.alerts
    .map(
      (a) => `<tr>
      <td>${escapeHtml(fmtTime(a.created_at))}</td>
      <td>${escapeHtml(a.company_name)}</td>
      <td><code>${escapeHtml(a.device_id)}</code></td>
      <td>${escapeHtml(a.zone_name)} (P${a.port})</td>
      <td><strong>${a.temp !== null ? `${Number(a.temp).toFixed(1)}°C` : '—'}</strong></td>
      <td><span class="badge badge-danger">${escapeHtml(a.threshold_type.toUpperCase())} (${a.threshold_value}°C)</span></td>
      <td>${
        a.acknowledged
          ? '<span class="badge badge-offline">Ack</span>'
          : `<button class="btn btn-secondary btn-sm" data-ack="${a.id}">Acknowledge</button>`
      }</td>
    </tr>`,
    )
    .join('');

  document.querySelectorAll('[data-ack]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      await api(`/api/alerts/${btn.dataset.ack}/ack`, { method: 'POST' });
      refreshAll();
    });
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
    </tr>`,
    )
    .join('');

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
    </tr>`,
    )
    .join('');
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
    btn.addEventListener('click', async () => {
      await api(`/api/firmware/releases/${btn.dataset.toggleFw}`, {
        method: 'PATCH',
        body: { isActive: btn.dataset.active === '1' },
      });
      refreshAll();
    });
  });
}

async function openDeviceDetail(deviceId) {
  state.selectedDeviceId = deviceId;
  const dev = state.devices.find((d) => d.deviceId === deviceId);
  if (!dev) return;

  $('detail-title').textContent = dev.name;
  $('detail-sub').textContent = `${dev.deviceId} · ${dev.companyName} · ${dev.model} · fw ${dev.fwVersion || '—'}`;
  $('detail-meta').textContent = `MAC: ${dev.mac || '—'} · Key Prefix: ${dev.apiKeyPrefix || '—'} · Relay: ${dev.relayState ? 'ON' : 'OFF'}`;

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

  const isAdmin = state.user.role === 'superadmin' || state.user.role === 'company_admin';
  $('rotate-key-btn').classList.toggle('hidden', !isAdmin);
  $('delete-device-btn').classList.toggle('hidden', !isAdmin);

  $('detail-modal').classList.remove('hidden');

  const tel = await api(`/api/telemetry?deviceId=${encodeURIComponent(deviceId)}&limit=50`);
  renderSvgChart(tel.readings || []);
}

function renderSvgChart(readings) {
  const container = $('detail-chart');
  const ordered = [...readings].reverse();
  const points = ordered
    .map((r, idx) => {
      const first = (r.sensors || []).find((s) => s.conn && s.temp !== null);
      return first ? { idx, temp: Number(first.temp), label: r.timestamp } : null;
    })
    .filter(Boolean);

  if (points.length < 2) {
    container.innerHTML = '<div class="muted small">Need at least 2 readings to plot trend chart.</div>';
    return;
  }

  const w = 680;
  const h = 180;
  const pad = 28;
  const temps = points.map((p) => p.temp);
  const minT = Math.min(...temps) - 1;
  const maxT = Math.max(...temps) + 1;
  const span = Math.max(maxT - minT, 1);

  const coords = points
    .map((p, i) => {
      const x = pad + (i / (points.length - 1)) * (w - pad * 2);
      const y = h - pad - ((p.temp - minT) / span) * (h - pad * 2);
      return `${x.toFixed(1)},${y.toFixed(1)}`;
    })
    .join(' ');

  container.innerHTML = `
    <svg viewBox="0 0 ${w} ${h}" style="width:100%;height:180px;display:block;">
      <line x1="${pad}" y1="${pad}" x2="${w - pad}" y2="${pad}" stroke="#e2e8f0" stroke-dasharray="4" />
      <line x1="${pad}" y1="${h - pad}" x2="${w - pad}" y2="${h - pad}" stroke="#e2e8f0" />
      <polyline fill="none" stroke="#10b981" stroke-width="2.5" points="${coords}" />
      <text x="${pad}" y="${pad - 6}" font-size="11" fill="#64748b">Max: ${Math.max(...temps).toFixed(1)}°C</text>
      <text x="${pad}" y="${h - 8}" font-size="11" fill="#64748b">Min: ${Math.min(...temps).toFixed(1)}°C (Port 1)</text>
    </svg>`;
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
$('refresh-btn').addEventListener('click', refreshAll);
$('device-search').addEventListener('input', renderFleet);
$('alerts-open-only').addEventListener('change', refreshAll);

document.querySelectorAll('.nav-item').forEach((btn) => {
  btn.addEventListener('click', () => {
    const tab = btn.dataset.tab;
    state.activeTab = tab;
    document.querySelectorAll('.nav-item').forEach((b) => b.classList.toggle('active', b === btn));
    document.querySelectorAll('.tab-panel').forEach((p) => p.classList.add('hidden'));
    $(`tab-${tab}`).classList.remove('hidden');
    const titles = {
      fleet: ['Fleet Overview', 'Real-time multi-site temperature monitoring'],
      alerts: ['Alerts', 'Temperature threshold breaches across your devices'],
      companies: ['Companies & Access', 'Manage client organizations and user accounts'],
      firmware: ['OTA Firmware', 'Publish and manage remote ESP32 software updates'],
    };
    $('page-title').textContent = titles[tab][0];
    $('page-subtitle').textContent = titles[tab][1];
  });
});

$('open-register-device-btn').addEventListener('click', () => {
  $('register-device-form').reset();
  $('register-device-form').classList.remove('hidden');
  $('reg-success').classList.add('hidden');
  $('reg-error').classList.add('hidden');
  $('register-modal').classList.remove('hidden');
});

document.querySelectorAll('[data-close-modal]').forEach((btn) => {
  btn.addEventListener('click', () => $(btn.dataset.closeModal).classList.add('hidden'));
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
    $('register-device-form').classList.add('hidden');
    $('reg-success').classList.remove('hidden');
    $('reg-out-url').textContent = window.location.origin;
    $('reg-out-id').textContent = res.device.deviceId;
    $('reg-out-key').textContent = res.deviceKey;
    refreshAll();
  } catch (err) {
    $('reg-error').textContent = err.message;
    $('reg-error').classList.remove('hidden');
  }
});

$('create-company-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  await api('/api/companies', {
    method: 'POST',
    body: { name: $('new-company-name').value, plan: $('new-company-plan').value },
  });
  $('new-company-name').value = '';
  refreshAll();
});

$('create-user-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const companyId = $('new-user-company').value;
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
  refreshAll();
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
    refreshAll();
  } catch (err) {
    $('fw-error').textContent = err.message;
    $('fw-error').classList.remove('hidden');
  }
});

$('rotate-key-btn').addEventListener('click', async () => {
  if (!state.selectedDeviceId) return;
  if (!confirm('Rotate this device key? The old key will immediately stop working.')) return;
  const res = await api(`/api/devices/${encodeURIComponent(state.selectedDeviceId)}/rotate-key`, {
    method: 'POST',
  });
  alert(`New Device Key (copy now):\n\n${res.deviceKey}`);
  refreshAll();
});

$('delete-device-btn').addEventListener('click', async () => {
  if (!state.selectedDeviceId) return;
  if (!confirm(`Delete device ${state.selectedDeviceId}?`)) return;
  await api(`/api/devices/${encodeURIComponent(state.selectedDeviceId)}`, { method: 'DELETE' });
  $('detail-modal').classList.add('hidden');
  refreshAll();
});

init();
