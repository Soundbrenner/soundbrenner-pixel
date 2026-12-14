export const monthlyLimit = 1000;
// Keep the existing Int64 wire shape for Mac clients that cache session status.
const noSessionExpiry = Number.MAX_SAFE_INTEGER;
const spendLimit = { threshold_amount: monthlyLimit, currency: 'USD', interval: 'month' };
const upstreamOrigin = 'https://api.openai.com';
const authOrigin = 'https://showtime.soundbrenner.com';
const encoder = new TextEncoder();

export class ServiceError extends Error {
    constructor(status, message, code) {
        super(message);
        this.status = status;
        this.code = code;
    }
}

export const json = (body, status = 200) => Response.json(body, { status, headers: { 'Cache-Control': 'no-store' } });
export const errorResponse = error => error instanceof ServiceError
    ? json({ error: { message: error.message, code: error.code } }, error.status)
    : json({ error: { message: 'Mediaforge team service is temporarily unavailable.' } }, 503);

export async function hash(value) {
    return bytesToHex(new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(value))));
}

function bytesToHex(bytes) {
    return Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
}

async function secretKey(env) {
    const bytes = Uint8Array.from(atob(env.ACCOUNT_STORAGE_KEY), character => character.charCodeAt(0));
    if (bytes.length !== 32) throw new ServiceError(503, 'Mediaforge team access is not configured.');
    return crypto.subtle.importKey('raw', bytes, 'AES-GCM', false, ['encrypt', 'decrypt']);
}

async function seal(env, scope, value) {
    const key = await secretKey(env);
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const encrypted = new Uint8Array(await crypto.subtle.encrypt(
        { name: 'AES-GCM', iv, additionalData: encoder.encode(scope) }, key, encoder.encode(value),
    ));
    return [iv, encrypted].map(bytes => btoa(String.fromCharCode(...bytes))).join('.');
}

async function unseal(env, scope, value) {
    const key = await secretKey(env);
    const [iv, ciphertext] = value.split('.').map(part => Uint8Array.from(atob(part), character => character.charCodeAt(0)));
    const plaintext = await crypto.subtle.decrypt(
        { name: 'AES-GCM', iv, additionalData: encoder.encode(scope) }, key, ciphertext,
    );
    return new TextDecoder().decode(plaintext);
}

function authRequest(env, path, options) {
    return env.AUTH.fetch(new Request(authOrigin + path, {
        ...options, signal: AbortSignal.timeout(20_000), redirect: 'manual',
    }));
}

export async function verifyIdentity(env, token) {
    const response = await authRequest(env, '/api/me', { headers: { Authorization: 'Bearer ' + token, 'X-Showtime-Persist-Session': '1' } });
    if ([401, 403].includes(response.status)) {
        throw new ServiceError(401, 'Sign in to Mediaforge to continue.', 'invalid_session');
    }
    if (!response.ok) throw new ServiceError(503, 'Soundbrenner sign-in is temporarily unavailable.');
    const { id, name, email, avatarURL } = await response.json();
    if (typeof id !== 'string' || id.length === 0 || id.length > 128 || typeof name !== 'string') {
        throw new ServiceError(503, 'Soundbrenner returned an invalid account.');
    }
    return {
        id, name,
        email: typeof email === "string" && email.trim() ? email.trim() : null,
        avatarURL: typeof avatarURL === "string" && avatarURL.startsWith("https://") ? avatarURL : null,
    };
}

async function admin(env, transport, path, body) {
    if (!env.OPENAI_ADMIN_KEY) throw new ServiceError(503, 'Mediaforge team billing is not configured.');
    const response = await transport(upstreamOrigin + '/v1/organization/projects' + path, {
        method: body === undefined ? 'GET' : 'POST',
        headers: {
            Authorization: 'Bearer ' + env.OPENAI_ADMIN_KEY,
            'Content-Type': 'application/json',
        },
        body: body === undefined ? undefined : JSON.stringify(body),
        signal: AbortSignal.timeout(20_000),
        redirect: 'manual',
    });
    if (!response.ok) throw new ServiceError(503, 'Mediaforge could not configure your OpenAI project. Try again shortly.');
    return response.json();
}

async function findNamed(env, transport, root, name) {
    let after;
    do {
        const query = new URLSearchParams({ limit: '100' });
        if (after) query.set('after', after);
        const page = await admin(env, transport, root + '?' + query);
        if (!Array.isArray(page.data)) throw new ServiceError(503, 'Mediaforge could not verify OpenAI provisioning.');
        const match = page.data.find(item => item.name === name);
        if (match) return match;
        if (!page.has_more) return null;
        if (!page.last_id || page.last_id === after) throw new ServiceError(503, 'Mediaforge could not read OpenAI projects.');
        after = page.last_id;
    } while (after);
    return null;
}

async function createOrRecover(env, transport, storage, route, name, slot, options = {}) {
    const existing = await findNamed(env, transport, route, name);
    if (existing) return existing;
    const previousAttempt = await storage.get(slot);
    if (previousAttempt && Date.now() - previousAttempt < 60_000) {
        throw new ServiceError(503, 'Mediaforge is completing your account setup. Try again shortly.');
    }
    await storage.put(slot, Date.now());
    return admin(env, transport, route, { name, ...options });
}

function formatMember(member, origin) {
    const version = typeof member?.portraitVersion === 'string' && /^[a-f0-9]{16,128}$/.test(member.portraitVersion)
        ? member.portraitVersion
        : null;
    const avatarURL = version && origin
        ? `${origin}/account/portrait?v=${version}`
        : (typeof member?.avatarURL === 'string' && member.avatarURL.startsWith('https://') ? member.avatarURL : null);
    return {
        id: member.id,
        name: member.name,
        email: member.email ?? null,
        avatarURL,
    };
}

export class Account {
    constructor(storage, env, id, transport = fetch) {
        this.storage = storage;
        this.env = env;
        this.id = id;
        this.transport = transport;
    }

    async provision(name) {
        if (!this.provisioning) {
            this.provisioning = this.ensureBilling(name).finally(() => { this.provisioning = undefined; });
        }
        return this.provisioning;
    }

    async ensureBilling(name) {
        const { storage, env, transport, id } = this;
        if (!env.OPENAI_ADMIN_KEY) throw new ServiceError(503, 'Mediaforge team billing is not configured.');
        await secretKey(env);
        const billing = await storage.get('billing');
        if (billing?.key && (billing.expiresAt ?? Infinity) > Date.now() + 60_000) return billing;

        let projectId = billing?.projectId;
        if (!projectId) {
            let projectName = await storage.get('project-name');
            if (!projectName) {
                const label = name.replace(/[\x00-\x1f\x7f]/g, ' ').trim().slice(0, 50);
                projectName = `Mediaforge ${label} [${id.slice(0, 16)}]`;
                await storage.put('project-name', projectName);
            }
            const project = await createOrRecover(env, transport, storage, '', projectName, 'project-attempt');
            if (typeof project.id !== 'string' || !project.id) throw new ServiceError(503, 'Could not verify the OpenAI project.');
            projectId = project.id;
            await storage.put('billing', { projectId });
        }

        const route = '/' + encodeURIComponent(projectId);
        const limit = await admin(env, transport, route + '/spend_limit', spendLimit);
        if (limit.threshold_amount !== monthlyLimit || limit.currency !== 'USD'
            || limit.interval !== 'month' || limit.enforcement !== 'hard') {
            throw new ServiceError(503, 'Mediaforge could not verify the $10 monthly spending limit.');
        }
        const accountsRoute = route + '/service_accounts';
        const account = await createOrRecover(
            env, transport, storage, accountsRoute, 'Mediaforge proxy', 'service-account-attempt',
            { expires_in_seconds: 7_776_000 },
        );
        if (typeof account.id !== 'string' || !account.id) throw new ServiceError(503, 'Could not verify the OpenAI service account.');
        const key = account.api_key ?? await admin(env, transport, accountsRoute + '/' + encodeURIComponent(account.id) + '/api_keys', {
            name: 'Mediaforge proxy',
            expires_in_seconds: 7_776_000,
        });
        if (typeof key.value !== 'string' || !key.value) throw new ServiceError(503, 'Could not issue the OpenAI service key.');
        const state = {
            projectId,
            key: await seal(env, id + ':billing', key.value),
            expiresAt: key.expires_at == null ? null : key.expires_at * 1000,
        };
        await storage.put('billing', state);
        return state;
    }

    async createSession(identity, identityToken, origin = null) {
        const secret = bytesToHex(crypto.getRandomValues(new Uint8Array(32)));
        const tokenHash = await hash(secret);
        const expiresAt = noSessionExpiry;
        await this.storage.put('session:' + tokenHash, {
            identity,
            issuedAt: Date.now(),
            identityToken: identityToken === null ? null : await seal(this.env, this.id + ':session:' + tokenHash, identityToken),
            expiresAt,
        });
        return { token: `mf.${this.id}.${secret}`, ...this.sessionStatus(formatMember(identity, origin), expiresAt) };
    }

    async session(secret, origin = null) {
        const tokenHash = await hash(secret);
        const key = 'session:' + tokenHash;
        const session = await this.storage.get(key);
        if (!session || session.expiresAt <= Date.now()) {
            if (session) await this.storage.delete(key);
            throw new ServiceError(401, 'Sign in to Mediaforge to continue.', 'invalid_session');
        }
        const cutoffs = await this.env.BACKSTAGE_ACCESS.offboardingCutoffs([session.identity.id]);
        if (cutoffs[session.identity.id] !== undefined && (session.issuedAt ?? 0) <= cutoffs[session.identity.id]) {
            throw new ServiceError(401, 'Your Soundbrenner employee access was revoked.', 'employee_inactive');
        }
        let identity;
        if (session.identityToken === null) {
            const response = await this.env.GOOGLE_SIGN_IN.mediaforgeIdentity(session.identity.id, session.identity.email);
            if ([401, 403].includes(response.status)) throw new ServiceError(401, 'Your Soundbrenner access is no longer active.');
            if (!response.ok) throw new ServiceError(503, 'Soundbrenner sign-in is temporarily unavailable.');
            identity = await response.json();
        } else {
            const upstreamToken = await unseal(this.env, this.id + ':session:' + tokenHash, session.identityToken);
            identity = await verifyIdentity(this.env, upstreamToken);
        }
        if (identity.id !== session.identity.id) throw new ServiceError(401, 'Soundbrenner account verification failed.');
        if (!identity.portraitVersion && this.env.ACCOUNT_PROFILES?.profile) {
            const profile = await this.env.ACCOUNT_PROFILES.profile(identity.id).catch(() => null);
            if (profile) {
                if (profile.name) identity = { ...identity, name: profile.name };
                if (profile.portraitVersion) identity = { ...identity, portraitVersion: profile.portraitVersion };
                else if (profile.fallbackAvatarURL && !identity.avatarURL) identity = { ...identity, avatarURL: profile.fallbackAvatarURL };
            }
        }
        if (session.expiresAt !== noSessionExpiry) {
            await this.storage.transaction(async storage => {
                const current = await storage.get(key);
                if (!current) throw new ServiceError(401, 'Sign in to Mediaforge to continue.', 'invalid_session');
                await storage.put(key, { ...current, expiresAt: noSessionExpiry });
            });
        }
        const currentMonthUsage = await this.monthlyUsage();
        return this.sessionStatus(formatMember(identity, origin), noSessionExpiry, currentMonthUsage);
    }

    async portrait(secret, version = null) {
        const tokenHash = await hash(secret);
        const key = 'session:' + tokenHash;
        const session = await this.storage.get(key);
        if (!session || session.expiresAt <= Date.now()) {
            if (session) await this.storage.delete(key);
            throw new ServiceError(401, 'Sign in to Mediaforge to continue.', 'invalid_session');
        }
        const cutoffs = await this.env.BACKSTAGE_ACCESS.offboardingCutoffs([session.identity.id]);
        if (cutoffs[session.identity.id] !== undefined && (session.issuedAt ?? 0) <= cutoffs[session.identity.id]) {
            throw new ServiceError(401, 'Your Soundbrenner employee access was revoked.', 'employee_inactive');
        }
        const bytes = await this.env.ACCOUNT_PROFILES?.portrait?.(session.identity.id, version).catch(() => null);
        if (!bytes) throw new ServiceError(404, 'Portrait not found.');
        return bytes;
    }

    sessionStatus(member, expiresAt, currentMonthUsage = null) {
        return {
            member,
            expiresAt,
            monthlyLimitCents: monthlyLimit,
            teamBillingAvailable: Boolean(this.env.OPENAI_ADMIN_KEY),
            ...(currentMonthUsage ? { currentMonthUsage } : {}),
        };
    }

    static monthKey(date = new Date()) {
        return date.toISOString().slice(0, 7);
    }

    async monthlyUsage(month = Account.monthKey()) {
        const stored = await this.storage.get('usage:' + month);
        return stored ?? {
            month,
            requests: 0,
            imagesGenerated: 0,
            adReviews: 0,
            byModel: {},
            lastUsedAt: null,
        };
    }

    async recordUsage(member, event) {
        const month = Account.monthKey();
        const key = 'usage:' + month;
        const now = new Date().toISOString();
        const isReview = event.kind === 'ad_review';
        const imageDelta = isReview ? 0 : Math.max(1, Number(event.imageCount ?? 1));
        const reviewDelta = isReview ? 1 : 0;
        const model = String(event.model || 'unknown');

        let updated;
        await this.storage.transaction(async storage => {
            const current = (await storage.get(key)) ?? {
                month,
                memberId: member.id,
                name: member.name,
                email: member.email ?? null,
                requests: 0,
                imagesGenerated: 0,
                adReviews: 0,
                byModel: {},
                lastUsedAt: null,
            };
            const byModel = { ...(current.byModel ?? {}) };
            byModel[model] = (byModel[model] ?? 0) + (isReview ? 1 : imageDelta);
            updated = {
                ...current,
                memberId: member.id,
                name: member.name,
                email: member.email ?? current.email ?? null,
                requests: (current.requests ?? 0) + 1,
                imagesGenerated: (current.imagesGenerated ?? 0) + imageDelta,
                adReviews: (current.adReviews ?? 0) + reviewDelta,
                byModel,
                lastUsedAt: now,
            };
            await storage.put(key, updated);
        });
        return updated;
    }

    async recordTeamLedgerUsage(month, member, event) {
        const key = 'ledger:' + month;
        const now = new Date().toISOString();
        const isReview = event.kind === 'ad_review';
        const imageDelta = isReview ? 0 : Math.max(1, Number(event.imageCount ?? 1));
        const reviewDelta = isReview ? 1 : 0;
        const model = String(event.model || 'unknown');
        const memberKey = member.email || member.id;

        await this.storage.transaction(async storage => {
            const ledger = (await storage.get(key)) ?? { month, members: {} };
            const members = { ...(ledger.members ?? {}) };
            const current = members[memberKey] ?? {
                memberId: member.id,
                name: member.name,
                email: member.email ?? null,
                requests: 0,
                imagesGenerated: 0,
                adReviews: 0,
                byModel: {},
                lastUsedAt: null,
            };
            const byModel = { ...(current.byModel ?? {}) };
            byModel[model] = (byModel[model] ?? 0) + (isReview ? 1 : imageDelta);
            members[memberKey] = {
                ...current,
                memberId: member.id,
                name: member.name,
                email: member.email ?? current.email ?? null,
                requests: (current.requests ?? 0) + 1,
                imagesGenerated: (current.imagesGenerated ?? 0) + imageDelta,
                adReviews: (current.adReviews ?? 0) + reviewDelta,
                byModel,
                lastUsedAt: now,
            };
            await storage.put(key, { month, members });
        });
    }

    async teamLedgerReport(month = Account.monthKey()) {
        const ledger = (await this.storage.get('ledger:' + month)) ?? { month, members: {} };
        const members = Object.values(ledger.members ?? {}).sort(
            (a, b) => (b.imagesGenerated - a.imagesGenerated) || (b.requests - a.requests),
        );
        const totalRequests = members.reduce((sum, item) => sum + (item.requests ?? 0), 0);
        const totalImagesGenerated = members.reduce((sum, item) => sum + (item.imagesGenerated ?? 0), 0);
        const totalAdReviews = members.reduce((sum, item) => sum + (item.adReviews ?? 0), 0);
        return { month, totalRequests, totalImagesGenerated, totalAdReviews, members };
    }

    async logout(secret) {
        const key = 'session:' + await hash(secret);
        const session = await this.storage.get(key);
        await this.storage.delete(key);
        if (session?.identityToken) {
            const upstreamToken = await unseal(this.env, this.id + ':' + key, session.identityToken);
            const response = await authRequest(this.env, '/api/logout', {
                method: 'POST',
                headers: { Authorization: 'Bearer ' + upstreamToken },
            });
            if (!response.ok && response.status !== 401) throw new ServiceError(503, 'Could not revoke the Soundbrenner session.');
        }
    }

    async providerKey(name) {
        const billing = await this.provision(name);
        return unseal(this.env, this.id + ':billing', billing.key);
    }
}
