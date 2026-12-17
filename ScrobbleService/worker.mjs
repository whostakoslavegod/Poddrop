const lastFM = 'https://ws.audioscrobbler.com/2.0/';
const credential = value => typeof value === 'string' && /^[a-fA-F0-9]{32}$/.test(value);
const token = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,256}$/.test(value);
const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const text = value => value.trim() !== '' && !/[\x00-\x1f\x7f\ud800-\udfff]/u.test(value)
    && new TextEncoder().encode(value).length <= 1024;
const position = /^(artist|track|timestamp|album|duration)\[([0-9]|[1-4][0-9])\]$/;

function respond(status, payload, headers = {}) {
    return Response.json(payload, {status, headers: {
        'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff',
        'Referrer-Policy': 'no-referrer',
        ...headers,
    }});
}

const error = (status, code, headers) => respond(status, {error: code}, headers);
const limited = () => error(429, 29, {'Retry-After': '60'});

// Enforce both wire and stream limits even when Content-Length is absent.
async function readJSON(message, max) {
    if (!message.body || Number(message.headers.get('Content-Length')) > max) {
        await message.body?.cancel();
        return null;
    }
    const reader = message.body.getReader();
    const decoder = new TextDecoder('utf-8', { fatal: true });
    let body = '', size = 0;
    try {
        for (;;) {
            const { done, value } = await reader.read();
            if (done) return JSON.parse(body + decoder.decode());
            size += value.byteLength;
            if (size > max) {
                await reader.cancel();
                return null;
            }
            body += decoder.decode(value, {stream: true});
        }
    } finally {
        reader.releaseLock();
    }
}

function validCall(input) {
    if (!object(input) || Object.keys(input).length !== 2 || !object(input.params)) return false;
    const { method, params } = input;
    const names = Object.keys(params);
    if (method === 'auth.getToken') return names.length === 0;
    if (method === 'auth.getSession') return names.length === 1 && token(params.token);
    if (method !== 'track.scrobble' || !token(params.sk) || names.length > 251) return false;

    let count = 0;
    for (const name of names) {
        if (name === 'sk') continue;
        const match = position.exec(name);
        const value = params[name];
        if (!match || typeof value !== 'string') return false;
        count = Math.max(count, Number(match[2]) + 1);
        switch (match[1]) {
            case 'timestamp':
                if (!/^[1-9][0-9]{0,9}$/.test(value)) return false;
                break;
            case 'duration':
                if (!/^[1-9][0-9]{0,6}$/.test(value)) return false;
                break;
            default:
                if (!text(value)) return false;
        }
    }
    for (let i = 0; i < count; ++i) {
        if (!params[`artist[${i}]`] || !params[`track[${i}]`] || !params[`timestamp[${i}]`]) return false;
    }
    return count > 0;
}

const asHex = bytes => Array.from(bytes, x => x.toString(16).padStart(2, '0')).join('');

async function hex(algorithm, string) {
    const bytes = await crypto.subtle.digest(algorithm, new TextEncoder().encode(string));
    return asHex(new Uint8Array(bytes));
}

// RFC 1321 for the Last.fm desktop form only, on hosts without WebCrypto MD5.
// The input limit keeps the high 32 bits of the padded length zero.
const rotations = [7,12,17,22, 5,9,14,20, 4,11,16,23, 6,10,15,21];
const constants = Int32Array.from({length: 64}, (_, i) => Math.floor(Math.abs(Math.sin(i + 1)) * 2 ** 32));

function formDigest(bytes) {
    const padded = new Uint8Array(Math.ceil((bytes.length + 9) / 64) * 64);
    padded.set(bytes);
    padded[bytes.length] = 128;
    const words = new DataView(padded.buffer);
    words.setUint32(padded.length - 8, bytes.length * 8, true);
    const state = new Int32Array([0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476]);
    for (let offset = 0; offset < padded.length; offset += 64) {
        let [a, b, c, d] = state;
        for (let i = 0; i < 64; ++i) {
            let f, index;
            if (i < 16)      { f = (b & c) | (~b & d); index = i; }
            else if (i < 32) { f = (d & b) | (~d & c); index = (5 * i + 1) % 16; }
            else if (i < 48) { f = b ^ c ^ d; index = (3 * i + 5) % 16; }
            else             { f = c ^ (b | ~d); index = (7 * i) % 16; }
            const n = (a + f + constants[i] + words.getInt32(offset + index * 4, true)) | 0;
            const r = rotations[4 * (i >> 4) + (i & 3)];
            const next = (b + ((n << r) | (n >>> (32 - r)))) | 0;
            a = d;
            d = c;
            c = b;
            b = next;
        }
        state[0] += a;
        state[1] += b;
        state[2] += c;
        state[3] += d;
    }
    const result = new DataView(new ArrayBuffer(16));
    state.forEach((value, i) => result.setInt32(i * 4, value, true));
    return asHex(new Uint8Array(result.buffer));
}

async function signForm(raw) {
    try {
        return await hex('MD5', raw);
    } catch {
        return formDigest(new TextEncoder().encode(raw));
    }
}

// Last.fm signs unescaped UTF-8 before form encoding. The signature only goes to Last.fm.
async function form({method, params}, env, md5) {
    const fields = { ...params, method, api_key: env.LASTFM_KEY };
    const raw = Object.keys(fields).sort().map(key => key + fields[key]).join('');
    const api_sig = await md5(raw + env.LASTFM_SECRET);
    return new URLSearchParams({...fields, api_sig, format: 'json'}).toString();
}

function integer(value) {
    if (typeof value === 'string' && /^(0|[1-9][0-9]*)$/.test(value)) value = Number(value);
    return Number.isSafeInteger(value) && value >= 0 ? value : null;
}

// Forward no names, corrected tags, cookies, free-form messages or debug data.
function project(data, {method, params}, env) {
    if (method === 'auth.getToken') {
        return token(data.token) ? {token: data.token, api_key: env.LASTFM_KEY} : null;
    }
    if (method === 'auth.getSession') {
        return token(data.session?.key) ? {session: {key: data.session.key}} : null;
    }
    const batch = data.scrobbles;
    const items = Array.isArray(batch?.scrobble) ? batch.scrobble : [batch?.scrobble];
    const count = Object.keys(params).filter(name => name.startsWith('timestamp[')).length;
    if (items.length !== count) return null;
    const rows = [];
    let accepted = 0;
    for (const [i, row] of items.entries()) {
        const timestamp = integer(row?.timestamp);
        const code = integer(row?.ignoredMessage?.code);
        if (timestamp !== Number(params[`timestamp[${i}]`]) || code === null || code > 5) return null;
        if (code === 0) ++accepted;
        rows.push({timestamp, ignoredMessage: {code}});
    }
    const ignored = rows.length - accepted;
    const totals = batch?.['@attr'];
    if (integer(totals?.accepted) !== accepted || integer(totals?.ignored) !== ignored) return null;
    return {scrobbles: {'@attr': {accepted, ignored}, scrobble: rows}};
}

// A failed exchange can still represent an accepted write. Never retry it here.
// Return only a fixed diagnostic category, without exception text or response bodies.
const failure = category => error(502, 8, {'X-Poddrop-Failure': category});

async function submit(input, env, transport, md5) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 12000);
    let stage = 'sign';
    try {
        const body = await form(input, env, md5);
        stage = 'upstream-network';
        const upstream = await transport(lastFM, {
            method: 'POST',
            redirect: 'manual',
            signal: controller.signal,
            headers: {
                'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
                'Accept': 'application/json',
                'Cache-Control': 'no-store',
                'User-Agent': 'Poddrop',
            },
            body,
        });
        const status = upstream.status;
        if (status === 429) return limited();
        stage = status === 200 ? 'json' : 'upstream-status-' + status;
        if (upstream.redirected || (status !== 200 && (status < 400 || status === 500))) return failure(stage);
        const data = await readJSON(upstream, 1024 * 1024);
        if (!object(data)) return failure(stage);
        if (status === 200) stage = 'schema';
        if (Object.hasOwn(data, 'error')) {
            const code = integer(data.error);
            if (code === 11 || code === 16) return error(503, code);
            if (status >= 500 || !code || code > 99) return failure(stage);
            return code === 29 ? limited() : error(400, code);
        }
        const result = status === 200 && project(data, input, env);
        return result ? respond(200, result) : failure(stage);
    } catch {
        return failure(stage);
    } finally {
        clearTimeout(timer);
    }
}

// Per-isolate fallback for deployments without a native rate-limit binding.
// Keep only salted, short-lived counters and never evict a live entry to admit a new one.
const hits = new Map();
let period = -1;
async function permitted(ip, env) {
    const minute = Math.floor(Date.now() / 60000);
    const key = await hex('SHA-256', env.LASTFM_SECRET + '|' + minute + '|' + ip);
    if (env.LASTFM_LIMIT) return (await env.LASTFM_LIMIT.limit({key})).success;
    if (period !== minute) {
        hits.clear();
        period = minute;
    }
    const count = hits.get(key) || 0;
    if (count >= 60 || (!count && hits.size >= 4096)) return false;
    hits.set(key, count + 1);
    return true;
}

const about = `<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Poddrop and Last.fm</title>
<style>html{color-scheme:light dark;font:17px/1.55 system-ui}body{max-width:38rem;margin:10vh auto;padding:0 1.2rem}h1{font-size:2rem;line-height:1.2}a{color:LinkText}</style>
<main><h1>Poddrop and Last.fm</h1>
<p>To scrobble plays from your iPod, open Last.fm in Poddrop and choose Connect.
Sign in on Last.fm and approve access there. You can also export your listening log offline.</p>
<p>This service signs requests for Poddrop and sends them to Last.fm. It processes your authorization token, session key and the plays you choose to send, including titles, artists, albums, times and durations.</p>
<p>Poddrop never needs your Last.fm password. This service does not save credentials or listening history.
It uses temporary counters to limit requests. If you choose to remember your session, your Mac stores it in Keychain.</p>
<p>To disconnect, remove the session in Poddrop and revoke the app’s access in
<a href="https://www.last.fm/settings/applications">Last.fm settings</a>.</p>
<p><a href="https://github.com/whostakoslavegod/Poddrop">Poddrop on GitHub</a></p></main></html>`;

export async function handle(request, env, transport, md5 = signForm) {
    const url = new URL(request.url);
    if (url.protocol !== 'https:' || url.search || url.hash) return error(404, 3);
    if (request.method === 'GET' && url.pathname === '/') {
        return new Response(about, {headers: {
            'Content-Type': 'text/html; charset=utf-8',
            'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
            'Referrer-Policy': 'no-referrer', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff'
        }});
    }
    if (request.method === 'GET' && url.pathname === '/health') return respond(200, {ok: true});
    if (url.pathname !== '/v1/lastfm') return error(404, 3);
    if (request.method !== 'POST') return error(405, 5, {Allow: 'POST'});
    if (request.headers.has('Origin')) return error(403, 4);
    if (request.headers.has('Content-Encoding') ||
        !/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(request.headers.get('Content-Type') || '')) {
        return error(415, 5);
    }
    if (!credential(env.LASTFM_KEY) || !credential(env.LASTFM_SECRET)) return error(503, 11);
    const ip = request.headers.get('CF-Connecting-IP') || 'shared';
    try {
        // Cloudflare sets the client address. Never accept a client-selected rate-limit key.
        if (!await permitted(ip, env)) return limited();
    } catch {
        return error(503, 11);
    }
    let input;
    try {
        input = await readJSON(request, 192 * 1024);
    } catch {
        return error(400, 6);
    }
    if (!input) return error(413, 6);
    if (!validCall(input)) return error(400, 6);
    return submit(input, env, transport, md5);
}

export default {
    fetch(request, env) { return handle(request, env, fetch); }
};
