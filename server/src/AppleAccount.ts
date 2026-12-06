import type { GroupInvitationSenderCheck, InvitationDeviceAddress, NotificationGroupInvitation } from './AccountNotifications'
import { DurableObject } from 'cloudflare:workers'
import { base64url, errors, jwtVerify } from 'jose'
import { type Env, isRecord, json, readJSON } from './types'
import { certifyDevice, importP256VerificationKey, verifyDeviceProof } from './DeviceIdentity'
import { publicAccountIndex } from './NotificationIndex'
import { AccountNotifications, type NotificationAuth, type NotificationDevice, type NotificationCall, type DeliveryStatus } from './AccountNotifications'
import { AccountOrdinaryGroupReplies, type OrdinaryGroupReplyPacket, type OrdinaryGroupReplyStatus } from './AccountOrdinaryGroupReplies'
import { AccountContactDeletions, type ContactDeletionAddress, type ContactDeletionRelayPacket } from './AccountContactDeletions'
import { AccountDirectRestoreRelay, type DirectRestoreRelayCandidate, type DirectRestoreRelayPacket } from './AccountDirectRestoreRelay'
import { AccountDirectRestoreDevices, type DirectRestoreDevicePublication } from './AccountDirectRestoreDevices'
import { createAppAttestEnrollmentVerifier, macAttestationPolicy, type EnrollmentPolicy, type VerifiedAppAttestKey } from './AppAttestEnrollment'

import { appleKeys, appleAuthorizationConfigured, appleDeletionToken, revokeAppleAuthorization } from './AppleAuthorization'
const devicePattern = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i
const objectPattern = /^[a-f0-9]{64}$/
const deviceLifetime = 30 * 86400000
const deviceRenewalWindow = 2 * 86400000
const maximumDevices = 8
const legacyCallRenewalKey = 'call-renewal'
const callRenewalKey = (deviceID: string) => `${legacyCallRenewalKey}:${deviceID}`
const randomSecret = () => hex(crypto.getRandomValues(new Uint8Array(32)))
const hex = (bytes: Uint8Array) => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('')
const digest = async (secret: string) => hex(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(secret))))
const verifyMacEnrollment = createAppAttestEnrollmentVerifier()
interface Challenge { deviceID: string; nonce: string; issuedAt: number; expiresAt: number }
interface NativeSignInProof { publicKey: string; signature: string; deviceKey?: string }
interface CallRenewal {
    deviceID: string; tokenHash: string
    roomID: string; sessionID: string; expiresAt: number
}

function matchesSecretHash(expected: string, actual: string): boolean {
    return objectPattern.test(actual) && crypto.subtle.timingSafeEqual(
        new TextEncoder().encode(expected), new TextEncoder().encode(actual))
}

function isNativeSignInProof(value: unknown): value is NativeSignInProof {
    return isRecord(value) && typeof value.publicKey === 'string' && value.publicKey.length === 87
        && typeof value.signature === 'string' && value.signature.length === 86
        && (value.deviceKey === undefined || (typeof value.deviceKey === 'string' && value.deviceKey.length === 87))
}

async function nativeSignInNonce(attempt: Challenge, identityToken: string, proof: NativeSignInProof): Promise<string | null> {
    try {
        const signature = base64url.decode(proof.signature)
        if (signature.length !== 64 || base64url.encode(signature) !== proof.signature) return null
        const key = await importP256VerificationKey(proof.publicKey)
        const fields = ['ridecom.apple-enrollment.v1', attempt.deviceID, attempt.nonce, await digest(identityToken)]
        if (proof.deviceKey !== undefined) {
            await importP256VerificationKey(proof.deviceKey)
            fields.push(proof.deviceKey)
        }
        const message = new TextEncoder().encode(fields.join('\n'))
        if (!await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, signature, message)) return null
        return await digest(`ridecom.apple-sign-in-key.v1\n${proof.publicKey}`)
    } catch { return null }
}
interface DeletionReceipt {
    userID?: string; observers?: { deviceID: string; tokenHash: string }[]
    deviceID: string; tokenHash: string; deletedAt: number; expiresAt: number
    rooms?: string[]; mediaAttempts?: number; mediaRetryAt?: number
    appleToken?: string; appleAuthorizationRevoked?: boolean; attempts?: number; retryAt?: number
}
interface DeletionPreparation { id: string; expiresAt: number }
interface DeletionResult { deleted: true; appleAuthorizationRevoked: boolean; appleRevocationPending?: true; newerAccountPreserved?: true; mediaCleanupPending?: true }
const retryDelays = [60000, 300000, 1800000, 7200000, 21600000]
interface DeviceAttestationChallenge { nonce: string; expiresAt: number; attempts?: number }
interface DeviceAttestation extends VerifiedAppAttestKey {
    index: string; owner: string; claimID: string; submissionHash: string; expiresAt: number
}
interface Device {
    tokenHash: string; expiresAt: number
    identityKeyHash?: string
    attestationChallenge?: DeviceAttestationChallenge
    attestation?: DeviceAttestation
    notificationRevision?: number
}
type NotificationDeviceMutation = 'applied' | 'superseded' | 'unauthorized'
interface AttestationSubmission { nonce: string; keyID: string; attestation: string }
export interface DeviceIdentity { userID: string; deviceID: string; expiresAt: number }
interface ReplyMailboxAdmission { deviceID: string; sessionBinding: string; expiresAt: number }

export class AppleAuthAttempt extends DurableObject<Env> {
    async issue(deviceID: string): Promise<Challenge & { challengeID: string }> {
        const attempt = { deviceID, nonce: randomSecret(), issuedAt: Date.now(), expiresAt: Date.now() + 300000 }
        this.ctx.storage.kv.put('challenge', attempt)
        await this.ctx.storage.setAlarm(attempt.expiresAt)
        return { ...attempt, challengeID: this.ctx.id.toString() }
    }

    async exchange(identityToken: string, proof?: NativeSignInProof): Promise<{ subject: string; deviceID: string; issuedAt: number; nonce: string } | null> {
        const attempt = this.ctx.storage.kv.get<Challenge>('challenge')
        if (!attempt || attempt.expiresAt <= Date.now()) return null
        // Reserve a verification attempt before any external await. Restarting
        // the object or racing requests must not reset the work budget.
        const count = this.ctx.storage.kv.get<number>('verificationAttempts') ?? 0
        if (count >= 5) return null
        this.ctx.storage.kv.put('verificationAttempts', count + 1)
        const expectedNonce = proof === undefined ? attempt.nonce : await nativeSignInNonce(attempt, identityToken, proof)
        if (expectedNonce === null) return null
        let subject: string
        let issuedAt = attempt.issuedAt
        try {
            const { payload } = await jwtVerify(identityToken, appleKeys, {
                algorithms: ['RS256'], issuer: 'https://appleid.apple.com', audience: this.env.APPLE_CLIENT_ID,
                requiredClaims: ['sub', 'iat', 'exp', 'nonce'], clockTolerance: 0
            })
            if (payload.nonce !== expectedNonce || payload.aud !== this.env.APPLE_CLIENT_ID
                || typeof payload.sub !== 'string' || !payload.sub || payload.sub.length > 1024
                || typeof payload.iat !== 'number' || payload.iat > Date.now() / 1000 + 60) return null
            subject = payload.sub
            // A network retry cannot turn proof issued before deletion into a fresh sign-in.
            if (proof !== undefined) issuedAt = Math.min(issuedAt, payload.iat * 1000)
        } catch (error) {
            if (error instanceof errors.JOSEError && !['ERR_JWKS_TIMEOUT', 'ERR_JWKS_INVALID'].includes(error.code)) return null
            throw new Error('Apple verification unavailable')
        }
        // Verification can suspend. Consume synchronously after rechecking so two
        // concurrent exchanges cannot mint credentials from the same proof.
        const current = this.ctx.storage.kv.get<Challenge>('challenge')
        if (!current || current.nonce !== attempt.nonce || current.expiresAt <= Date.now()) return null
        this.ctx.storage.kv.delete('challenge')
        this.ctx.storage.kv.delete('verificationAttempts')
        await this.ctx.storage.deleteAlarm()
        return { subject, deviceID: attempt.deviceID, issuedAt, nonce: attempt.nonce }
    }

    async alarm(): Promise<void> { await this.ctx.storage.deleteAll() }
}

export class UserAccount extends DurableObject<Env> {
    private readonly notifications = new AccountNotifications(this.ctx.storage)
    private readonly notificationDeviceMutations = new Map<string, Promise<NotificationDeviceMutation>>()
    private readonly contactDeletions = new AccountContactDeletions(this.ctx.storage)
    private readonly directRestoreRelay = new AccountDirectRestoreRelay(this.ctx.storage)
    private readonly directRestoreDevices = new AccountDirectRestoreDevices(this.ctx.storage)
    private readonly ordinaryGroupReplies = new AccountOrdinaryGroupReplies(this.ctx.storage)
    // Keep the replaceable verifier on the instance, outside the RPC prototype.
    protected readonly verifyMacAttestation = verifyMacEnrollment

    async ordinaryGroupReplyOpen(auth: NotificationAuth, slot: string, expiresAt: number) {
        if (!this.notifications.authorized(auth)) return 'unauthorized'
        const result = this.ordinaryGroupReplies.open(auth.deviceID, slot, expiresAt)
        if (result === 'ok') await this.ensureMailboxExpiry(expiresAt)
        return result
    }
    ordinaryGroupReplyInbox(auth: NotificationAuth, slot: string) {
        return this.notifications.authorized(auth) ? this.ordinaryGroupReplies.inbox(auth.deviceID, slot) : null
    }
    ordinaryGroupReplyAcknowledge(auth: NotificationAuth, slot: string, packet: OrdinaryGroupReplyPacket) {
        return this.notifications.authorized(auth) ? this.ordinaryGroupReplies.acknowledge(auth.deviceID, slot, packet) : 'unauthorized'
    }
    async ordinaryGroupReplyAccept(owner: string, slot: string, recipient: string, packet: OrdinaryGroupReplyPacket,
        { expectedExpiry, admission }: { expectedExpiry?: number; admission?: ReplyMailboxAdmission }
    ): Promise<OrdinaryGroupReplyStatus> {
        if (admission) {
            const { deviceID, sessionBinding, expiresAt } = admission
            const author = await this.authenticateBoundSession(owner, deviceID, sessionBinding)
            if (author && this.notifications.authorized(author)) {
                const result = this.ctx.storage.transactionSync(() => {
                    const opened = this.ordinaryGroupReplies.open(deviceID, slot, expiresAt)
                    return opened === 'ok' ? this.ordinaryGroupReplies.accept(slot, recipient, packet) : opened
                })
                if (result === 'ok') await this.ensureMailboxExpiry(expiresAt)
                return result
            }
            // Only a background submission carries a verified, fixed mailbox expiry.
            if (expectedExpiry === undefined) return 'unauthorized'
        }
        const result = this.notifications.isCurrent(owner)
            ? this.ordinaryGroupReplies.accept(slot, recipient, packet, expectedExpiry) : 'missing'
        return admission && result === 'missing' ? 'unauthorized' : result
    }
    private async ensureMailboxExpiry(expiresAt: number) {
        const scheduled = await this.ctx.storage.getAlarm()
        // An earlier account alarm checks every mailbox and schedules the next expiry.
        if (scheduled === null || scheduled > expiresAt) await this.scheduleExpiry()
    }
    ordinaryGroupReplyReceipt(owner: string, slot: string, recipient: string, id: string) {
        return this.notifications.isCurrent(owner) ? this.ordinaryGroupReplies.receipt(slot, recipient, id) : null
    }

    async contactDeletionPublish(auth: NotificationAuth, slotHash: string, packet: ContactDeletionRelayPacket) {
        if (!this.notifications.authorized(auth)) return 'unauthorized'
        const state = this.contactDeletions.publish(auth, slotHash, packet)
        if (state === 'pending' || state === 'received') await this.scheduleExpiry()
        return state
    }
    async contactDeletionRetire(auth: NotificationAuth, slotHash: string, value: ContactDeletionAddress) {
        if (!this.notifications.authorized(auth)) return 'unauthorized'
        const state = this.contactDeletions.retire(auth, slotHash, value)
        if (state === 'retired') await this.scheduleExpiry()
        return state
    }
    contactDeletionReceipt(auth: NotificationAuth, slotHash: string) {
        return this.notifications.authorized(auth) ? this.contactDeletions.readReceipt(auth, slotHash) : null
    }
    contactDeletionNotice(owner: string, slotHash: string, recipient: string, key: string) {
        return this.contactDeletions.readNotice(owner, slotHash, recipient, key)
    }
    contactDeletionAcknowledge(owner: string, slotHash: string, recipient: string, key: string, id: string, packet: string) {
        return this.contactDeletions.acknowledge(owner, slotHash, recipient, key, id, packet)
    }

    async directRestoreRelayPut(userID: string, value: DirectRestoreRelayPacket) {
        const { deviceID, sessionBinding } = value.recipient
        const recipient = await this.authenticateBoundSession(userID, deviceID, sessionBinding)
        if (!recipient || !this.notifications.authorized(recipient)) return 'unauthorized'
        const result = this.directRestoreRelay.put(value)
        if (result === 'queued') await this.ensureMailboxExpiry(value.expiresAt)
        return result
    }
    directRestoreRelayPending(auth: NotificationAuth, sessionBinding: string) {
        return this.notifications.authorized(auth) ? this.directRestoreRelay.pending(auth.deviceID, sessionBinding) : []
    }
    directRestoreRelayRead(auth: NotificationAuth, sessionBinding: string, candidate: DirectRestoreRelayCandidate) {
        return this.notifications.authorized(auth)
            ? this.directRestoreRelay.read(auth.deviceID, sessionBinding, candidate) : null
    }
    directRestoreRelayRetire(auth: NotificationAuth, sessionBinding: string, id: string) {
        return this.notifications.authorized(auth) && this.directRestoreRelay.retire(auth.deviceID, sessionBinding, id)
    }
    async directRestoreDevicePublish(auth: NotificationAuth, scope: string, value: DirectRestoreDevicePublication) {
        if (!this.notifications.authorized(auth) || auth.deviceID !== value.deviceID) return 'unauthorized'
        const result = this.directRestoreDevices.publish(scope, value)
        if (result === 'stored') await this.ensureMailboxExpiry(value.expiresAt)
        return result
    }
    async directRestoreDeviceRevoke(auth: NotificationAuth, scope: string) {
        if (!this.notifications.authorized(auth)) return 'unauthorized'
        const result = this.directRestoreDevices.revoke(scope, auth.deviceID)
        if (typeof result === 'string') return result
        await this.ensureMailboxExpiry(result.expiresAt)
        return 'revoked'
    }
    async directRestoreDeviceRead(owner: string, scope: string) {
        if (!this.notifications.isCurrent(owner)) return null
        const initial = this.directRestoreDevices.publication(scope)
        if (!initial) return null
        const session = await this.authenticateBoundSession(owner, initial.deviceID, initial.sessionBinding)
        if (!session || !this.notifications.authorized(session)) return null
        const current = this.directRestoreDevices.publication(scope)
        if (!current || current.deviceID !== initial.deviceID || current.sessionBinding !== initial.sessionBinding
            || current.issuedAt !== initial.issuedAt || current.expiresAt !== initial.expiresAt
            || current.packet !== initial.packet) return null
        return { expiresAt: current.expiresAt, packet: current.packet }
    }
    async groupInvitationBegin(value: NotificationGroupInvitation) {
        const result = this.notifications.beginInvitation(value)
        if (result === 'notify' || result === 'stored' || (result === 'duplicate' && await this.ctx.storage.getAlarm() === null)) {
            await this.scheduleExpiry()
        }
        return result
    }
    groupInvitationGet(userID: string, requestID: string) { return this.notifications.invitation(userID, requestID) }
    groupInvitationStatus(userID: string, requestID: string, includePendingSender = false) {
        return this.notifications.invitationStatus(userID, requestID, includePendingSender)
    }
    groupInvitationIDsForAdditionalDevice(auth: NotificationAuth, recipientKey: string) {
        return this.notifications.invitationIDsForAdditionalDevice(auth, recipientKey)
    }
    groupInvitationAddDevice(auth: NotificationAuth, requestID: string, address: InvitationDeviceAddress) {
        return this.notifications.addInvitationDevice(auth, requestID, address)
    }
    groupInvitationDevices(sender: NotificationAuth, recipient: string, requestID: string) {
        return this.notifications.invitationDevices(sender, recipient, requestID)
    }
    groupInvitationPending(userID: string, recipientKey: string) { return this.notifications.pendingInvitations(userID, recipientKey) }
    groupInvitationDelivery(auth: NotificationAuth, recipientKey: string, requestID: string, verifiedSender: NotificationAuth) {
        return this.notifications.invitationForDelivery(auth, recipientKey, requestID, verifiedSender)
    }
    groupInvitationSenderState(auth: NotificationAuth, recipient: string, id: string) {
        return this.notifications.groupInvitationSenderState(auth, recipient, id)
    }
    groupInvitationSendBudget(auth: NotificationAuth, recipient: string, id: string, background: boolean) {
        return this.notifications.takeGroupInvitationSendBudget(auth, recipient, id, background)
    }
    async authenticateBoundSession(userID: string, deviceID: string, sessionBinding: string): Promise<NotificationAuth | null> {
        const device = this.ctx.storage.kv.get<Device>(`device:${deviceID}`)
        if (!device || await digest(device.tokenHash) !== sessionBinding) return null
        if (this.authenticate(deviceID, device.tokenHash)?.userID !== userID) return null
        return { accountID: this.ctx.id.toString(), userID, deviceID, tokenHash: device.tokenHash }
    }
    async groupInvitationCancelUnstored(auth: NotificationAuth, recipient: string, id: string) {
        const result = this.notifications.cancelUnstoredGroupInvitation(auth, recipient, id)
        if (result === 'cancelled') await this.scheduleExpiry()
        return result
    }
    groupInvitationFinish(userID: string, requestID: string, actorID: string, discard = false,
                          recipientAuth?: NotificationAuth, expectedExpiry?: number, senderCheck?: GroupInvitationSenderCheck) {
        return this.notifications.finishInvitation(userID, requestID, actorID, discard, recipientAuth, expectedExpiry, senderCheck)
    }
    groupInvitationCandidates(userID: string, requestID: string) { return this.notifications.invitationCandidates(userID, requestID) }
    notificationAuthorized(auth: NotificationAuth) { return this.notifications.authorized(auth) }
    async notificationUpdateDevice(auth: NotificationAuth, revision: number | null, value: NotificationDevice | null) {
        const previous = this.notificationDeviceMutations.get(auth.deviceID)
        const mutation = (async () => {
            await previous?.catch(() => undefined)
            return this.applyNotificationDeviceMutation(auth, revision, value)
        })()
        this.notificationDeviceMutations.set(auth.deviceID, mutation)
        try { return await mutation }
        finally {
            if (this.notificationDeviceMutations.get(auth.deviceID) === mutation) {
                this.notificationDeviceMutations.delete(auth.deviceID)
            }
        }
    }

    private async applyNotificationDeviceMutation(
        auth: NotificationAuth, revision: number | null, value: NotificationDevice | null
    ): Promise<NotificationDeviceMutation> {
        const storage = this.ctx.storage
        const key = `device:${auth.deviceID}`
        const credential = storage.kv.get<Device>(key)
        if (!credential || !this.notifications.authorized(auth)) return 'unauthorized'
        if (credential.notificationRevision !== undefined
            && (revision === null || revision <= credential.notificationRevision)) return 'superseded'

        if (value) {
            // Keep ownership checks for APNs tokens shared across account changes.
            await this.env.NOTIFICATION_INDEX.getByName(value.tokenIndex).bind({
                accountID: auth.accountID, userID: auth.userID, deviceID: auth.deviceID,
                registrationID: value.registrationID, expiresAt: value.expiresAt
            })
        }
        const result = storage.transactionSync(() => {
            const current = storage.kv.get<Device>(key)
            if (!current || !this.notifications.authorized(auth)) return null
            const previous = value
                ? this.notifications.register(auth, value)?.previous
                : this.notifications.removeDevice(auth)
            if (previous === undefined) return null
            if (revision !== null) storage.kv.put(key, { ...current, notificationRevision: revision })
            return { previous }
        })
        if (!result) {
            if (value) await this.removeNotificationIndex(value, auth.userID)
            return 'unauthorized'
        }
        if (result.previous) await this.removeNotificationIndex(result.previous, auth.userID)
        return 'applied'
    }
    notificationActivateGrant(auth: NotificationAuth, hash: string) { return this.notifications.activateGrant(auth, hash) }
    notificationRevokeGrant(auth: NotificationAuth, hash?: string) { return this.notifications.revokeGrant(auth, hash) }
    notificationGrantActive(userID: string, hash: string) { return this.notifications.grantActive(userID, hash) }
    notificationMutationBudget(auth: NotificationAuth) { return this.notifications.takeMutationBudget(auth) }
    notificationSendBudget(auth: NotificationAuth) { return this.notifications.takeSendBudget(auth) }
    async notificationBegin(value: NotificationCall) { const result = this.notifications.begin(value); await this.scheduleExpiry(); return result }
    notificationCandidates(userID: string, requestID: string) { return this.notifications.candidates(userID, requestID) }
    notificationDeliveryCurrent(userID: string, requestID: string, deviceID: string, registrationID: string) { return this.notifications.deliveryCurrent(userID, requestID, deviceID, registrationID) }
    notificationFinish(userID: string, requestID: string, status: DeliveryStatus) { this.notifications.finish(userID, requestID, status) }
    notificationInvalidToken(userID: string, deviceID: string, registrationID: string) { this.notifications.invalidToken(userID, deviceID, registrationID) }
    notificationGet(userID: string, requestID: string) { return this.notifications.get(userID, requestID) }
    notificationCancel(userID: string, requestID: string, senderID: string) { return this.notifications.cancel(userID, requestID, senderID) }

    async register(deviceID: string, tokenHash: string, issuedAt: number,
                   identityKeyHash?: string): Promise<DeviceIdentity | 'stale-proof' | 'deletion-pending' | null> {
        this.prune()
        const deletion = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        if (deletion?.appleToken || deletion?.rooms?.length || this.ctx.storage.kv.get('deletionPreparation')) return 'deletion-pending'
        if (deletion && (!Number.isFinite(issuedAt) || issuedAt <= deletion.deletedAt)) return 'stale-proof'
        const previousDevice = this.ctx.storage.kv.get<Device>(`device:${deviceID}`)
        if (!previousDevice && [...this.ctx.storage.kv.list({ prefix: 'device:' })].length >= maximumDevices) return null
        const previousNotification = this.notifications.device(deviceID)
        const expiresAt = Date.now() + deviceLifetime
        // Public identity is stable across device expiry/sign-out, and retired only
        // by account deletion. Never derive it from the private DO locator.
        const userID = this.ctx.storage.kv.get<string>('userID') ?? randomSecret()
        if (!objectPattern.test(userID)) throw new Error('Invalid account identity')
        this.ctx.storage.transactionSync(() => {
            this.ctx.storage.kv.put('userID', userID)
            this.ctx.storage.kv.put<Device>(`device:${deviceID}`, { tokenHash, expiresAt, identityKeyHash,
                attestation: previousDevice?.attestation })
            this.notifications.invalidateDevice(deviceID)
        })
        if (previousNotification) await this.removeNotificationIndex(previousNotification, userID)
        await this.scheduleExpiry()
        return { userID, deviceID, expiresAt }
    }

    attachRoom(publicUserID: string, roomID: string): boolean {
        if (!objectPattern.test(roomID) || this.ctx.storage.kv.get('userID') !== publicUserID) return false
        const key = `room:${roomID}`
        if (!this.ctx.storage.kv.get(key) && [...this.ctx.storage.kv.list({ prefix: 'room:' })].length >= 8) return false
        // Index before any provider allocation. Deletion atomically transfers this
        // reference into its outbox, including operations still queued in the room.
        this.ctx.storage.kv.put(key, publicUserID)
        return true
    }
    detachRoom(publicUserID: string, roomID: string): void {
        if (this.ctx.storage.kv.get(`room:${roomID}`) === publicUserID) this.ctx.storage.kv.delete(`room:${roomID}`)
    }

    async rememberCallRenewal(deviceID: string, tokenHash: string, roomID: string,
        sessionID: string, expiresAt: number): Promise<boolean> {
        const now = Date.now()
        if (expiresAt <= now || !this.authenticate(deviceID, tokenHash)) return false
        const storage = this.ctx.storage
        const key = callRenewalKey(deviceID)
        const renewals = this.pruneCallRenewals(now)
        const legacy = renewals.get(legacyCallRenewalKey)
        const legacyForDevice = legacy?.deviceID === deviceID ? legacy : undefined
        const existing = renewals.get(key) ?? legacyForDevice
        if (existing && existing.expiresAt > expiresAt) return false
        // An expired device can still have an unexpired continuation. Bound both formats together.
        if (!existing && renewals.size >= maximumDevices) return false
        storage.transactionSync(() => {
            storage.kv.put<CallRenewal>(key, { deviceID, tokenHash, roomID, sessionID, expiresAt })
            if (legacyForDevice) storage.kv.delete(legacyCallRenewalKey)
        })
        await this.scheduleExpiry()
        return true
    }

    authorizeCallRenewal(deviceID: string, tokenHash: string, roomID: string, sessionID: string): DeviceIdentity | null {
        const renewal = this.ctx.storage.kv.get<CallRenewal>(callRenewalKey(deviceID))
            ?? this.ctx.storage.kv.get<CallRenewal>(legacyCallRenewalKey)
        const userID = this.ctx.storage.kv.get<string>('userID')
        if (!userID || renewal?.deviceID !== deviceID || renewal.expiresAt <= Date.now()
            || renewal.roomID !== roomID || renewal.sessionID !== sessionID
            || !matchesSecretHash(renewal.tokenHash, tokenHash)) return null
        return { userID, deviceID, expiresAt: renewal.expiresAt }
    }

    private callRenewals() {
        return this.ctx.storage.kv.list<CallRenewal>({ prefix: legacyCallRenewalKey })
    }

    private pruneCallRenewals(now: number) {
        const renewals = new Map(this.callRenewals())
        for (const [key, renewal] of renewals) {
            if (renewal.expiresAt > now) continue
            this.ctx.storage.kv.delete(key)
            renewals.delete(key)
        }
        return renewals
    }

    authenticate(deviceID: string, tokenHash: string, identityKeyHash?: string): DeviceIdentity | null {
        const userID = this.ctx.storage.kv.get<string>('userID')
        const device = this.ctx.storage.kv.get<Device>(`device:${deviceID}`)
        if (!userID || !objectPattern.test(userID) || !device || device.expiresAt <= Date.now() || !crypto.subtle.timingSafeEqual(
            new TextEncoder().encode(device.tokenHash), new TextEncoder().encode(tokenHash))) return null
        if (identityKeyHash !== undefined && device.identityKeyHash !== undefined
            && identityKeyHash !== device.identityKeyHash) return null
        return { userID, deviceID, expiresAt: device.expiresAt }
    }

    async renewDeviceCredential(deviceID: string, tokenHash: string, identityKeyHash: string,
                                proofExpiresAt: number): Promise<DeviceIdentity | null> {
        const now = Date.now()
        const identity = this.authenticate(deviceID, tokenHash)
        const key = `device:${deviceID}`
        const device = this.ctx.storage.kv.get<Device>(key)
        if (!identity || device?.identityKeyHash !== identityKeyHash || proofExpiresAt <= now
            || this.ctx.storage.kv.get('deletionPreparation')) return null
        if (identity.expiresAt - now > deviceRenewalWindow) return identity
        if (proofExpiresAt !== Math.floor(identity.expiresAt / 1000) * 1000) return null

        // Recheck and replace synchronously. A revoked device is never added back.
        this.ctx.storage.kv.put<Device>(key, { ...device, expiresAt: now + deviceLifetime })
        await this.scheduleExpiry()
        return this.authenticate(deviceID, tokenHash, identityKeyHash)
    }

    async issueAttestationChallenge(deviceID: string, tokenHash: string): Promise<DeviceAttestationChallenge | null> {
        if (!this.authenticate(deviceID, tokenHash)) return null
        const key = `device:${deviceID}`
        const device = this.ctx.storage.kv.get<Device>(key)
        if (!device) return null
        const now = Date.now()
        if (device.attestationChallenge && device.attestationChallenge.expiresAt > now) {
            const { nonce, expiresAt } = device.attestationChallenge
            return { nonce, expiresAt }
        }
        const challenge = { nonce: randomSecret(), expiresAt: Math.min(now + 300_000, device.expiresAt) }
        this.ctx.storage.kv.put(key, { ...device, attestationChallenge: challenge })
        await this.scheduleExpiry()
        return challenge.expiresAt > Date.now() && this.authenticate(deviceID, tokenHash) ? challenge : null
    }

    async enrollAttestation(deviceID: string, tokenHash: string, input: AttestationSubmission, policy: EnrollmentPolicy) {
        const { nonce, keyID, attestation } = input
        const submissionHash = await digest(JSON.stringify([nonce, keyID, attestation]))
        const identity = this.authenticate(deviceID, tokenHash)
        if (!identity) return 'unauthorized'
        const key = `device:${deviceID}`
        const device = this.ctx.storage.kv.get<Device>(key)
        if (!device) return 'unauthorized'
        const saved = device.attestation
        if (saved?.submissionHash === submissionHash && saved.expiresAt > Date.now()) return { registered: true, expiresAt: saved.expiresAt }
        const pending = device.attestationChallenge
        if (pending?.nonce !== nonce || pending.expiresAt <= Date.now()) return 'unauthorized'
        const attempts = pending.attempts ?? 0
        if (attempts >= 5) return 'limited'
        pending.attempts = attempts + 1
        this.ctx.storage.kv.put(key, device)

        const bytes = Uint8Array.from(atob(attestation), char => char.charCodeAt(0))
        if (bytes.length > 16_384 || btoa(String.fromCharCode(...bytes)) !== attestation) return 'unauthorized'
        const verified = await this.verifyMacAttestation(bytes, keyID, nonce, policy)
        if (!verified) return 'unauthorized'
        const index = await digest(JSON.stringify([policy.environment, verified.appID, verified.publicKey]))
        const owner = await digest(JSON.stringify([identity.userID, deviceID]))
        const record: DeviceAttestation = { ...verified, index, owner, claimID: nonce, submissionHash, expiresAt: identity.expiresAt }
        if (!await this.env.APP_ATTEST_KEY_INDEX.getByName(index).claim(owner, nonce, record.expiresAt)) return 'conflict'

        const current = this.ctx.storage.kv.get<Device>(key)
        if (this.authenticate(deviceID, tokenHash)?.userID === identity.userID && current) {
            if (current.attestation?.submissionHash === submissionHash && current.attestation.expiresAt > Date.now()) {
                return { registered: true, expiresAt: current.attestation.expiresAt }
            }
            if (current.attestationChallenge?.nonce === nonce && current.attestationChallenge.expiresAt > Date.now()) {
                delete current.attestationChallenge
                const previous = current.attestation
                current.attestation = record
                this.ctx.storage.kv.put(key, current)
                // Revoke the previous binding only after the new one is durable.
                await this.releaseAttestation(previous)
                await this.scheduleExpiry()
                return this.authenticate(deviceID, tokenHash)?.userID === identity.userID
                    ? { registered: true, expiresAt: record.expiresAt } : 'unauthorized'
            }
        }
        if (current?.attestation?.claimID !== nonce || current.attestation.index !== index) await this.releaseAttestation(record)
        return 'unauthorized'
    }

    private async releaseAttestation(record: DeviceAttestation | undefined) {
        if (!record) return
        try { await this.env.APP_ATTEST_KEY_INDEX.getByName(record.index).release(record.owner, record.claimID) }
        catch { /* The owner is already inactive here. The index's alarm bounds retention. */ }
    }

    async revoke(deviceID: string, tokenHash: string): Promise<boolean> {
        const identity = this.authenticate(deviceID, tokenHash)
        let revokesRenewal = false
        for (const key of [callRenewalKey(deviceID), legacyCallRenewalKey]) {
            const renewal = this.ctx.storage.kv.get<CallRenewal>(key)
            if (renewal?.deviceID !== deviceID || (!identity
                && (renewal.expiresAt <= Date.now() || !matchesSecretHash(renewal.tokenHash, tokenHash)))) continue
            this.ctx.storage.kv.delete(key)
            revokesRenewal = true
        }
        if (!identity) {
            if (revokesRenewal) await this.scheduleExpiry()
            return revokesRenewal
        }
        const previousNotification = this.notifications.device(deviceID)
        const attestation = this.ctx.storage.kv.get<Device>(`device:${deviceID}`)?.attestation
        this.ctx.storage.kv.delete(`device:${deviceID}`)
        this.notifications.invalidateDevice(deviceID)
        await this.releaseAttestation(attestation)
        if (previousNotification) await this.removeNotificationIndex(previousNotification, identity.userID)
        await this.scheduleExpiry()
        return true
    }

    deletionResult(deviceID: string, tokenHash: string): DeletionResult | null {
        this.prune()
        const receipt = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        if (!receipt || ![receipt, ...(receipt.observers ?? [])].some(observer => observer.deviceID === deviceID && crypto.subtle.timingSafeEqual(
            new TextEncoder().encode(observer.tokenHash), new TextEncoder().encode(tokenHash)))) return null
        // Receipt retries must not tell an old device to remove a new Apple grant.
        if (this.ctx.storage.kv.get('userID')) return { deleted: true, appleAuthorizationRevoked: false, newerAccountPreserved: true }
        return { deleted: true, appleAuthorizationRevoked: receipt.appleAuthorizationRevoked === true,
            ...(receipt.appleToken ? { appleRevocationPending: true as const } : {}),
            ...(receipt.rooms?.length ? { mediaCleanupPending: true as const } : {}) }
    }

    async eraseWithAppleProof(deviceID: string, tokenHash: string, code: string, subject: string, nonce: string, expectedUserID?: string): Promise<DeletionResult | null> {
        if (this.deletionResult(deviceID, tokenHash)) return this.erase(deviceID, tokenHash)
        // This method is reached only after fresh Apple subject/device verification
        // by the Worker. The public ID constrains the deletion generation; it is
        // never used to select another account's DO.
        if (expectedUserID !== undefined) {
            if (!objectPattern.test(expectedUserID)) return null
            const current = this.ctx.storage.kv.get<string>('userID')
            if (current && current !== expectedUserID) return { deleted: true, appleAuthorizationRevoked: false, newerAccountPreserved: true }
            const receipt = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
            if (!current && receipt?.userID === expectedUserID) {
                // A second owner device may resume a pending cancellation without
                // minting another Apple token or invalidating the original receipt.
                receipt.observers = [...(receipt.observers ?? []).filter(item => item.deviceID !== deviceID), { deviceID, tokenHash }].slice(-8)
                this.ctx.storage.kv.put('deletion', receipt)
                return this.erase(deviceID, tokenHash)
            }
            if (receipt?.appleToken || receipt?.rooms?.length) throw new Error('Previous deletion cleanup pending')
        } else if (!this.authenticate(deviceID, tokenHash)) return null
        if (this.ctx.storage.kv.get('deletionPreparation')) throw new Error('Deletion preparation pending')
        const preparation = { id: crypto.randomUUID(), expiresAt: Date.now() + 30000 }
        this.ctx.storage.kv.put('deletionPreparation', preparation)
        await this.scheduleExpiry()
        try {
            const token = await appleDeletionToken(this.env, code, subject, nonce)
            if (this.ctx.storage.kv.get<DeletionPreparation>('deletionPreparation')?.id !== preparation.id) throw new Error('Deletion preparation expired')
            this.ctx.storage.kv.delete('deletionPreparation')
            return await this.erase(deviceID, tokenHash, token, expectedUserID)
        } finally {
            if (this.ctx.storage.kv.get<DeletionPreparation>('deletionPreparation')?.id === preparation.id) this.ctx.storage.kv.delete('deletionPreparation')
            await this.scheduleExpiry()
        }
    }

    async erase(deviceID: string, tokenHash: string, appleToken?: string, expectedUserID?: string): Promise<DeletionResult | null> {
        if (this.ctx.storage.kv.get('deletionPreparation')) throw new Error('Deletion preparation pending')
        if (!this.deletionResult(deviceID, tokenHash)) {
            const userID = this.ctx.storage.kv.get<string>('userID')
            if (expectedUserID === undefined ? !this.authenticate(deviceID, tokenHash) : userID && userID !== expectedUserID) return null
            const now = Date.now()
            const notificationDevices = this.notifications.devices()
            const attestations = Array.from(this.ctx.storage.kv.list<Device>({ prefix: 'device:' }), ([, device]) => device.attestation)
            const rooms = [...this.ctx.storage.kv.list<string>({ prefix: 'room:' })].filter(([, owner]) => owner === userID).map(([key]) => key.slice('room:'.length))
            this.ctx.storage.transactionSync(() => {
                this.ctx.storage.kv.delete('userID')
                for (const [key] of this.callRenewals()) this.ctx.storage.kv.delete(key)
                this.notifications.invalidateAll()
                this.contactDeletions.clear()
                this.directRestoreRelay.clear()
                this.directRestoreDevices.clear()
                this.ordinaryGroupReplies.clear()
                for (const prefix of ['device:', 'room:']) for (const [key] of this.ctx.storage.kv.list({ prefix })) this.ctx.storage.kv.delete(key)
                // The token is held only for deletion retries, never routine login.
                this.ctx.storage.kv.put('deletion', { userID: userID ?? expectedUserID, deviceID, tokenHash, deletedAt: now, expiresAt: now + 86400000,
                    ...(appleToken ? { appleToken, attempts: 0, retryAt: now } : {}),
                    ...(rooms.length ? { rooms, mediaAttempts: 0, mediaRetryAt: now } : {}) })
            })
            // Authority was removed synchronously above. Index cleanup cannot restore it.
            await Promise.all(attestations.map(this.releaseAttestation.bind(this)))
            if (userID) {
                await Promise.all(notificationDevices.map(value => this.removeNotificationIndex(value, userID)))
                try { await publicAccountIndex(this.env, userID).remove(this.ctx.id.toString(), userID) }
                catch { /* An unreachable index expires; account checks already reject its old route. */ }
            }
        }
        await Promise.all([this.retryAppleRevocation(), this.retryMediaCleanup()])
        await this.scheduleExpiry()
        return this.deletionResult(deviceID, tokenHash)
    }

    private async removeNotificationIndex(value: NotificationDevice, userID: string) {
        try { await this.env.NOTIFICATION_INDEX.get(this.env.NOTIFICATION_INDEX.idFromName(value.tokenIndex)).remove(this.ctx.id.toString(), userID, value.registrationID) }
        catch { /* Bounded by the expired/revoked device; deletion must not depend on notification availability. */ }
    }

    private async retryMediaCleanup() {
        const receipt = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        if (!receipt?.rooms?.length || !receipt.userID || receipt.mediaRetryAt === undefined || receipt.mediaRetryAt > Date.now()) return
        const attempt = receipt.mediaAttempts ?? 0
        receipt.mediaAttempts = Math.min(attempt + 1, retryDelays.length + 1)
        receipt.mediaRetryAt = Date.now() + (retryDelays[attempt] ?? 60000)
        this.ctx.storage.kv.put('deletion', receipt)
        await this.scheduleExpiry()
        const completed = await Promise.all(receipt.rooms.map(async room => {
            try {
                const response = await this.env.SIGNALING_ROOM.get(this.env.SIGNALING_ROOM.idFromString(room)).fetch(new Request('https://internal/retire-account', {
                    method: 'POST', body: JSON.stringify({ publicUserID: receipt.userID, accountID: this.ctx.id.toString() })
                }))
                return response.ok ? room : null
            } catch { return null }
        }))
        const current = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        if (current?.tokenHash !== receipt.tokenHash || current.userID !== receipt.userID) return
        current.rooms = current.rooms?.filter(room => !completed.includes(room))
        if (!current.rooms?.length) {
            delete current.rooms; delete current.mediaAttempts; delete current.mediaRetryAt
            current.expiresAt = Date.now() + 86400000
        }
        this.ctx.storage.kv.put('deletion', current)
    }

    private async retryAppleRevocation() {
        const receipt = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        if (!receipt?.appleToken || receipt.retryAt === undefined || receipt.retryAt > Date.now()) return
        const attempt = receipt.attempts ?? 0
        // Persist a bounded retry schedule before external I/O. Concurrent DELETE
        // and alarm requests cannot duplicate this attempt, even after a restart.
        receipt.attempts = Math.min(attempt + 1, retryDelays.length + 1)
        receipt.retryAt = Date.now() + (retryDelays[attempt] ?? 60000)
        this.ctx.storage.kv.put('deletion', receipt)
        await this.scheduleExpiry()
        try { await revokeAppleAuthorization(this.env, receipt.appleToken) }
        catch { return }
        const current = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        if (current?.tokenHash !== receipt.tokenHash || current.appleToken !== receipt.appleToken) return
        delete current.appleToken; delete current.retryAt; delete current.attempts
        current.appleAuthorizationRevoked = true
        current.expiresAt = Date.now() + 86400000
        this.ctx.storage.kv.put('deletion', current)
    }

    private prune() {
        this.notifications.prune()
        this.notifications.pruneGroupInvitationResults()
        this.notifications.pruneUnstoredGroupCancellations()
        this.contactDeletions.prune()
        this.directRestoreRelay.prune()
        this.directRestoreDevices.prune()
        this.ordinaryGroupReplies.prune()
        const preparation = this.ctx.storage.kv.get<DeletionPreparation>('deletionPreparation')
        if (preparation && preparation.expiresAt <= Date.now()) this.ctx.storage.kv.delete('deletionPreparation')
        const receipt = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        if (receipt && !receipt.appleToken && !receipt.rooms?.length && receipt.expiresAt <= Date.now()) this.ctx.storage.kv.delete('deletion')
        this.pruneCallRenewals(Date.now())
        for (const [key, device] of this.ctx.storage.kv.list<Device>({ prefix: 'device:' })) {
            if (device.expiresAt <= Date.now()) {
                this.ctx.storage.kv.delete(key)
                continue
            }
            const expiredChallenge = device.attestationChallenge && device.attestationChallenge.expiresAt <= Date.now()
            const expiredAttestation = device.attestation && device.attestation.expiresAt <= Date.now()
            if (expiredChallenge || expiredAttestation) {
                if (expiredChallenge) delete device.attestationChallenge
                if (expiredAttestation) delete device.attestation
                this.ctx.storage.kv.put(key, device)
            }
        }
    }
    private async scheduleExpiry() {
        const devices = [...this.ctx.storage.kv.list<Device>({ prefix: 'device:' })].map(([, device]) => device)
        const receipt = this.ctx.storage.kv.get<DeletionReceipt>('deletion')
        const preparation = this.ctx.storage.kv.get<DeletionPreparation>('deletionPreparation')
        const pending = !!receipt?.appleToken || !!receipt?.rooms?.length
        const deadlines = [...this.notifications.deadlines(), ...this.contactDeletions.deadlines(), ...this.ordinaryGroupReplies.deadlines(),
            ...this.directRestoreRelay.deadlines(), ...this.directRestoreDevices.deadlines(),
            ...[...this.callRenewals()].map(([, renewal]) => renewal.expiresAt),
            ...devices.map(device => Math.min(device.expiresAt, device.attestationChallenge?.expiresAt ?? Infinity,
                device.attestation?.expiresAt ?? Infinity)), ...(preparation ? [preparation.expiresAt] : []),
            ...(receipt?.appleToken && receipt.retryAt !== undefined && (receipt.attempts ?? 0) <= retryDelays.length ? [receipt.retryAt] : []),
            ...(receipt?.rooms?.length && receipt.mediaRetryAt !== undefined && (receipt.mediaAttempts ?? 0) <= retryDelays.length ? [receipt.mediaRetryAt] : []),
            ...(receipt && !pending ? [receipt.expiresAt] : [])]
        if (deadlines.length) await this.ctx.storage.setAlarm(Math.min(...deadlines))
        else await this.ctx.storage.deleteAlarm()
    }
    async alarm(): Promise<void> { this.prune(); await Promise.all([this.retryAppleRevocation(), this.retryMediaCleanup()]); await this.scheduleExpiry() }
}

function deviceCredential(token: string, env: Env) {
    const [version, accountID, deviceID, secret, extra] = token.split('.')
    if (version !== 'ri1' || !objectPattern.test(accountID ?? '') || !devicePattern.test(deviceID ?? '')
        || !objectPattern.test(secret ?? '') || extra !== undefined) return null
    try { return { account: env.USER_ACCOUNT.get(env.USER_ACCOUNT.idFromString(accountID)), accountID, deviceID, secret } }
    catch { return null }
}

export async function notificationAuth(token: string, env: Env): Promise<NotificationAuth | null> {
    const credential = deviceCredential(token, env)
    if (!credential) return null
    const tokenHash = await digest(credential.secret)
    const identity = await credential.account.authenticate(credential.deviceID, tokenHash)
    return identity ? { accountID: credential.accountID, userID: identity.userID, deviceID: identity.deviceID, tokenHash } : null
}

export async function authenticateDevice(token: string, env: Env, call?: { roomID: string; sessionID: string }) {
    const credential = deviceCredential(token, env)
    if (!credential) return null
    const tokenHash = await digest(credential.secret)
    const identity = await credential.account.authenticate(credential.deviceID, tokenHash)
    // Internal connection accounting survives public identity retirement, so a
    // still-live lease cannot be bypassed by deleting and registering again.
    if (identity) return { ...identity, accountID: credential.accountID, tokenHash, continuing: false }
    if (!call) return null
    const continuing = await credential.account.authorizeCallRenewal(
        credential.deviceID, tokenHash, call.roomID, call.sessionID)
    return continuing ? { ...continuing, accountID: credential.accountID, tokenHash, continuing: true } : null
}

export async function accountRequest(request: Request, env: Env): Promise<Response> {
    const path = new URL(request.url).pathname
    try {
        if (path === '/api/auth/device-attestation/challenge' || path === '/api/auth/device-attestation') {
            return await deviceAttestationRequest(request, env, path.endsWith('/challenge'))
        }
        if (path === '/api/auth/identity') {
            if (request.method !== 'POST') return json({ error: 'Method not allowed' }, 405)
            const authorization = request.headers.get('Authorization') ?? ''
            const credential = authorization.startsWith('Bearer ') && authorization.length <= 512
                ? deviceCredential(authorization.slice(7), env) : null
            if (!credential) return json({ error: 'Unauthorized' }, 401)
            const tokenHash = await digest(credential.secret)
            const identity = await credential.account.authenticate(credential.deviceID, tokenHash)
            if (!identity) return json({ error: 'Unauthorized' }, 401)
            const limited = await limitEnrollment(request, env)
            if (limited) return limited
            const sessionBinding = await digest(tokenHash)
            const body = await readJSON(request)
            if (typeof body.deviceKey !== 'string' || body.deviceKey.length !== 87) throw new Error('body')
            const identityKeyHash = await digest(body.deviceKey)
            const current = async () => (await credential.account.authenticate(
                credential.deviceID, tokenHash, identityKeyHash))?.userID === identity.userID
            if (!await current()) return json({ error: 'Unauthorized' }, 401)
            const result = await certifyDevice({ ...identity, sessionBinding }, new URL(request.url).origin, body, env)
            // Signing and route publication can suspend. Recheck the same session.
            if (!await current()) return json({ error: 'Unauthorized' }, 401)
            await publicAccountIndex(env, identity.userID).bind({ accountID: credential.accountID,
                userID: identity.userID, expiresAt: identity.expiresAt })
            if (!await current()) return json({ error: 'Unauthorized' }, 401)
            return json(result)
        }
        if (path === '/api/auth/session' || path === '/api/auth/account') {
            const authorization = request.headers.get('Authorization') ?? ''
            const credential = authorization.startsWith('Bearer ') && authorization.length <= 512
                ? deviceCredential(authorization.slice(7), env) : null
            if (!credential) return json({ error: 'Unauthorized' }, 401)
            const tokenHash = await digest(credential.secret)
            if (path === '/api/auth/account') {
                if (request.method !== 'DELETE') return json({ error: 'Method not allowed' }, 405)
                const previous = await credential.account.deletionResult(credential.deviceID, tokenHash)
                if (!previous && request.body) {
                    if (!appleAuthorizationConfigured(env)) return json({ error: 'Apple authorization unavailable' }, 503)
                    const limited = await limitEnrollment(request, env); if (limited) return limited
                    const body = await readJSON(request)
                    if (typeof body.challengeID !== 'string' || !objectPattern.test(body.challengeID)
                        || typeof body.identityToken !== 'string' || !body.identityToken || body.identityToken.length > 16384
                        || typeof body.authorizationCode !== 'string' || !body.authorizationCode || body.authorizationCode.length > 8192
                        || (body.expectedUserID !== undefined && (typeof body.expectedUserID !== 'string' || !objectPattern.test(body.expectedUserID)))) return json({ error: 'Invalid proof' }, 400)
                    if (body.expectedUserID === undefined && !await credential.account.authenticate(credential.deviceID, tokenHash)) return json({ error: 'Unauthorized' }, 401)
                    const attempt = env.APPLE_AUTH_ATTEMPT.get(env.APPLE_AUTH_ATTEMPT.idFromString(body.challengeID))
                    const proof = await attempt.exchange(body.identityToken)
                    if (!proof || proof.deviceID !== credential.deviceID
                        || env.USER_ACCOUNT.idFromName(await digest(`apple:${proof.subject}`)).toString() !== credential.accountID) return json({ error: 'Unauthorized' }, 401)
                    const result = await credential.account.eraseWithAppleProof(credential.deviceID, tokenHash, body.authorizationCode, proof.subject, proof.nonce, body.expectedUserID)
                    return result ? json(result) : json({ error: 'Unauthorized' }, 401)
                }
                const result = await credential.account.erase(credential.deviceID, tokenHash)
                return result ? json(result) : json({ error: 'Unauthorized' }, 401)
            }
            if (request.method === 'DELETE') {
                return await credential.account.revoke(credential.deviceID, tokenHash) ? json({}) : json({ error: 'Unauthorized' }, 401)
            }
            if (request.method !== 'GET' && request.method !== 'POST') return json({ error: 'Method not allowed' }, 405)
            const identity = await credential.account.authenticate(credential.deviceID, tokenHash)
            if (!identity) return json({ error: 'Unauthorized' }, 401)
            if (request.method === 'GET') return json(identity)
            if (env.APPLE_AUTH_ENABLED !== 'true' || !env.APPLE_CLIENT_ID) return json({ error: 'Apple enrollment is unavailable' }, 503)
            const limited = await limitEnrollment(request, env)
            if (limited) return limited
            const sessionBinding = await digest(tokenHash)
            const verified = await verifyDeviceProof({ ...identity, sessionBinding }, new URL(request.url).origin,
                'renewDeviceCredential', '', await readJSON(request), env)
            if (!verified) return json({ error: 'Unauthorized' }, 401)
            const renewed = await credential.account.renewDeviceCredential(
                credential.deviceID, tokenHash, await digest(verified.recipientKey), verified.expiresAt)
            return renewed ? json(renewed) : json({ error: 'Unauthorized' }, 401)
        }
        if (!['/api/auth/apple/challenge', '/api/auth/apple/session'].includes(path)) return json({ error: 'Not found' }, 404)
        if (env.APPLE_AUTH_ENABLED !== 'true' || !env.APPLE_CLIENT_ID) return json({ error: 'Apple enrollment is unavailable' }, 503)
        if (request.method !== 'POST') return json({ error: 'Method not allowed' }, 405)
        const limited = await limitEnrollment(request, env)
        if (limited) return limited
        const body: Record<string, unknown> = await readJSON(request)
        if (path.endsWith('/challenge')) {
            if (typeof body.deviceID !== 'string' || !devicePattern.test(body.deviceID)) return json({ error: 'Invalid device' }, 400)
            const attempt = env.APPLE_AUTH_ATTEMPT.get(env.APPLE_AUTH_ATTEMPT.newUniqueId())
            return json(await attempt.issue(body.deviceID.toLowerCase()))
        }
        if (typeof body.challengeID !== 'string' || !objectPattern.test(body.challengeID)
            || typeof body.identityToken !== 'string' || body.identityToken.length > 16384 || !body.identityToken) return json({ error: 'Invalid proof' }, 400)
        let attempt: DurableObjectStub<AppleAuthAttempt>
        try { attempt = env.APPLE_AUTH_ATTEMPT.get(env.APPLE_AUTH_ATTEMPT.idFromString(body.challengeID)) }
        catch { return json({ error: 'Invalid proof' }, 400) }
        const proof = body.signInProof
        if (proof !== undefined && !isNativeSignInProof(proof)) return json({ error: 'Invalid proof' }, 400)
        const verified = await attempt.exchange(body.identityToken, proof)
        if (!verified) return json({ error: 'Unauthorized' }, 401)
        // Object names can also appear in provider metadata. Do not use Apple's
        // raw subject as either a stored field or the Durable Object's name.
        const account = env.USER_ACCOUNT.getByName(await digest(`apple:${verified.subject}`))
        const secret = randomSecret()
        const identityKeyHash = proof?.deviceKey === undefined ? undefined : await digest(proof.deviceKey)
        const identity = await account.register(verified.deviceID, await digest(secret), verified.issuedAt, identityKeyHash)
        if (identity === 'deletion-pending') return json({ error: 'Account deletion is still pending', code: 'deletion_pending' }, 409)
        if (identity === 'stale-proof') return json({ error: 'Prepare Apple sign-in again' }, 401)
        if (!identity) return json({ error: 'Device registration limit reached', code: 'device_limit_reached' }, 409)
        return json({ ...identity, accessToken: `ri1.${account.id.toString()}.${identity.deviceID}.${secret}` })
    } catch (error) {
        return error instanceof Error && error.message === 'body'
            ? json({ error: 'Invalid body' }, 400) : json({ error: 'Account service unavailable' }, 503)
    }
}

async function deviceAttestationRequest(request: Request, env: Env, issuing: boolean): Promise<Response> {
    if (request.method !== 'POST') return json({ error: 'Method not allowed' }, 405)
    const policy = env.DEVICE_ATTESTATION_ENABLED === 'true'
        ? macAttestationPolicy(env.DEVICE_ATTESTATION_MAC_POLICY, env.APPLE_CLIENT_ID) : null
    if (!policy || !env.APP_ATTEST_KEY_INDEX) return json({ error: 'Device attestation is unavailable' }, 503)
    const authorization = request.headers.get('Authorization') ?? ''
    const credential = authorization.startsWith('Bearer ') && authorization.length <= 512
        ? deviceCredential(authorization.slice(7), env) : null
    if (!credential) return json({ error: 'Unauthorized' }, 401)
    const tokenHash = await digest(credential.secret)
    if (!await credential.account.authenticate(credential.deviceID, tokenHash)) return json({ error: 'Unauthorized' }, 401)
    const limited = await limitEnrollment(request, env)
    if (limited) return limited
    const body: Record<string, unknown> = await readJSON(request)
    if (issuing) {
        if (Object.keys(body).length !== 0) return json({ error: 'Invalid body' }, 400)
        const issued = await credential.account.issueAttestationChallenge(credential.deviceID, tokenHash)
        return issued ? json(issued) : json({ error: 'Unauthorized' }, 401)
    }
    const { nonce, keyID, attestation } = body
    if (Object.keys(body).length !== 3 || typeof nonce !== 'string' || !objectPattern.test(nonce)
        || typeof keyID !== 'string' || !/^[A-Za-z0-9+/]{43}=$/.test(keyID)
        || typeof attestation !== 'string' || attestation.length === 0 || attestation.length > 21_848
        || !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(attestation)) return json({ error: 'Invalid body' }, 400)
    const result = await credential.account.enrollAttestation(credential.deviceID, tokenHash, { nonce, keyID, attestation }, policy)
    if (result === 'limited') return json({ error: 'Attestation challenge attempt limit reached' }, 429)
    if (result === 'conflict') return json({ error: 'Attestation key already registered' }, 409)
    return result === 'unauthorized' ? json({ error: 'Unauthorized' }, 401) : json(result)
}

async function limitEnrollment(request: Request, env: Env): Promise<Response | null> {
    // Only the edge-provided source is used, never a device ID or a
    // client-selected forwarding header. No source IP is stored in a DO.
    const source = request.headers.get('CF-Connecting-IP')
    if (!source || source.length > 64 || !env.APPLE_ENROLLMENT_IP_LIMIT || !env.APPLE_ENROLLMENT_GLOBAL_LIMIT) {
        return json({ error: 'Apple enrollment is unavailable' }, 503)
    }
    const sourceKey = await digest(`${Math.floor(Date.now() / 86400000)}:${source}`)
    if (!(await env.APPLE_ENROLLMENT_IP_LIMIT.limit({ key: sourceKey })).success
        || !(await env.APPLE_ENROLLMENT_GLOBAL_LIMIT.limit({ key: 'apple-enrollment' })).success) {
        const response = json({ error: 'Too many sign-in attempts', code: 'enrollment_rate_limited' }, 429)
        response.headers.set('Retry-After', '60')
        return response
    }
    return null
}
