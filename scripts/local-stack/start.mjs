#!/usr/bin/env node
// =============================================================================
// PILE LOCALE DE DÉVELOPPEMENT ET DE TESTS E2E — JAMAIS EN PRODUCTION
// -----------------------------------------------------------------------------
// Reproduit localement, sans Docker, les briques Supabase utilisées par
// l'application, au-dessus des VRAIES migrations SQL :
//   • PostgreSQL éphémère (stub des schémas auth/storage + migrations + démo) ;
//   • passerelle HTTP compatible supabase-js : /rest/v1/rpc, /auth/v1,
//     /functions/v1 (justificatifs, file d'e-mails), /storage/v1 (URL signées) ;
//   • traitement de la file d'e-mails avec le MÊME code de rendu que l'Edge
//     Function, mais remise dans une boîte locale (.local-stack/outbox) au lieu
//     de Resend. Aucun e-mail n'est envoyé sur Internet.
// Comptes : un compte par rôle, mot de passe ALÉATOIRE généré à la création et
// écrit dans .local-stack/credentials.json (fichier ignoré par git).
// Usage : npm run local:stack [-- --reset] [-- --no-seed]
// =============================================================================
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import pg from 'pg';

const ROOT = path.resolve(import.meta.dirname, '../..');
const STATE = path.resolve(process.env.LOCAL_STACK_DIR ?? path.join(ROOT, '.local-stack'));
const API_PORT = Number(process.env.LOCAL_API_PORT ?? 54321);
const PG_PORT = Number(process.env.LOCAL_PG_PORT ?? 54330);
const SITE_URL = process.env.LOCAL_SITE_URL ?? 'http://localhost:5173';
const RESET = process.argv.includes('--reset');
const SEED = !process.argv.includes('--no-seed');
const SOCK = path.join(STATE, 'sock');
const PGDATA = path.join(STATE, 'pgdata');
const OUTBOX = path.join(STATE, 'outbox');
const STORAGE = path.join(STATE, 'storage');

const log = (...a) => console.log('[local-stack]', ...a);

// ------------------------------------------------------------ PostgreSQL ----
function pgBin(name) {
  const base = process.env.PG_BIN ?? fs.readdirSync('/usr/lib/postgresql').sort((a, b) => Number(b) - Number(a))
    .map((v) => `/usr/lib/postgresql/${v}/bin`).find((d) => fs.existsSync(path.join(d, 'initdb')));
  if (!base) throw new Error('PostgreSQL introuvable (définir PG_BIN).');
  return path.join(base, name);
}
const asPostgres = process.getuid?.() === 0 ? ['runuser', ['-u', 'postgres', '--']] : null;
function run(cmd, args, opts = {}) {
  const [c, a] = asPostgres ? [asPostgres[0], [...asPostgres[1], cmd, ...args]] : [cmd, args];
  const r = spawnSync(c, a, { stdio: opts.quiet ? 'pipe' : 'inherit', encoding: 'utf8', env: { ...process.env, ...opts.env } });
  if (r.status !== 0 && !opts.allowFail) throw new Error(`${cmd} ${args.join(' ')} a échoué\n${r.stderr ?? ''}`);
  return r;
}
function psqlFile(file) {
  run('psql', ['-X', '-q', '-v', 'ON_ERROR_STOP=1', '-h', SOCK, '-p', String(PG_PORT), '-U', 'postgres', '-d', 'mbn', '-f', file],
    { quiet: true, env: { PGOPTIONS: '-c client_min_messages=warning' } });
}

function startPostgres() {
  const fresh = RESET || !fs.existsSync(path.join(PGDATA, 'PG_VERSION'));
  if (RESET && fs.existsSync(STATE)) {
    run(pgBin('pg_ctl'), ['-D', PGDATA, '-m', 'immediate', 'stop'], { quiet: true, allowFail: true });
    fs.rmSync(STATE, { recursive: true, force: true });
  }
  fs.mkdirSync(SOCK, { recursive: true });
  fs.mkdirSync(OUTBOX, { recursive: true });
  fs.mkdirSync(STORAGE, { recursive: true });
  if (asPostgres) spawnSync('chown', ['-R', 'postgres:postgres', STATE]);
  if (fresh) {
    log('Initialisation de PostgreSQL…');
    run(pgBin('initdb'), ['-D', PGDATA, '-U', 'postgres', '--auth=trust', '--encoding=UTF8', '--locale=C.UTF-8'], { quiet: true });
  }
  run(pgBin('pg_ctl'), ['-D', PGDATA, '-m', 'fast', 'stop'], { quiet: true, allowFail: true });
  run(pgBin('pg_ctl'), ['-D', PGDATA, '-l', path.join(STATE, 'postgres.log'), '-w', '-o',
    `-p ${PG_PORT} -k ${SOCK} -c listen_addresses='' -c timezone=Europe/Paris -c wal_level=logical -c max_connections=60`, 'start'], { quiet: true });
  return fresh;
}

function applySchema() {
  run('psql', ['-X', '-q', '-h', SOCK, '-p', String(PG_PORT), '-U', 'postgres', '-d', 'postgres', '-c', 'create database mbn'], { quiet: true });
  log('Application du stub Supabase et des migrations…');
  psqlFile(path.join(ROOT, 'supabase/tests/setup/supabase_stub.sql'));
  for (const f of fs.readdirSync(path.join(ROOT, 'supabase/migrations')).filter((f) => f.endsWith('.sql')).sort()) {
    psqlFile(path.join(ROOT, 'supabase/migrations', f));
  }
  if (SEED) {
    log('Chargement des données de démonstration…');
    psqlFile(path.join(ROOT, 'supabase/seed.sql'));
  }
}

// ------------------------------------------------------------------- JWT ----
function secret() {
  const file = path.join(STATE, 'jwt-secret');
  if (!fs.existsSync(file)) fs.writeFileSync(file, crypto.randomBytes(48).toString('base64url'), { mode: 0o600 });
  return fs.readFileSync(file, 'utf8');
}
const b64url = (obj) => Buffer.from(JSON.stringify(obj)).toString('base64url');
function signJwt(payload) {
  const head = b64url({ alg: 'HS256', typ: 'JWT' });
  const body = b64url(payload);
  const sig = crypto.createHmac('sha256', secret()).update(`${head}.${body}`).digest('base64url');
  return `${head}.${body}.${sig}`;
}
function verifyJwt(token) {
  const [h, b, s] = String(token ?? '').split('.');
  if (!h || !b || !s) return null;
  const expected = crypto.createHmac('sha256', secret()).update(`${h}.${b}`).digest('base64url');
  if (expected.length !== s.length || !crypto.timingSafeEqual(Buffer.from(expected), Buffer.from(s))) return null;
  const payload = JSON.parse(Buffer.from(b, 'base64url').toString());
  if (payload.exp && payload.exp < Date.now() / 1000) return null;
  return payload;
}

// ------------------------------------------------------------- Comptes ------
const ROLES = ['super_admin', 'ticketing_manager', 'finance_manager', 'placement_manager', 'checkin_agent', 'observer'];
async function createAccounts(pool) {
  const credentials = {};
  for (const role of ROLES) {
    const email = `${role.replace(/_/g, '-')}@local.test`;
    const password = crypto.randomBytes(12).toString('base64url');
    const { rows } = await pool.query(
      `insert into auth.users (email, encrypted_password, raw_user_meta_data, email_confirmed_at)
       values ($1, extensions.crypt($2, extensions.gen_salt('bf')), jsonb_build_object('full_name', $3::text), now()) returning id`,
      [email, password, `Compte local ${role}`]);
    await pool.query('insert into public.user_roles (user_id, role_id) select $1, id from public.roles where code = $2', [rows[0].id, role]);
    credentials[role] = { email, password };
  }
  fs.writeFileSync(path.join(STATE, 'credentials.json'), JSON.stringify(credentials, null, 2), { mode: 0o600 });
  return credentials;
}

// ----------------------------------------------------------------- RPC ------
const fnCache = new Map();
async function functionMeta(pool, name) {
  if (fnCache.has(name)) return fnCache.get(name);
  const { rows } = await pool.query(
    `select p.proargnames as names, array(select format_type(t, null) from unnest(p.proargtypes) t) as types,
            format_type(p.prorettype, null) as rettype
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = $1`, [name]);
  const meta = rows[0] ?? null;
  fnCache.set(name, meta);
  return meta;
}

function claimsFrom(req) {
  const auth = req.headers.authorization?.replace(/^Bearer\s+/i, '') ?? req.headers.apikey;
  const claims = verifyJwt(auth);
  if (!claims || !['anon', 'authenticated', 'service_role'].includes(claims.role)) return null;
  return claims;
}

async function withClaims(pool, claims, headers, fn) {
  const client = await pool.connect();
  try {
    await client.query('begin');
    await client.query(`set local role ${claims.role}`);
    await client.query("select set_config('request.jwt.claims', $1, true), set_config('request.headers', $2, true)",
      [JSON.stringify(claims), JSON.stringify(headers)]);
    const result = await fn(client);
    await client.query('commit');
    return result;
  } catch (e) {
    await client.query('rollback').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

async function callRpc(pool, name, args, claims, headers) {
  if (!/^[a-z_][a-z0-9_]*$/.test(name)) return { status: 404, body: { code: 'PGRST202', message: 'Fonction inconnue' } };
  const meta = await functionMeta(pool, name);
  if (!meta) return { status: 404, body: { code: 'PGRST202', message: `Could not find the function public.${name}` } };
  const params = [];
  const named = [];
  for (const [key, value] of Object.entries(args ?? {})) {
    const idx = (meta.names ?? []).indexOf(key);
    if (idx < 0) return { status: 404, body: { code: 'PGRST202', message: `Paramètre inconnu ${key}` } };
    const type = meta.types[idx];
    params.push(value === null || value === undefined ? null
      : type === 'jsonb' || type === 'json' ? JSON.stringify(value)
      : Array.isArray(value) ? value : typeof value === 'object' ? JSON.stringify(value) : String(value));
    named.push(`"${key}" => $${params.length}::${type}`);
  }
  try {
    const result = await withClaims(pool, claims, headers, (c) =>
      c.query(`select to_jsonb(public."${name}"(${named.join(', ')})) as r`, params));
    return { status: 200, body: result.rows[0]?.r ?? null };
  } catch (e) {
    const status = e.code === '42501' ? (claims.role === 'anon' ? 401 : 403) : e.code === 'P0001' ? 400 : 400;
    return { status, body: { code: e.code, message: e.message, details: e.detail ?? null, hint: e.hint ?? null } };
  }
}

// --------------------------------------------------------------- Auth -------
const refreshTokens = new Map();
async function userObject(pool, id) {
  const { rows } = await pool.query('select id, email, raw_user_meta_data, email_confirmed_at, created_at, updated_at from auth.users where id = $1', [id]);
  const u = rows[0];
  return u && {
    id: u.id, aud: 'authenticated', role: 'authenticated', email: u.email, email_confirmed_at: u.email_confirmed_at,
    app_metadata: { provider: 'email', providers: ['email'] }, user_metadata: u.raw_user_meta_data,
    created_at: u.created_at, updated_at: u.updated_at,
  };
}
async function session(pool, userId) {
  const user = await userObject(pool, userId);
  const now = Math.floor(Date.now() / 1000);
  const access = signJwt({ sub: userId, role: 'authenticated', aud: 'authenticated', email: user.email, iat: now, exp: now + 3600, session_id: crypto.randomUUID() });
  const refresh = crypto.randomBytes(24).toString('base64url');
  refreshTokens.set(refresh, userId);
  return { access_token: access, token_type: 'bearer', expires_in: 3600, expires_at: now + 3600, refresh_token: refresh, user };
}

// ------------------------------------------------------- Boîte e-mails ------
async function processOutbox(pool) {
  const { processEmailQueue } = await import('../../supabase/functions/_shared/email-worker.ts');
  const service = { role: 'service_role' };
  return processEmailQueue({
    siteUrl: SITE_URL,
    deadline: Date.now() + 10_000,
    claim: async (limit) => (await callRpc(pool, 'email_claim_jobs', { p_limit: limit }, service, {})).body ?? [],
    complete: async (jobId, r) => {
      await callRpc(pool, 'email_complete_job', {
        p_job_id: jobId, p_success: r.success, p_provider_id: r.providerId ?? null, p_error: r.error ?? null,
        p_subject: r.subject ?? null, p_permanent: r.permanent ?? false,
      }, service, {});
    },
    send: async (m) => {
      const id = `local-${Date.now()}-${crypto.randomBytes(4).toString('hex')}`;
      const dir = path.join(OUTBOX, id);
      fs.mkdirSync(dir, { recursive: true });
      for (const a of m.attachments) fs.writeFileSync(path.join(dir, a.filename), a.content);
      fs.writeFileSync(path.join(dir, 'message.html'), m.html);
      fs.writeFileSync(path.join(dir, 'message.json'), JSON.stringify({
        id, to: m.to, reply_to: m.replyTo, subject: m.subject, text: m.text, tag: m.tag,
        attachments: m.attachments.map((a) => a.filename), created_at: new Date().toISOString(),
      }, null, 2));
      return { ok: true, id };
    },
  });
}
function listOutbox() {
  if (!fs.existsSync(OUTBOX)) return [];
  return fs.readdirSync(OUTBOX).sort().reverse()
    .map((d) => path.join(OUTBOX, d, 'message.json')).filter((f) => fs.existsSync(f))
    .map((f) => JSON.parse(fs.readFileSync(f, 'utf8')));
}

// ------------------------------------------------------------- Serveur ------
function send(res, status, body, headers = {}) {
  const payload = body === undefined ? '' : typeof body === 'string' || Buffer.isBuffer(body) ? body : JSON.stringify(body);
  res.writeHead(status, {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info, prefer, accept-profile, content-profile, x-upsert, x-supabase-api-version',
    'Access-Control-Allow-Methods': 'GET, POST, PUT, PATCH, DELETE, OPTIONS',
    ...(typeof body === 'object' && !Buffer.isBuffer(body) ? { 'Content-Type': 'application/json' } : {}),
    ...headers,
  });
  res.end(payload);
}
async function readBody(req) {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  return Buffer.concat(chunks);
}
const signStorage = (bucket, p, exp) => crypto.createHmac('sha256', secret()).update(`${bucket}/${p}:${exp}`).digest('base64url');

async function main() {
  const fresh = startPostgres();
  if (fresh) applySchema();
  const pool = new pg.Pool({ host: SOCK, port: PG_PORT, user: 'postgres', database: 'mbn', max: 20 });
  const credentials = fresh ? await createAccounts(pool)
    : JSON.parse(fs.readFileSync(path.join(STATE, 'credentials.json'), 'utf8'));
  const anonKey = signJwt({ role: 'anon', iss: 'local-stack', iat: Math.floor(Date.now() / 1000), exp: Math.floor(Date.now() / 1000) + 10 * 365 * 86400 });
  const apiUrl = `http://localhost:${API_PORT}`;
  fs.writeFileSync(path.join(STATE, 'env.local'), `VITE_SUPABASE_URL=${apiUrl}\nVITE_SUPABASE_ANON_KEY=${anonKey}\nVITE_PUBLIC_SITE_URL=${SITE_URL}\nVITE_REALTIME=false\n`);
  fs.writeFileSync(path.join(STATE, 'connection.json'), JSON.stringify({ host: SOCK, port: PG_PORT, user: 'postgres', database: 'mbn', apiUrl, anonKey }, null, 2));

  const server = http.createServer(async (req, res) => {
    try {
      if (req.method === 'OPTIONS') return send(res, 204);
      const url = new URL(req.url, apiUrl);
      const headers = { 'x-forwarded-for': req.socket.remoteAddress ?? '127.0.0.1', 'user-agent': req.headers['user-agent'] ?? '' };

      if (url.pathname === '/__dev/health') return send(res, 200, { ok: true });
      if (url.pathname === '/__dev/outbox') return send(res, 200, listOutbox());
      if (url.pathname === '/__dev/process' && req.method === 'POST') {
        await callRpc(pool, 'run_maintenance', {}, { role: 'service_role' }, {});
        return send(res, 200, { emails: await processOutbox(pool) });
      }

      const claims = claimsFrom(req);
      // ---------------------------------------------------------- RPC
      const rpcMatch = url.pathname.match(/^\/rest\/v1\/rpc\/([a-z0-9_]+)$/);
      if (rpcMatch) {
        if (!claims) return send(res, 401, { code: 'PGRST301', message: 'JWT invalide' });
        const body = req.method === 'GET' ? Object.fromEntries(url.searchParams) : JSON.parse((await readBody(req)).toString() || '{}');
        const r = await callRpc(pool, rpcMatch[1], body, claims, headers);
        return send(res, r.status, r.body);
      }
      // --------------------------------------------------------- Auth
      if (url.pathname === '/auth/v1/token' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req)).toString() || '{}');
        if (url.searchParams.get('grant_type') === 'password') {
          const { rows } = await pool.query(
            `select id from auth.users where lower(email) = lower($1) and encrypted_password is not null
               and encrypted_password = extensions.crypt($2, encrypted_password)`, [body.email ?? '', body.password ?? '']);
          if (!rows[0]) return send(res, 400, { error: 'invalid_grant', error_description: 'Invalid login credentials', code: 'invalid_credentials', msg: 'Invalid login credentials' });
          await pool.query('update auth.users set last_sign_in_at = now() where id = $1', [rows[0].id]);
          return send(res, 200, await session(pool, rows[0].id));
        }
        if (url.searchParams.get('grant_type') === 'refresh_token') {
          const userId = refreshTokens.get(body.refresh_token);
          if (!userId) return send(res, 400, { error: 'invalid_grant', code: 'refresh_token_not_found', msg: 'Invalid Refresh Token' });
          refreshTokens.delete(body.refresh_token);
          return send(res, 200, await session(pool, userId));
        }
      }
      if (url.pathname === '/auth/v1/user') {
        if (!claims?.sub) return send(res, 401, { code: 'no_authorization', msg: 'Non authentifié' });
        if (req.method === 'PUT') {
          const body = JSON.parse((await readBody(req)).toString() || '{}');
          if (body.password) {
            await pool.query("update auth.users set encrypted_password = extensions.crypt($2, extensions.gen_salt('bf')), updated_at = now() where id = $1", [claims.sub, body.password]);
          }
        }
        return send(res, 200, await userObject(pool, claims.sub));
      }
      if (url.pathname === '/auth/v1/logout') return send(res, 204);
      if (url.pathname === '/auth/v1/recover') return send(res, 200, {});

      // ---------------------------------------------------- Functions
      if (url.pathname === '/functions/v1/submit-payment-proof' && req.method === 'POST') {
        const { sniffProofType, sanitizeFileName, MAX_PROOF_BYTES } = await import('../../supabase/functions/_shared/proof-file.ts');
        const raw = await readBody(req);
        const form = await new Request(apiUrl, { method: 'POST', headers: { 'content-type': req.headers['content-type'] }, body: raw }).formData();
        const file = form.get('file');
        if (!(file instanceof File) || file.size === 0) return send(res, 400, { error: 'INVALID_PAYLOAD', message: 'Aucun fichier reçu.' });
        if (file.size > MAX_PROOF_BYTES) return send(res, 413, { error: 'FILE_TOO_LARGE', message: 'Le fichier dépasse la taille maximale de 5 Mo.' });
        const bytes = new Uint8Array(await file.arrayBuffer());
        const kind = sniffProofType(bytes);
        if (!kind) return send(res, 415, { error: 'INVALID_FILE_TYPE', message: 'Format non accepté. Formats autorisés : PDF, JPEG, PNG, WebP ou HEIC.' });
        const service = { role: 'service_role' };
        const reference = String(form.get('reference') ?? '').toUpperCase();
        const token = String(form.get('token') ?? '');
        const check = await callRpc(pool, 'verify_booking_token', { p_reference: reference, p_token: token }, service, headers);
        if (check.status !== 200) return send(res, 404, { error: check.body.message, message: check.body.details });
        if (!check.body.can_upload) return send(res, 409, { error: 'INVALID_BOOKING_STATE', message: 'Cette réservation n’accepte plus de justificatif.' });
        const rel = `${check.body.booking_id}/${crypto.randomUUID()}.${kind.ext}`;
        fs.mkdirSync(path.join(STORAGE, 'payment-proofs', check.body.booking_id), { recursive: true });
        fs.writeFileSync(path.join(STORAGE, 'payment-proofs', rel), bytes);
        const reg = await callRpc(pool, 'register_payment_proof', {
          p_reference: reference, p_token: token, p_storage_path: rel, p_mime_type: kind.mime, p_size_bytes: bytes.length,
          p_original_name: sanitizeFileName(file.name), p_transaction_reference: form.get('transaction_reference') || null,
          p_comment: form.get('comment') || null,
        }, service, headers);
        if (reg.status !== 200) {
          fs.rmSync(path.join(STORAGE, 'payment-proofs', rel), { force: true });
          return send(res, 400, { error: reg.body.message, message: reg.body.details });
        }
        return send(res, 200, { ok: true, ...reg.body });
      }
      if (url.pathname === '/functions/v1/scheduler' && req.method === 'POST') {
        if (!claims?.sub) return send(res, 401, { error: 'UNAUTHENTICATED', message: 'Accès refusé.' });
        const allowed = await withClaims(pool, claims, headers, (c) => c.query("select public.has_permission('communications.send') as ok"));
        if (!allowed.rows[0].ok) return send(res, 403, { error: 'PERMISSION_DENIED', message: 'Droits insuffisants.' });
        return send(res, 200, { ok: true, emails: await processOutbox(pool) });
      }
      if (url.pathname === '/functions/v1/admin-users' && req.method === 'POST') {
        if (!claims?.sub) return send(res, 401, { error: 'UNAUTHENTICATED', message: 'Accès refusé.' });
        const body = JSON.parse((await readBody(req)).toString() || '{}');
        const me = await callRpc(pool, 'admin_me', {}, claims, headers);
        if (!me.body?.permissions?.includes('users.manage')) return send(res, 403, { error: 'PERMISSION_DENIED', message: 'Droits insuffisants.' });
        if (body.action === 'invite') {
          const email = String(body.email ?? '').trim().toLowerCase();
          let { rows } = await pool.query('select id from auth.users where lower(email) = $1', [email]);
          let invited = false;
          if (!rows[0]) {
            const temp = crypto.randomBytes(12).toString('base64url');
            ({ rows } = await pool.query(
              `insert into auth.users (email, encrypted_password, raw_user_meta_data, email_confirmed_at)
               values ($1, extensions.crypt($2, extensions.gen_salt('bf')), jsonb_build_object('full_name', $3::text), now()) returning id`,
              [email, temp, body.full_name ?? '']));
            invited = true;
            const dir = path.join(OUTBOX, `local-${Date.now()}-invite`);
            fs.mkdirSync(dir, { recursive: true });
            fs.writeFileSync(path.join(dir, 'message.json'), JSON.stringify({
              id: path.basename(dir), to: email, subject: 'Invitation (pile locale)', tag: 'auth_invite',
              text: `Compte créé sur la pile locale. Mot de passe temporaire : ${temp}`, attachments: [], created_at: new Date().toISOString(),
            }, null, 2));
          }
          const r = await callRpc(pool, 'admin_set_user_roles', { p_user_id: rows[0].id, p_role_codes: body.roles ?? [] }, claims, headers);
          if (r.status !== 200) return send(res, r.status, { error: r.body.message, message: r.body.details });
          return send(res, 200, { ok: true, user_id: rows[0].id, invited });
        }
        if (body.action === 'send_reset') return send(res, 200, { ok: true });
        return send(res, 400, { error: 'INVALID_ACTION', message: 'Action inconnue.' });
      }

      // ------------------------------------------------------ Storage
      const signMatch = url.pathname.match(/^\/storage\/v1\/object\/sign\/([a-z0-9-]+)\/(.+)$/);
      if (signMatch && req.method === 'POST') {
        if (!claims?.sub) return send(res, 401, { statusCode: '401', error: 'Unauthorized', message: 'Non authentifié' });
        const [, bucket, p] = signMatch;
        const perm = bucket === 'payment-proofs' ? 'payments.read' : 'dashboard.read';
        const allowed = await withClaims(pool, claims, headers, (c) => c.query('select public.has_permission($1) as ok', [perm]));
        if (!allowed.rows[0].ok) return send(res, 403, { statusCode: '403', error: 'Forbidden', message: 'Accès refusé' });
        const body = JSON.parse((await readBody(req)).toString() || '{}');
        const exp = Math.floor(Date.now() / 1000) + Number(body.expiresIn ?? 60);
        return send(res, 200, { signedURL: `/object/sign/${bucket}/${p}?token=${signStorage(bucket, decodeURIComponent(p), exp)}.${exp}` });
      }
      if (signMatch && req.method === 'GET') {
        const [, bucket, p] = signMatch;
        const rel = decodeURIComponent(p);
        const [sig, exp] = String(url.searchParams.get('token') ?? '').split('.');
        if (!exp || Number(exp) < Date.now() / 1000 || sig !== signStorage(bucket, rel, Number(exp))) return send(res, 403, { message: 'URL expirée' });
        const file = path.join(STORAGE, bucket, rel);
        if (!file.startsWith(path.join(STORAGE, bucket)) || !fs.existsSync(file)) return send(res, 404, { message: 'Introuvable' });
        const ext = path.extname(file).slice(1);
        const mime = { pdf: 'application/pdf', jpg: 'image/jpeg', png: 'image/png', webp: 'image/webp', heic: 'image/heic' }[ext] ?? 'application/octet-stream';
        return send(res, 200, fs.readFileSync(file), { 'Content-Type': mime });
      }
      return send(res, 404, { message: `Route non gérée par la pile locale : ${req.method} ${url.pathname}` });
    } catch (e) {
      console.error(e);
      return send(res, 500, { message: 'Erreur interne de la pile locale' });
    }
  });

  server.listen(API_PORT, () => {
    log(`API locale : ${apiUrl}`);
    log(`Variables Vite : ${path.join(STATE, 'env.local')} (copiez-les dans .env.local)`);
    log(`Comptes locaux (mots de passe aléatoires) : ${path.join(STATE, 'credentials.json')}`);
    if (fresh) for (const [role, c] of Object.entries(credentials)) log(`  ${role.padEnd(18)} ${c.email}`);
    log('Prêt.');
  });

  // Tâches périodiques : file d'e-mails (boîte locale) et automatisations
  const tick = async () => {
    try {
      await processOutbox(pool);
    } catch (e) {
      console.error('[local-stack] file d’e-mails :', e.message);
    }
  };
  const emailTimer = setInterval(tick, 3000);
  const maintenanceTimer = setInterval(() => {
    callRpc(pool, 'run_maintenance', {}, { role: 'service_role' }, {}).catch(() => {});
  }, 60_000);

  const shutdown = async () => {
    clearInterval(emailTimer);
    clearInterval(maintenanceTimer);
    server.close();
    await pool.end().catch(() => {});
    run(pgBin('pg_ctl'), ['-D', PGDATA, '-m', 'fast', 'stop'], { quiet: true, allowFail: true });
    process.exit(0);
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
