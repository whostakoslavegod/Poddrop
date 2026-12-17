import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import worker, { handle } from './worker.mjs';

// All inputs are synthetic. Signature vectors match Tests/LastFMAPITests.swift.
const key = 'a'.repeat(32), secret = 'b'.repeat(32), ticket = 'c'.repeat(32), sk = 'd'.repeat(32);
const env = {LASTFM_KEY: key, LASTFM_SECRET: secret, LASTFM_LIMIT: { limit: async () => ({success: true}) }};
const md5 = str => createHash('md5').update(str).digest('hex');
const url = 'https://poddrop.example/v1/lastfm';
const address = '192.0.2.1';
const headers = {'Content-Type': 'application/json; charset=utf-8', 'CF-Connecting-IP': address};
const tokenRequest = {method: 'auth.getToken', params: {}};
const exchange = {method: 'auth.getSession', params: {token: ticket}};
const first = {sk, 'artist[0]': 'Björk & 友', 'track[0]': 'Солнце + 50% = #?', 'album[0]': 'N°1/🧡',
    'duration[0]': '242', 'timestamp[0]': '1700000000'};
const post = (body, options = {}) => new Request(url, {
    method: 'POST', headers, body: JSON.stringify(body), ...options
});
const play = params => post({method: 'track.scrobble', params});
const result = (row, accepted, ignored) => ({scrobbles: {'@attr': {accepted, ignored}, scrobble: row}});
const row = (timestamp, code) => ({timestamp, ignoredMessage: {code}});
const ok = result(row('1700000000', '0'), '1', 0);
const run = (request, response, status = 200) =>
    handle(request, env, async () => Response.json(response, {status}), md5);

async function expect(response, status, data) {
    assert.equal(response.status, status);
    assert.equal(response.headers.get('Cache-Control'), 'no-store');
    assert.equal(response.headers.get('Access-Control-Allow-Origin'), null);
    assert.equal(response.headers.get('Set-Cookie'), null);
    assert.deepEqual(await response.json(), data);
}

async function verify(input, signature, response, expected) {
    const calls = [];
    const reply = await handle(post(input), env, async (endpoint, config) => {
        calls.push({endpoint, config});
        return Response.json(response, {headers: {'Set-Cookie': 'example=private'}});
    }, md5);
    assert.equal(calls.length, 1);
    const [{endpoint, config}] = calls;
    assert.equal(endpoint, 'https://ws.audioscrobbler.com/2.0/');
    assert.equal(config.method, 'POST');
    assert.equal(config.redirect, 'manual');
    assert.equal(config.headers['Cache-Control'], 'no-store');
    assert.equal(config.headers.Cookie, undefined);
    assert.ok(!config.body.includes(secret));
    assert.deepEqual(Object.fromEntries(new URLSearchParams(config.body)), {
        method: input.method, ...input.params, api_key: key, api_sig: signature, format: 'json'
    });
    await expect(reply, 200, expected);
}

test('browser authorization and session contain only the fields needed by Poddrop', async () => {
    await verify(tokenRequest, '516d3f44dbfc22e69ab4d473a32e56ea',
        {token: ticket, message: 'private'}, {token: ticket, api_key: key});
    await verify(exchange, 'b33bd3b34c3425aa73ac992c9ac15ea7',
        {session: {key: sk, subscriber: 1, name: 'private'}}, {session: {key: sk}});
});

test('one play, Unicode tags, partial acceptance and a 50-song batch', async () => {
    await expect(await run(play(first), ok), 200, result([row(1700000000, 0)], 1, 0));
    const params = {...first, 'artist[1]': 'B', 'track[1]': 'After', 'timestamp[1]': '1700000032'};
    await verify({method: 'track.scrobble', params}, '2078478cdb4a3e1b2cbc91048e6dc426',
        result([{...row('1700000000', 0), artist: 'private'},
            {timestamp: 1700000032, ignoredMessage: {code: '3', '#text': 'private'}}], 1, '1'),
        result([row(1700000000, 0), row(1700000032, 3)], 1, 1));
    const batch = {sk}, rows = [];
    for (let i = 0; i < 50; i++) {
        batch[`artist[${i}]`] = 'A';
        batch[`track[${i}]`] = String(i);
        batch[`timestamp[${i}]`] = String(1700000000 + i);
        rows.push(row(1700000000 + i, i % 6));
    }
    await verify({method: 'track.scrobble', params: batch}, '6f56192c6c876e0855d1777ac159a299',
        result(rows, 9, 41), result(rows, 9, 41));
});

test('health and information page need no credentials or upstream', async () => {
    await expect(await worker.fetch(new Request('https://poddrop.example/health'), {}), 200, {ok: true});
    const page = await worker.fetch(new Request('https://poddrop.example/'), env);
    const html = await page.text();
    assert.equal(page.status, 200);
    assert.ok(html.includes('Last.fm settings') && html.includes('Poddrop on GitHub'));
    assert.ok(!html.includes(secret) && !html.includes(key));
});

test('unsupported methods, bad content, unexpected signing parameters and partial batches never leave the service', async () => {
    let calls = 0;
    const reject = async (request, status, code) =>
        expect(await handle(request, env, async () => { calls++; }, md5), status, {error: code});
    for (const bad of [null, [], {}, {method: 'user.getInfo', params: {}},
        {...tokenRequest, token: ticket}, {...tokenRequest, params: {api_key: key}},
        {...exchange, params: {token: ' '}},
        {...exchange, params: {token: ticket, api_sig: secret}},
        {...exchange, params: JSON.parse('{"__proto__":{},"token":"example"}')}]) {
        await reject(post(bad), bad === null ? 413 : 400, 6);
    }
    for (const bad of [{sk}, {...first, 'track[0]': ' '}, {...first, 'track[0]': '\u0000'},
        {...first, 'album[0]': 'x'.repeat(1025)}, {...first, 'timestamp[0]': 123},
        {...first, 'duration[0]': '-2'}, {...first, 'artist[0]': []}, {...first, 'artist[1]': 'B'},
        {...first, 'artist[50]': 'B'}, {...first, sk: 'invalid!'}, {...first, api_key: key},
        {...first, 'timestamp[0]': '0'}, {...first, 'track[00]': 'B'}]) {
        await reject(play(bad), 400, 6);
    }
    await reject(new Request(url), 405, 5);
    await reject(new Request(url + '?param=bad'), 404, 3);
    await reject(new Request(url.replace('https:', 'http:')), 404, 3);
    await reject(post({}, {headers: {...headers, Origin: 'https://example.net'}}), 403, 4);
    await reject(post({}, {headers: {}}), 415, 5);
    await reject(post({}, {body: '{invalid'}), 400, 6);
    await reject(post({}, {body: new Uint8Array([0xff])}), 400, 6);
    await reject(post({}, {headers: {...headers, 'Content-Length': '200000'}}), 413, 6);
    await reject(post({text: 'x'.repeat(200000)}), 413, 6);
    assert.equal(calls, 0);
});

test('only numeric Last.fm errors cross the boundary, ambiguous writes are never retried', async () => {
    for (const [status, code, http, expected] of [[403, 14, 400, 14], [200, '9', 400, 9],
        [200, 29, 429, 29], [503, '16', 503, 16], [500, 11, 502, 8], [500, 29, 502, 8]]) {
        const response = await run(post(exchange), {error: code, message: 'private'}, status);
        await expect(response, http, {error: expected});
    }
    for (const bad of [[], {error: null}, {error: 'string'}, result(row('1700000000', true), 1, 0),
        result(row(1700000000, 0), 0, 1), result(row(1700000001, 0), 1, 0),
        result(row(1700000000, 6), 0, 1), result([row(1700000000, 0), row(1700000000, 0)], 2, 0)]) {
        await expect(await run(play(first), bad), 502, {error: 8});
    }
    await expect(await run(post(exchange), {session: {key: 'invalid!'}}), 502, {error: 8});
    await expect(await run(post(tokenRequest), {token: false}), 502, {error: 8});
    await expect(await run(play(first), ok, 302), 502, {error: 8});
    await expect(await run(play(first), {extra: 'x'.repeat(1 << 20), ...ok}), 502, {error: 8});
    let calls = 0;
    const failed = await handle(play(first), env, () => { ++calls; throw new Error('private'); }, md5);
    await expect(failed, 502, {error: 8});
    assert.equal(calls, 1);
});

test('missing keys and rate limits fail closed, separate clients have independent counters', async t => {
    let calls = 0;
    const upstream = async () => { ++calls; return Response.json({token: ticket}); };
    const call = (options, ip = address) => handle(post(tokenRequest, {headers: {...headers,
        'CF-Connecting-IP': ip}}), options, upstream, md5);
    await expect(await call({}), 503, {error: 11});
    await expect(await call({...env, LASTFM_SECRET: 'invalid'}), 503, {error: 11});
    await expect(await call({...env, LASTFM_LIMIT: {limit() { throw new Error('private'); }}}), 503, {error: 11});
    let rateKey;
    await expect(await call({...env, LASTFM_LIMIT: {limit({key}) {
        rateKey = key;
        return {success: false};
    }}}), 429, {error: 29});
    assert.match(rateKey, /^[0-9a-f]{64}$/);
    assert.equal(calls, 0);
    t.mock.method(Date, 'now', () => 1_700_000_000_000);
    const fallback = {...env, LASTFM_LIMIT: undefined};
    for (let i = 0; i < 60; ++i) assert.equal((await call(fallback)).status, 200);
    await expect(await call(fallback), 429, {error: 29});
    assert.equal((await call(fallback, '192.0.2.2')).status, 200);
    assert.equal(calls, 61);
});

test('Node adapter uses only trusted proxy headers and the fixed Last.fm destination', async () => {
    const { Readable } = await import('node:stream');
    const { forward } = await import('./node.mjs');
    const message = () => Object.assign(Readable.from([Buffer.from(JSON.stringify(tokenRequest))]), {
        headers: {'content-type': 'application/json', 'x-real-ip': address, 'x-forwarded-proto': 'https'},
        url: '/v1/lastfm', method: 'POST'
    });
    let calls = 0;
    const upstream = async (target, options) => {
        ++calls;
        assert.equal(target, 'https://ws.audioscrobbler.com/2.0/');
        assert.equal(new URLSearchParams(options.body).get('api_sig'), '516d3f44dbfc22e69ab4d473a32e56ea');
        return Response.json({token: ticket});
    };
    await expect(await forward(message(), env, upstream), 200, {token: ticket, api_key: key});
    await expect(await forward({...message(), headers: {}}, env, upstream), 403, {error: 4});
    await expect(await forward({...message(), headers: {'x-forwarded-proto': 'https'}}, env, upstream), 403, {error: 4});
    await expect(await forward(Object.assign(message(), {url: '//other.example/'}), env, upstream), 404, {error: 3});
    assert.equal(calls, 1);
});

test('the Worker entry point signs the exact UTF-8 bytes using the Workers MD5 extension', async t => {
    const digest = crypto.subtle.digest.bind(crypto.subtle);
    t.mock.method(crypto.subtle, 'digest', async (algorithm, bytes) =>
        algorithm === 'MD5' ? createHash('md5').update(bytes).digest() : digest(algorithm, bytes));
    const network = t.mock.method(globalThis, 'fetch', async () => Response.json({token: ticket}));
    await expect(await worker.fetch(post(tokenRequest), env), 200, {token: ticket, api_key: key});
    assert.equal(network.mock.callCount(), 1);
    const [endpoint, request] = network.mock.calls[0].arguments;
    assert.equal(endpoint, 'https://ws.audioscrobbler.com/2.0/');
    assert.equal(new URLSearchParams(request.body).get('api_sig'), '516d3f44dbfc22e69ab4d473a32e56ea');
});

test('portable signing matches Node across padding boundaries and long UTF-8 payloads', async t => {
    const digest = crypto.subtle.digest.bind(crypto.subtle);
    t.mock.method(crypto.subtle, 'digest', async (algorithm, bytes) => {
        if (algorithm === 'MD5') throw new Error('unsupported');
        return digest(algorithm, bytes);
    });
    let count = 0;
    const upstream = async (_, options) => {
        ++count;
        const fields = Object.fromEntries(new URLSearchParams(options.body));
        const signature = fields.api_sig;
        delete fields.format;
        delete fields.api_sig;
        const raw = Object.keys(fields).sort().map(k => k + fields[k]).join('');
        assert.equal(signature, md5(raw + secret));
        return Response.json(fields.method === 'auth.getToken' ? {token: ticket} : ok);
    };
    await expect(await handle(post(tokenRequest), env, upstream), 200, {token: ticket, api_key: key});
    for (let i = 0; i <= 128; i++) {
        const input = play({...first, 'track[0]': first['track[0]'] + 'X'.repeat(i)});
        await expect(await handle(input, env, upstream), 200, result([row(1700000000, 0)], 1, 0));
    }
    assert.equal(count, 130);
});

test('failure diagnostics contain only the stage and a numeric HTTP status when applicable', async () => {
    const fail = () => { throw new Error('example-private-data'); };
    for (const [transport, hash, stage] of [
        [fail, fail, 'sign'],
        [fail, md5, 'upstream-network'],
        [() => new Response('private', {status: 403}), md5, 'upstream-status-403'],
        [() => new Response('private', {status: 302}), md5, 'upstream-status-302'],
        [() => new Response('private'), md5, 'json'],
        [() => Response.json({message: 'private'}), md5, 'schema'],
    ]) {
        const response = await handle(post(tokenRequest), env, transport, hash);
        assert.equal(response.headers.get('X-Poddrop-Failure'), stage);
        await expect(response, 502, {error: 8});
    }
});
