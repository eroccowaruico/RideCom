import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { CompactEncrypt, importJWK } from 'jose';
import { Miniflare, Response } from 'miniflare';
import { unstable_readConfig } from 'wrangler';

export const workerCompatibilityDate = unstable_readConfig({
    config: fileURLToPath(new URL('../../wrangler.toml', import.meta.url)),
}).compatibility_date;

export async function sealInvitationSubmission(body, relayKey) {
    const key = await importJWK({ kty: 'OKP', crv: 'X25519', x: relayKey.x }, 'ECDH-ES');
    return new CompactEncrypt(Buffer.from(JSON.stringify(body)))
        .setProtectedHeader({ alg: 'ECDH-ES', enc: 'A256GCM', kid: relayKey.kid })
        .encrypt(key);
}

const credentialSeed = randomBytes(32).toString('hex');
const runtimeDevices = new WeakMap();

export function callTestCredential(runtime, subject = 'rider', device = 'primary') {
    let devices = runtimeDevices.get(runtime);
    if (!devices) {
        devices = new Map();
        runtimeDevices.set(runtime, devices);
    }
    const deviceName = `${subject}/${device}`;
    if (!devices.has(deviceName)) devices.set(deviceName, registerCallTestDevice(runtime, subject, deviceName));
    return devices.get(deviceName);
}

async function registerCallTestDevice(runtime, subject, deviceName) {
    const accounts = await runtime.getDurableObjectNamespace('USER_ACCOUNT');
    const accountID = accounts.idFromName(`test-call/${subject}`);
    const hash = value => createHash('sha256').update(value).digest('hex');
    const deviceID = hash(deviceName).slice(0, 32).replace(/^(........)(....)(....)(....)(............)$/, '$1-$2-$3-$4-$5');
    const secret = hash(`${credentialSeed}/${deviceName}`);
    const tokenHash = hash(secret);
    const account = accounts.get(accountID);
    const identity = await account.authenticate(deviceID, tokenHash)
        ?? await account.register(deviceID, tokenHash, Date.now());
    assert.ok(identity?.userID, 'Register a device in the local account fixture');
    return `ri1.${accountID}.${deviceID}.${secret}`;
}

export const room = 'a'.repeat(64);
export const offer = { type: 'offer', sdp: 'v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:0\r\na=sctp-port:5000\r\n' };
export const provider = { requests: [], serial: 0, upstreamFails: false, upstreamGone: false };
export async function makeRuntime(overrides = {}, { storageDirectory, appleKeys = [], clockOffsetMs = 0, fixedNowMs, adjustableClock = false, enrollmentLimits = true, apiLimit = 600, appleAuthorization, apns, afterInboxSnapshot, onInvitationStore, attestationRoot, onAttestationVerified, trackReplyStorage, appAttestationIndex = true, rejectSignalForRoom, rateLimitSignalForRoom, trace = false, sandboxSender, deviceLifetimeMs, callRenewalFailure, failFirstRoomDetach = false, rejectEstablishment, rateLimitedIcePath } = {}) {
    const inboxSnapshotURL = 'https://fixture.test/group-inbox-snapshot';
    const invitationStoreURL = 'https://fixture.test/group-invitation-store';
    const attestationVerifiedURL = 'https://fixture.test/attestation-verified';
    const clockAdvanceURL = 'https://fixture.test/clock-advance';
    const clock = clockOffsetMs || fixedNowMs !== undefined
        ? `const systemNow = Date.now; Date.now = () => ${fixedNowMs === undefined ? `systemNow() + ${Number(clockOffsetMs)}` : Number(fixedNowMs)};\n`
        : '';
    const attestationVerifier = attestationRoot ? `
        verifyMacAttestation = async (attestation, keyID, nonce, policy) => {
            const root = Uint8Array.from(atob(${JSON.stringify(attestationRoot)}), c => c.charCodeAt(0));
            const verified = await createAppAttestEnrollmentVerifier(root)(attestation, keyID, nonce, policy, new Date(Date.now()));
            if (verified && ${Boolean(onAttestationVerified)}) await fetch('${attestationVerifiedURL}');
            return verified;
        };` : '';
    const storageObservation = trackReplyStorage ? `
        function observeStorage(Type) {
            return class extends Type {
                writes = { put: 0, setAlarm: 0 };
                constructor(ctx, env) {
                    super(ctx, env);
                    for (const [target, method] of [[ctx.storage.kv, 'put'], [ctx.storage, 'setAlarm']]) {
                        const original = target[method].bind(target);
                        Object.defineProperty(target, method, { value: (...args) => {
                            this.writes[method]++;
                            return original(...args);
                        }});
                    }
                }
                async replyStorageState() {
                    return JSON.stringify({ ...this.writes, alarm: await this.ctx.storage.getAlarm() });
                }
                async clearReplyAlarm() { await this.ctx.storage.deleteAlarm(); }
            };
        }` : '';
    const signalFixture = rejectSignalForRoom || rateLimitSignalForRoom;
    const testWorkerFetch = adjustableClock || signalFixture || rateLimitedIcePath ? `{ ...productionWorker, async fetch(request, env, ctx) {
        ${adjustableClock ? `if (request.url === '${clockAdvanceURL}') {
            testClockOffset += Number(await request.text());
            return new Response(null, { status: 204 });
        }` : ''}
        ${signalFixture ? `if (request.headers.get('Upgrade')?.toLowerCase() === 'websocket') {
            const path = new URL(request.url).pathname;
            const signalInRoom = room => room && path.startsWith('/api/rooms/' + room + '/sessions/') && path.endsWith('/signal');
            if (signalInRoom(${JSON.stringify(rejectSignalForRoom)})) {
                return new Response(null, { status: 401 });
            }
            if (signalInRoom(${JSON.stringify(rateLimitSignalForRoom)}) && !didLimitSignal) {
                didLimitSignal = true;
                return new Response(null, { status: 429, headers: { 'Retry-After': '3' } });
            }
        }` : ''}
        ${rateLimitedIcePath ? `if (request.method === 'POST' && new URL(request.url).pathname === ${JSON.stringify(rateLimitedIcePath)}) {
            if (!iceRetryAfter) {
                iceRetryAfter = Date.now() + 3000;
                return Response.json({ code: 'api_rate_limited' }, { status: 429, headers: { 'Retry-After': '3' } });
            }
            if (Date.now() < iceRetryAfter) return new Response(null, { status: 400 });
        }` : ''}
        return productionWorker.fetch(request, env, ctx);
    } }` : 'productionWorker';
    const source = afterInboxSnapshot || onInvitationStore || attestationRoot || trackReplyStorage || adjustableClock
        || signalFixture || rateLimitedIcePath || deviceLifetimeMs !== undefined || callRenewalFailure || failFirstRoomDetach ? { modules: [
        { type: 'ESModule', path: 'fixture.mjs', contents: `
            export { AppleAuthAttempt, AppAttestKeyIndex, UsageGuard } from './index.js';
            import productionWorker, { UserAccount as ProductionAccount, NotificationIndex as ProductionIndex,
                SignalingRoom as ProductionRoom, createAppAttestEnrollmentVerifier } from './index.js';
            ${signalFixture ? 'let didLimitSignal = false;' : ''}
            ${rateLimitedIcePath ? 'let iceRetryAfter;' : ''}
            ${adjustableClock ? `const testSystemNow = ${fixedNowMs === undefined ? 'Date.now' : `() => ${Number(fixedNowMs)}`};
                let testClockOffset = 0; Date.now = () => testSystemNow() + testClockOffset;` : ''}
            ${storageObservation}
            export const NotificationIndex = ${trackReplyStorage ? 'observeStorage(ProductionIndex)' : 'ProductionIndex'};
            export const SignalingRoom = ${adjustableClock ? `class extends ProductionRoom {
                constructor(ctx, env) {
                    super(ctx, env);
                    this.storage = ctx.storage;
                }
                async fetch(request) {
                    if (request.url === 'https://fixture.test/scheduled-room-alarm') {
                        return Response.json(await this.storage.getAlarm());
                    }
                    if (request.method === 'POST' && request.url === 'https://fixture.test/run-room-alarm') {
                        await this.alarm();
                        return new Response(null, { status: 204 });
                    }
                    return super.fetch(request);
                }
            }` : 'ProductionRoom'};
            export class UserAccount extends ${trackReplyStorage ? 'observeStorage(ProductionAccount)' : 'ProductionAccount'} {
                ${adjustableClock ? `
                seedLegacyCallRenewal(record) { this.ctx.storage.kv.put('call-renewal', record); }
                callRenewalRecordKeys() { return [...this.ctx.storage.kv.list({ prefix: 'call-renewal' })].map(([key]) => key); }
                async runAccountAlarm() { await this.alarm(); }` : ''}
                ${failFirstRoomDetach ? `
                failNextRoomDetach = true;
                detachRoom(...args) {
                    if (this.failNextRoomDetach) {
                        this.failNextRoomDetach = false;
                        throw new Error('Temporary room index cleanup failure');
                    }
                    return super.detachRoom(...args);
                }` : ''}
                ${callRenewalFailure === 'check' ? `
                authenticationsBeforeFailure = 0;
                failAuthenticationAt(attempt) { this.authenticationsBeforeFailure = attempt; }
                authenticate(...args) {
                    if (this.authenticationsBeforeFailure > 0 && --this.authenticationsBeforeFailure === 0) {
                        throw new Error('Temporary authentication failure');
                    }
                    return super.authenticate(...args);
                }` : ''}
                ${callRenewalFailure === 'record' ? `
                failNextCallRenewalRecord = true;
                async rememberCallRenewal(...args) {
                    if (this.failNextCallRenewalRecord) {
                        this.failNextCallRenewalRecord = false;
                        throw new Error('Temporary call renewal record failure');
                    }
                    return super.rememberCallRenewal(...args);
                }` : ''}
                ${deviceLifetimeMs === undefined ? '' : `
                async register(...args) {
                    const result = await super.register(...args);
                    if (!result?.deviceID) return result;
                    const key = 'device:' + result.deviceID;
                    const device = this.ctx.storage.kv.get(key);
                    const expiresAt = Date.now() + ${Number(deviceLifetimeMs)};
                    this.ctx.storage.kv.put(key, { ...device, expiresAt });
                    await this.ctx.storage.setAlarm(expiresAt);
                    return { ...result, expiresAt };
                }`}
                async groupInvitationPending(...args) {
                    const candidates = super.groupInvitationPending(...args);
                    if (${Boolean(afterInboxSnapshot)} && candidates.length) await fetch('${inboxSnapshotURL}');
                    return candidates;
                }
                async groupInvitationBegin(...args) {
                    if (!${Boolean(onInvitationStore)}) return super.groupInvitationBegin(...args);
                    await fetch('${invitationStoreURL}/before');
                    const result = await super.groupInvitationBegin(...args);
                    await fetch('${invitationStoreURL}/after');
                    return result;
                }
                ${attestationVerifier}
            }
            export default ${testWorkerFetch};` },
        { type: 'ESModule', path: 'index.js', contents: clock + await readFile('dist/index.js', 'utf8') }
    ] } : clock ? { script: clock + await readFile('dist/index.js', 'utf8') } : { scriptPath: 'dist/index.js' };
    const tracing = {
        compatibilityFlags: ['streaming_tail_worker', 'tail_worker_user_spans'],
        streamingTails: ['trace-fixture'],
    };
    const mainWorker = { name: 'ridecom-fixture', ...(trace ? tracing : {}),
        serviceBindings: sandboxSender ? {
            TEST_PREVIEW_SANDBOX_APNS_SENDER: { name: 'sandbox-apns-fixture', entrypoint: 'SandboxAPNSSender' },
        } : undefined,
        ratelimits: { ...(enrollmentLimits ? {
            APPLE_ENROLLMENT_IP_LIMIT: { namespace_id: '1001', simple: { limit: 30, period: 60 } },
            APPLE_ENROLLMENT_GLOBAL_LIMIT: { namespace_id: '1002', simple: { limit: 300, period: 60 } }
        } : {}), ...(apiLimit === false ? {} : { CALL_API_LIMIT: { namespace_id: '1005', simple: { limit: apiLimit, period: 60 } } }) },
        modules: true, ...source, compatibilityDate: workerCompatibilityDate,
        durableObjects: { SIGNALING_ROOM: { className: 'SignalingRoom', useSQLite: true }, USAGE_GUARD: { className: 'UsageGuard', useSQLite: true },
            NOTIFICATION_INDEX: { className: 'NotificationIndex', useSQLite: true },
            APPLE_AUTH_ATTEMPT: { className: 'AppleAuthAttempt', useSQLite: true }, USER_ACCOUNT: { className: 'UserAccount', useSQLite: true },
            ...(appAttestationIndex ? { APP_ATTEST_KEY_INDEX: { className: 'AppAttestKeyIndex', useSQLite: true } } : {}) },
        bindings: { SERVICE_ENABLED: 'true',
            CLOUDFLARE_SFU_APP_ID: 'test-app', CLOUDFLARE_SFU_APP_SECRET: 'test-secret',
            MAX_ROOM_PARTICIPANTS: '4', MAX_ACTIVE_SESSIONS: '16', MONTHLY_PARTICIPANT_SECONDS: '36000', LEASE_SECONDS: '600', ...overrides },
        outboundService: async request => {
            if (request.url === attestationVerifiedURL && onAttestationVerified) {
                await onAttestationVerified();
                return new Response(null, { status: 204 });
            }
            if (request.url === inboxSnapshotURL && afterInboxSnapshot) {
                await afterInboxSnapshot();
                return new Response(null, { status: 204 });
            }
            if (onInvitationStore && request.url.startsWith(`${invitationStoreURL}/`)) {
                await onInvitationStore(request.url.slice(invitationStoreURL.length + 1));
                return new Response(null, { status: 204 });
            }
            if (request.url === 'https://appleid.apple.com/auth/keys') return Response.json({ keys: appleKeys });
            if (request.url.startsWith('https://appleid.apple.com/auth/') && appleAuthorization) {
                assert.equal(request.method, 'POST');
                const reply = await appleAuthorization(new URL(request.url).pathname, new URLSearchParams(await request.text()));
                return new Response(await reply.arrayBuffer(), { status: reply.status, headers: reply.headers });
            }
            if (request.url.startsWith('https://api.sandbox.push.apple.com/') && apns) {
                const reply = await apns(request);
                return new Response(await reply.arrayBuffer(), { status: reply.status, headers: reply.headers });
            }
            const text = await request.text();
            const body = text ? JSON.parse(text) : undefined;
            provider.requests.push({ url: request.url, method: request.method, body });
            const isTurn = request.url.includes('/turn/keys/')
            assert.equal(request.headers.get('Authorization'), isTurn ? 'Bearer test-turn-secret' : 'Bearer test-secret');
            const url = new URL(request.url);
            assert.equal(url.hostname, 'rtc.live.cloudflare.com');
            if (provider.upstreamGone) return Response.json({}, { status: 410 });
            if (provider.upstreamFails) return Response.json({ errorCode: 'failure' }, { status: 503 });
            if (url.pathname.endsWith('/generate-ice-servers')) return Response.json({ iceServers: provider.turnServers ?? [
                { urls: ['stun:stun.cloudflare.com:3478'] },
                { urls: ['turn:turn.cloudflare.com:3478?transport=udp', 'turns:turn.cloudflare.com:443?transport=tcp'], username: `turn-user-${++provider.serial}`, credential: 'ephemeral-credential' }
            ] }, { status: 201 });
            if (url.pathname.endsWith('/revoke') && provider.onRevoke) await provider.onRevoke();
            if (url.pathname.endsWith('/revoke')) return provider.revokeFails ? Response.json({}, { status: 503 }) : new Response(null, { status: 204 });
            if (url.pathname.endsWith('/sessions/new')) {
                if (provider.onCreateSession) return provider.onCreateSession();
                return Response.json({ sessionId: `sfu-${++provider.serial}` }, { status: 201 });
            }
            if (url.pathname.endsWith('/datachannels/establish')) {
                const response = await provider.onEstablish?.();
                if (response) return response;
                if (provider.establishFails || rejectEstablishment?.(body)) {
                    return Response.json({}, { status: 503 });
                }
                return Response.json(provider.establishedChannel ?? { sessionDescription: { type: 'answer', sdp: 'mock-sfu-sdp' }, dataChannel: { id: 0 } });
            }
            if (url.pathname.endsWith('/datachannels/new')) return Response.json({ dataChannels: provider.requests.at(-1).body.dataChannels.map(c => ({ ...c, id: ++provider.serial })) });
            if (url.pathname.endsWith('/datachannels/close')) {
                return provider.onCloseChannels?.() ?? Response.json({ dataChannels: body.dataChannels });
            }
            if (url.pathname.endsWith('/tracks/update')) return Response.json({ requiresImmediateRenegotiation: false, tracks: provider.requests.at(-1).body.tracks });
            if (url.pathname.endsWith('/tracks/new')) {
                const body = provider.requests.at(-1).body;
                return Response.json({ sessionDescription: { type: body.sessionDescription ? 'answer' : 'offer', sdp: 'mock-sfu-sdp' },
                    requiresImmediateRenegotiation: !body.sessionDescription,
                    tracks: body.tracks.map((t, i) => ({ ...t, mid: String(i + (t.location === 'remote' ? 1 : 0)) })) });
            }
            if (url.pathname.endsWith('/renegotiate') || url.pathname.endsWith('/tracks/close')) return Response.json({});
            if (request.method === 'GET' && provider.onSessionStatus) return provider.onSessionStatus();
            return Response.json({ tracks: [{ mid: '0' }, { mid: '1' }] });
        }
    };
    const workers = [mainWorker];
    if (sandboxSender) workers.push({
        name: 'sandbox-apns-fixture',
        modules: true,
        scriptPath: 'dist/sandbox-apns/SandboxAPNSSender.js',
        compatibilityDate: workerCompatibilityDate,
        ...(sandboxSender === 'traced' ? tracing : {}),
        outboundService: mainWorker.outboundService,
    });
    if (trace || sandboxSender === 'traced') workers.push({
        name: 'trace-fixture',
        modules: true,
        script: 'export default { tailStream() { return () => {}; } };',
        compatibilityDate: workerCompatibilityDate,
    });
    const instance = new Miniflare({ durableObjectsPersist: storageDirectory, workers });
    await instance.ready;
    if (adjustableClock) instance.advanceClock = async milliseconds => {
        const response = await instance.dispatchFetch(clockAdvanceURL, { method: 'POST', body: String(milliseconds) });
        assert.equal(response.status, 204);
    };
    return instance;
}
