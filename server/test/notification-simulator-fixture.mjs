// Provisions only the loopback Worker used by the dedicated iPhone Simulator test.
import { generateKeyPairSync, randomBytes, randomUUID } from 'node:crypto'
import { lstatSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

const [phase, port, directory] = process.argv.slice(2)
if (!['prepare', 'prepare-app-call', 'send', 'prepare-group', 'read-app-call'].includes(phase) || !/^\d{1,5}$/.test(port)
    || Number(port) < 1 || Number(port) > 65535) {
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

function publicPeer(account) {
    return { memberID: account.memberID, deviceKey: account.deviceKey, userID: account.credential.userID }
}

async function prepareGroupInvitation() {
    const root = resolve(directory)
    const parent = lstatSync(root)
    if (!parent.isDirectory() || parent.uid !== process.getuid() || (parent.mode & 0o077) !== 0) {
        throw new Error('The local group fixture requires an owner-only output directory')
    }
    const output = join(root, 'group-invitation')
    mkdirSync(output, { mode: 0o700 })
    try {
        const receiver = await register('ui-group-receiver', 'local-validation-group-receiver')
        const sender = await register('ui-group-sender', 'local-validation-group-sender')
        const groupGrant = await call('/api/notifications/group-invitations/grants', 'POST',
            { senderUserID: sender.credential.userID }, receiver.credential.accessToken)
        const groupID = randomUUID()

        writeFileSync(join(output, 'sender.local.json'), JSON.stringify({
            local: sender, peer: publicPeer(receiver), contactID: randomUUID(), port: Number(port),
            groupID, groupSending: groupGrant,
        }), { mode: 0o600, flag: 'wx' })
        writeFileSync(join(output, 'receiver.local.json'), JSON.stringify({
            local: receiver, peer: publicPeer(sender), contactID: randomUUID(), port: Number(port),
            groupID, groupReceiving: groupGrant,
        }), { mode: 0o600, flag: 'wx' })
    } catch (error) {
        rmSync(output, { recursive: true })
        throw error
    }
    console.log('Local Worker authorized the group invitation sender and receiver.')
}

const fixturePath = join(directory, 'bootstrap.local.json')
if (phase === 'prepare-group') {
    await prepareGroupInvitation()
} else if (phase === 'prepare' || phase === 'prepare-app-call') {
    const receiver = await register('ui-notification-receiver', 'local-validation-apple-user')
    const sender = await register('ui-notification-sender', 'local-validation-notification-sender')
    const grant = await call('/api/notifications/grants', 'POST',
        { senderUserID: sender.credential.userID }, receiver.credential.accessToken)
    const callProofChallenge = randomUUID()
    writeFileSync(fixturePath, JSON.stringify({
        receiver,
        sender: publicPeer(sender),
        grant,
        contactID: randomUUID(),
        port: Number(port),
        deviceToken: randomBytes(32).toString('base64'),
        callProofChallenge,
    }), { mode: 0o600, flag: 'wx' })
    const senderFixture = phase === 'prepare-app-call'
        ? { local: sender, peer: publicPeer(receiver), contactID: randomUUID(), port: Number(port),
            callSending: grant, callProofChallenge }
        : { accessToken: sender.credential.accessToken }
    writeFileSync(join(directory, 'sender.local.json'), JSON.stringify(senderFixture), { mode: 0o600, flag: 'wx' })
    console.log('Local Worker authorized two trial accounts and a notification grant.')
} else {
    const app = JSON.parse(readFileSync(fixturePath, 'utf8'))
    let requestID
    if (phase === 'send') {
        const sender = JSON.parse(readFileSync(join(directory, 'sender.local.json'), 'utf8'))
        requestID = randomUUID()
        const result = await call('/api/notifications/calls', 'POST', { capability: app.grant.capability, requestID },
            sender.accessToken)
        if (result.status !== 'accepted' || result.requestID !== requestID) throw new Error('Local notification was not accepted')
    } else {
        const sends = readFileSync(join(directory, 'port.json.calls'), 'utf8').trim().split('\n').map(line => JSON.parse(line))
        if (sends.length !== 1 || sends[0].status !== 200 || typeof sends[0].requestID !== 'string') {
            throw new Error('Expected exactly one accepted App call request')
        }
        requestID = sends[0].requestID.toLowerCase()
    }
    const payload = JSON.parse(readFileSync(join(directory, 'port.json.apns'), 'utf8'))
    if (payload.requestID !== requestID || payload.recipientID !== app.receiver.credential.userID
            || payload.aps.category !== 'RIDEINTERCOM_CALL_REQUEST') {
        throw new Error('Simulated APNs did not receive the expected Worker payload')
    }
    payload.aps.alert = { title: 'RideCom cold call fixture', body: 'Local notification trial' }
    writeFileSync(join(directory, 'payload.apns'), JSON.stringify(payload), { mode: 0o600, flag: 'wx' })
    console.log('The local Worker accepted the call notification.')
}
