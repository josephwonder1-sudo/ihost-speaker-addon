// Claude connector for Home Assistant on the iHost: an MCP server (Streamable HTTP) that gives Claude
// the same powers it has through the browser: states, services, websocket/REST config, Supervisor, logs.
// Reachable only at /<secret>/mcp (or with "Authorization: Bearer <secret>"), and only while
// input_boolean.claude_remote_access is on (the kill switch in Home Assistant).
import http from 'node:http';
import fs from 'node:fs';
import crypto from 'node:crypto';
import WebSocket from 'ws';
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js';
import { z } from 'zod';

const OPT = (() => { try { return JSON.parse(fs.readFileSync('/data/options.json', 'utf8')); } catch { return {}; } })();
const PORT = Number(OPT.port || process.env.PORT || 8765);
const TOKEN = process.env.SUPERVISOR_TOKEN || process.env.HASSIO_TOKEN || ['/run/s6/container_environment/SUPERVISOR_TOKEN', '/var/run/s6/container_environment/SUPERVISOR_TOKEN']
  .map((f) => { try { return fs.readFileSync(f, 'utf8').trim(); } catch { return ''; } }).find(Boolean) || '';
const CORE = process.env.HA_CORE_URL || 'http://supervisor/core';
const SUP = process.env.HA_SUPERVISOR_URL || 'http://supervisor';
const SWITCH = 'input_boolean.claude_remote_access';
const MAX = 60000; // characters returned per tool call

// ---- secret (made once, kept in /data) ----
const SECRET_FILE = process.env.SECRET_FILE || '/data/secret';
let SECRET;
try { SECRET = fs.readFileSync(SECRET_FILE, 'utf8').trim(); } catch {}
if (!SECRET || OPT.new_secret) { SECRET = crypto.randomBytes(24).toString('base64url'); try { fs.writeFileSync(SECRET_FILE, SECRET, { mode: 0o600 }); } catch {} }

const log = (...a) => console.log(new Date().toISOString().slice(0, 19), ...a);
const clip = (v) => { const s = typeof v === 'string' ? v : JSON.stringify(v, null, 1); return s.length > MAX ? s.slice(0, MAX) + `\n…[cut, ${s.length} chars total — narrow the request]` : s; };
const ok = (v) => ({ content: [{ type: 'text', text: clip(v) }] });
const fail = (e) => ({ isError: true, content: [{ type: 'text', text: String(e && e.message || e) }] });

async function req(base, method, path, body, headers = {}) {
  const r = await fetch(base + path, { method, headers: { Authorization: `Bearer ${TOKEN}`, 'Content-Type': 'application/json', ...headers }, body: body === undefined ? undefined : (typeof body === 'string' ? body : JSON.stringify(body)) });
  const t = await r.text(); let j; try { j = JSON.parse(t); } catch { j = t; }
  if (!r.ok) throw new Error(`HTTP ${r.status} ${method} ${path}: ${typeof j === 'string' ? j.slice(0, 500) : JSON.stringify(j).slice(0, 500)}`);
  return j;
}
const core = (m, p, b) => req(CORE, m, p.startsWith('/api') ? p : '/api/' + p.replace(/^\//, ''), b);
const sup = (m, p, b, h) => req(SUP, m, p.startsWith('/') ? p : '/' + p, b, h);

// ---- one websocket call to Home Assistant ----
function ws(message, timeoutMs = 30000) {
  return new Promise((resolve, reject) => {
    const s = new WebSocket(CORE.replace(/^http/, 'ws') + '/websocket');
    const done = (f, v) => { clearTimeout(t); try { s.close(); } catch {} f(v); };
    const t = setTimeout(() => done(reject, new Error('websocket timeout')), timeoutMs);
    s.on('error', (e) => done(reject, e));
    s.on('message', (raw) => {
      const m = JSON.parse(raw.toString());
      if (m.type === 'auth_required') s.send(JSON.stringify({ type: 'auth', access_token: TOKEN }));
      else if (m.type === 'auth_invalid') done(reject, new Error('auth invalid'));
      else if (m.type === 'auth_ok') s.send(JSON.stringify({ ...message, id: 1 }));
      else if (m.id === 1 && m.type === 'result') m.success ? done(resolve, m.result) : done(reject, new Error(JSON.stringify(m.error)));
    });
  });
}

// ---- kill switch ----
async function allowed() {
  try { const s = await core('GET', `states/${SWITCH}`); return s.state === 'on'; }
  catch (e) {
    if (/HTTP 404/.test(String(e))) { // first start: create the switch, on
      try { await ws({ type: 'input_boolean/create', name: 'Claude remote access', icon: 'mdi:robot', initial: true }); await core('POST', 'services/input_boolean/turn_on', { entity_id: SWITCH }); log('created', SWITCH); return true; } catch (e2) { log('cannot create switch:', e2.message); }
    }
    log('kill-switch check failed:', String(e.message || e).slice(0, 200));
    return false;
  }
}

function buildServer() {
  const s = new McpServer({ name: 'home-assistant-ihost', version: '0.1.0' }, {
    instructions: 'Home Assistant on the user\'s SONOFF iHost (Fes, Morocco). Full admin access: states, services, websocket and REST config (automations, scripts, dashboards, registries), Supervisor (add-ons, logs). Ask the user before restarting the router, opening doors, deleting things or restarting Home Assistant. Prefer narrow queries (filters) to keep replies small.'
  });
  const tool = (name, description, shape, fn) => s.registerTool(name, { description, inputSchema: shape }, async (a) => {
    log('tool', name, JSON.stringify(a).slice(0, 300));
    try { return ok(await fn(a)); } catch (e) { log('error', name, e.message); return fail(e); }
  });

  tool('get_states', 'List entity states. filter = regex on entity_id or friendly name (case-insensitive). attributes=true adds attributes.',
    { filter: z.string().optional(), attributes: z.boolean().optional() },
    async ({ filter, attributes }) => {
      const all = await core('GET', 'states'); const rx = filter ? new RegExp(filter, 'i') : null;
      return all.filter((e) => !rx || rx.test(e.entity_id) || rx.test(e.attributes?.friendly_name || ''))
        .map((e) => attributes ? { entity_id: e.entity_id, state: e.state, attributes: e.attributes, last_changed: e.last_changed } : `${e.entity_id} = ${e.state}${e.attributes?.unit_of_measurement ? ' ' + e.attributes.unit_of_measurement : ''} (${e.attributes?.friendly_name || ''})`);
    });

  tool('call_service', 'Call a Home Assistant action/service, e.g. domain=light service=turn_on target={"entity_id":"light.office_light"}.',
    { domain: z.string(), service: z.string(), data: z.record(z.any()).optional(), target: z.record(z.any()).optional(), return_response: z.boolean().optional() },
    async ({ domain, service, data, target, return_response }) =>
      core('POST', `services/${domain}/${service}${return_response ? '?return_response' : ''}`, { ...(data || {}), ...(target || {}) }));

  tool('ha_ws', 'Send any Home Assistant websocket command, e.g. {"type":"config/entity_registry/list"}, {"type":"lovelace/config","url_path":"home-main"}, {"type":"zha/devices"}. Returns the result.',
    { message: z.record(z.any()) },
    async ({ message }) => ws(message));

  tool('ha_rest', 'Call the Home Assistant REST API, e.g. GET config/automation/config/<id>, POST config/automation/config/<id> with the automation, POST template, GET history/period/<iso>?filter_entity_id=…',
    { method: z.enum(['GET', 'POST', 'DELETE']), path: z.string(), body: z.any().optional() },
    async ({ method, path, body }) => core(method, path, body));

  tool('render_template', 'Render a Jinja template in Home Assistant (quick calculations over states).',
    { template: z.string() },
    async ({ template }) => core('POST', 'template', { template }));

  tool('supervisor', 'Call the Supervisor API, e.g. GET /addons, GET /addons/<slug>/info, POST /addons/<slug>/restart, POST /store/reload, GET /host/info, GET /network/info.',
    { method: z.enum(['GET', 'POST', 'DELETE']), endpoint: z.string(), body: z.any().optional() },
    async ({ method, endpoint, body }) => { const r = await sup(method, endpoint, body); return r && r.data !== undefined ? r.data : r; });

  tool('addon_logs', 'Read the last lines of an add-on log (slug like fe07730e_tailscale_ihost, or "core" / "supervisor" / "host").',
    { slug: z.string(), lines: z.number().int().min(1).max(500).optional() },
    async ({ slug, lines }) => {
      const path = ['core', 'supervisor', 'host'].includes(slug) ? `/${slug}/logs` : `/addons/${slug}/logs`;
      const r = await fetch(SUP + path, { headers: { Authorization: `Bearer ${TOKEN}`, Range: `entries=:-${lines || 80}:`, Accept: 'text/plain' } });
      return (await r.text()).replace(/\x1b\[[0-9;]*m/g, '');
    });
  return s;
}

// ---- HTTP server ----
const server = http.createServer(async (rq, rs) => {
  const url = new URL(rq.url, 'http://x');
  rs.on('finish', () => log('http', rq.method, url.pathname.replace(SECRET, '<secret>'), rs.statusCode, (rq.headers['user-agent'] || '').slice(0, 60), rq.headers.authorization ? 'auth-header' : ''));
  const bearer = (rq.headers.authorization || '').replace(/^Bearer\s+/i, '');
  const pathOk = url.pathname === `/${SECRET}/mcp` || url.pathname === `/${SECRET}/mcp/`;
  const bearerOk = url.pathname.replace(/\/$/, '') === '/mcp' && bearer.length === SECRET.length && crypto.timingSafeEqual(Buffer.from(bearer), Buffer.from(SECRET));
  if (url.pathname === '/health') { rs.writeHead(200).end('ok'); return; }
  if (!pathOk && !bearerOk) { rs.writeHead(404).end('not found'); return; }
  if (!(await allowed())) { rs.writeHead(403, { 'Content-Type': 'application/json' }).end(JSON.stringify({ error: 'Claude remote access is switched off in Home Assistant' })); return; }
  let body;
  if (rq.method === 'POST') { const chunks = []; for await (const c of rq) chunks.push(c); try { body = JSON.parse(Buffer.concat(chunks).toString() || 'null'); } catch { rs.writeHead(400).end('bad json'); return; } }
  try {
    const mcp = buildServer();
    const tr = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
    rs.on('close', () => { tr.close(); mcp.close(); });
    await mcp.connect(tr);
    await tr.handleRequest(rq, rs, body);
  } catch (e) { log('request error', e.message); if (!rs.headersSent) rs.writeHead(500).end('error'); }
});
server.listen(PORT, '0.0.0.0', () => {
  log(TOKEN ? 'Supervisor token: found' : 'Supervisor token: MISSING');
  log(`Claude connector listening on port ${PORT}`);
  log(`Connector path: /${SECRET}/mcp   (full URL = https://<this iHost's Tailscale name>.ts.net${''}/${SECRET}/mcp)`);
});
