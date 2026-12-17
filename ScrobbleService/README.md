# Last.fm service for Poddrop

Users sign in on Last.fm and approve Poddrop in their browser. This service signs three Last.fm requests on behalf of the Mac app. The shared secret stays on the server. Self-built copies can also use their own Last.fm application credentials directly in the app.

## Run the offline tests

Use Node.js 24.12 or later. No npm packages, network access, user accounts or API credentials are required.

```sh
cd ScrobbleService
node --test worker.test.mjs
```

The tests use the same synthetic signatures as the Swift client. They cover browser authorization, single plays and batches of up to 50 tracks, Unicode, request validation, rate limiting, network errors and response filtering.

## Deploy a Worker

1. [Register your own Last.fm application](https://www.last.fm/api/account/create). The name and website on that registration will appear on the consent page.
2. Create a dedicated HTTPS Worker using `worker.mjs` as its ES module. Disable request and response recording. The module needs `fetch`, Web Crypto and the standard Web Streams APIs.
3. Set `LASTFM_KEY` and `LASTFM_SECRET` as private runtime bindings. Enter the 32-character values in the host's secret manager. Keep them out of source control, build logs, URLs and downloaded apps.
4. Configure a request limit at the edge. For Cloudflare, the included `wrangler.toml` configures the `LASTFM_LIMIT` binding. Choose a namespace ID separate from any other project on the account. Without this binding, the fallback allows up to 60 requests per minute per address in each running instance. Instances share no counters. The edge must overwrite `CF-Connecting-IP` with the actual client address. If that header is unavailable, the instance uses one shared counter.

For a Cloudflare account with Wrangler already configured, choose a unique Worker name in `wrangler.toml`, deploy it and use the interactive secret prompts.

```sh
wrangler deploy
wrangler secret put LASTFM_KEY
wrangler secret put LASTFM_SECRET
```

Until both bindings are present, requests to Last.fm are disabled. `GET /health` checks only that the service is running. It never tests or reveals credentials. `GET /` explains the service to users.

## Alternative Node deployment

Set the same two private environment variables in a process manager and run `node node.mjs`. This adapter listens on `127.0.0.1:8787`. Route HTTPS requests from a reverse proxy on the same host. Overwrite `X-Real-IP` with the client's IP and `X-Forwarded-Proto` with the incoming scheme. Enforce timeouts, a 192 KiB request limit and rate limiting on the proxy. Disable access logs and request body capture. Keep the loopback port private.

## Configure the app

Package only the public HTTPS address in the app's `Contents/Resources/PoddropScrobbling.plist` before signing. It contains a single string named `endpoint` with a value like `https://scrobbles.example.org/v1/lastfm`. Use a host you control with no port, query, credentials or trailing slash. The endpoint must accept POST directly. Redirects fail closed.

Test a release by choosing **Last.fm** in Poddrop, connecting a test account in the browser and submitting one eligible play. Verify it appears once on the user's profile. Disconnect in Poddrop and revoke the test authorization in [Last.fm settings](https://www.last.fm/settings/applications).

## Request and privacy details

The app sends native JSON requests to `POST /v1/lastfm` with a method name and a flat dictionary of string parameters. Only the following operations are accepted.

| Method | Input | Data returned to Poddrop |
| --- | --- | --- |
| `auth.getToken` | Empty dictionary | Temporary authorization token and the public application identifier for the browser |
| `auth.getSession` | Approved token | Session key |
| `track.scrobble` | Session key, 1–50 artists, titles and play times, optional albums and durations | Accepted and ignored counts, timestamps and result codes |

The service sends the signed form directly to Last.fm. It does not store user credentials, track data or listening history. Its temporary rate counters use salted hashes. The username and password are entered only on Last.fm. The user can choose to keep the session key in macOS Keychain.

A timeout after submitting plays can leave the result unknown. The service never retries the request automatically. Check the Last.fm profile before retrying. HTTP 502 responses carry a short `X-Poddrop-Failure` diagnostic with the failure stage or upstream status code. Avoid logging actual request and response data when troubleshooting.
