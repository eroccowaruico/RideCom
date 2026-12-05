// Provisions only the loopback Worker used by the dedicated iPhone Simulator test.
import { generateKeyPairSync, randomUUID } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

const [phase, port, directory] = process.argv.slice(2)
if (!['prepare', 'send'].includes(phase) || !/^\d{1,5}$/.test(port) || Number(port) < 1 || Number(port) > 65535) {
    throw new Error('Invalid local notification fixture command')
}

async function call(path, method, body, accessToken) {
    const response = await fetch(`http://127.0.0.1:${port}${path}`, {
        method,
        redirect: 'error',
        headers: {
            'Content-Type': 'application/json',
            ...(accessToken ? { Authorization: `Bearer ${accessToken}` } : {}),
        },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
        signal: AbortSignal.timeout(5000),
    })
    if (!response.ok) throw new Error(`Local Worker rejected ${method} ${path}: ${response.status}`)
    return response.json()
}

async function register(memberID, appleSubject) {
    const key = generateKeyPairSync('ec', { namedCurve: 'prime256v1' }).privateKey.export({ format: 'jwk' })
    const deviceKey = Buffer.concat([Buffer.from([4]), Buffer.from(key.x, 'base64url'), Buffer.from(key.y, 'base64url')])
        .toString('base64url')
    const deviceID = randomUUID()
    const data = await call('/fixture/register', 'POST', { memberID, appleSubject, deviceID, deviceKey })
    return { ...data, memberID, deviceID, deviceKey, rawKey: Buffer.from(key.d, 'base64url').toString('base64') }
}

const fixturePath = join(directory, 'bootstrap.local.json')
if (phase === 'prepare') {
    const receiver = await register('ui-notification-receiver', 'local-validation-apple-user')
    const sender = await register('ui-notification-sender', 'local-validation-notification-sender')
    await call('/api/notifications/device', 'PUT',
        { token: 'ab'.repeat(48), environment: 'sandbox', topic: 'fixture-app' }, receiver.credential.accessToken)
    const grant = await call('/api/notifications/grants', 'POST',
        { senderUserID: sender.credential.userID }, receiver.credential.accessToken)
    writeFileSync(fixturePath, JSON.stringify({
        receiver,
        sender: { memberID: sender.memberID, deviceKey: sender.deviceKey, userID: sender.credential.userID },
        grant,
        contactID: randomUUID(),
        port: Number(port),
    }), { mode: 0o600, flag: 'wx' })
    writeFileSync(join(directory, 'sender.local.json'), JSON.stringify({
        accessToken: sender.credential.accessToken,
    }), { mode: 0o600, flag: 'wx' })
    console.log('Local Worker authorized two trial accounts and a notification grant.')
} else {
    const app = JSON.parse(readFileSync(fixturePath, 'utf8'))
    const sender = JSON.parse(readFileSync(join(directory, 'sender.local.json'), 'utf8'))
    const requestID = randomUUID()
    const result = await call('/api/notifications/calls', 'POST', { capability: app.grant.capability, requestID },
        sender.accessToken)
    if (result.status !== 'accepted' || result.requestID !== requestID) throw new Error('Local notification was not accepted')
    const payload = JSON.parse(readFileSync(join(directory, 'port.json.apns'), 'utf8'))
    if (payload.requestID !== requestID || payload.recipientID !== app.receiver.credential.userID
            || payload.aps.category !== 'RIDEINTERCOM_CALL_REQUEST') {
        throw new Error('Simulated APNs did not receive the expected Worker payload')
    }
    payload.aps.alert = { title: 'RideCom cold call fixture', body: 'Local notification trial' }
    writeFileSync(join(directory, 'payload.apns'), JSON.stringify(payload), { flag: 'wx' })
    console.log('The local Worker accepted the call notification.')
}
