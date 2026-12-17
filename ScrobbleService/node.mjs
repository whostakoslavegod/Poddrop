// Optional loopback adapter for a private Node service behind an HTTPS proxy.
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { isIP } from 'node:net';
import { Readable } from 'node:stream';
import { handle } from './worker.mjs';

const md5 = value => createHash('md5').update(value, 'utf8').digest('hex');
const routes = new Set(['/', '/health', '/v1/lastfm']);

export async function forward(message, env, transport) {
    // The local proxy must overwrite both headers. Never trust a forwarded IP chain.
    const ip = message.headers['x-real-ip'];
    if (message.headers['x-forwarded-proto'] !== 'https' || !isIP(ip)) {
        return Response.json({error: 4}, {status: 403, headers: {'Cache-Control': 'no-store'}});
    }
    const route = routes.has(message.url) ? message.url : '/invalid';
    const headers = new Headers({'CF-Connecting-IP': ip});
    for (const name of ['content-length', 'content-type', 'content-encoding', 'origin']) {
        const value = message.headers[name];
        if (value !== undefined) headers.set(name, value);
    }
    const request = new Request('https://poddrop.invalid' + route, {
        method: message.method, headers, duplex: 'half',
        body: message.method === 'POST' ? Readable.toWeb(message) : undefined
    });
    return handle(request, env, transport, md5);
}

if (import.meta.main) {
    const server = createServer({requestTimeout: 20000, headersTimeout: 10000}, async (req, res) => {
        try {
            const response = await forward(req, process.env, fetch);
            const bytes = Buffer.from(await response.arrayBuffer());
            res.writeHead(response.status, Object.fromEntries(response.headers));
            res.end(bytes);
        } catch {
            if (!res.headersSent) res.writeHead(502, {'Cache-Control': 'no-store', 'Content-Type': 'application/json'});
            res.end('{"error":8}');
        }
    });
    server.listen(8787, '127.0.0.1');
}
