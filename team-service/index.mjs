import { DurableObject } from 'cloudflare:workers';
import { Account, ServiceError, errorResponse, hash, json } from './accounts.mjs';

const imageModels = [
    'gpt-image-2.6-sunburst', 'gpt-image-2.6-flare',
    'gpt-image-2.5-sunburst', 'gpt-image-2.5-flare', 'gpt-image-2',
    'gpt-image-2-2026-04-21', 'gpt-image-1.5', 'gpt-image-1-mini',
];
const geminiImageModels = ['gemini-nano-banana-3', 'gemini-3-pro-image'];
const visionModels = ['gpt-6-luna', 'gpt-6.2-astra', 'gpt-6.3-astra'];
const paidPaths = new Set(['/v1/images/generations', '/v1/images/edits', '/v1/chat/completions', '/v1/gemini/generate']);
const usageAdminEmails = new Set(['florian@soundbrenner.com']);
const usageLedgerName = '__usage_ledger__';

function validMonthParam(url) {
    const raw = new URL(url).searchParams.get('month');
    if (!raw) return Account.monthKey();
    if (!/^\d{4}-\d{2}$/.test(raw)) throw new ServiceError(400, 'Month must use YYYY-MM format.');
    return raw;
}

async function boundedBody(request, limit) {
    const declared = request.headers.get('Content-Length');
    if (declared && Number(declared) > limit) throw new ServiceError(413, 'This request is too large.');
    if (!request.body) throw new ServiceError(400, 'The request body is missing.');
    const reader = request.body.getReader();
    const chunks = [];
    let remaining = limit;
    while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        remaining -= value.byteLength;
        if (remaining < 0) {
            await reader.cancel();
            throw new ServiceError(413, 'This request is too large.');
        }
        chunks.push(value);
    }
    return new Blob(chunks);
}

async function readJSON(blob) {
    try {
        const data = JSON.parse(await blob.text());
        if (data && typeof data === 'object' && !Array.isArray(data)) return data;
    } catch {
        // Present a stable error instead of exposing the request.
    }
    throw new ServiceError(400, 'Expected a JSON object.');
}

function checkImageRequest(model, count) {
    if (!imageModels.includes(model)) throw new ServiceError(400, 'This image model is unavailable with team billing.');
    if (!Number.isInteger(count) || count < 1 || count > 8) throw new ServiceError(400, 'Choose between one and eight images.');
}

async function generationBody(request, path) {
    const contentType = request.headers.get('Content-Type') ?? '';
    const blob = await boundedBody(request, 24 * 1024 * 1024);
    if (path === '/v1/images/edits') {
        if (!/^multipart\/form-data;/i.test(contentType)) throw new ServiceError(415, 'Expected a multipart image request.');
        let form;
        try {
            form = await new Response(blob, { headers: { 'Content-Type': contentType } }).formData();
        } catch {
            throw new ServiceError(400, 'Could not read the reference images.');
        }
        const model = form.get('model');
        const imageCount = Number(form.get('n') ?? 1);
        checkImageRequest(model, imageCount);
        const allowed = new Set(['model', 'n', 'prompt', 'size', 'quality', 'output_format', 'output_compression', 'moderation', 'image[]']);
        if ([...form.keys()].some(field => !allowed.has(field))
            || [...allowed].some(field => field !== 'image[]' && form.getAll(field).length > 1)) {
            throw new ServiceError(400, 'The image request contains unsupported fields.');
        }
        return { body: blob, contentType, usageEvent: { kind: 'image_edit', model, imageCount } };
    }
    if (!/^application\/json\b/i.test(contentType)) throw new ServiceError(415, 'Expected a JSON request.');
    const body = await readJSON(blob);
    if (path === '/v1/gemini/generate') {
        if (!geminiImageModels.includes(body.model)) {
            throw new ServiceError(400, 'This Gemini image model is unavailable with team billing.');
        }
        if (!Array.isArray(body.contents) || body.contents.length === 0) {
            throw new ServiceError(400, 'Gemini contents are missing.');
        }
        const upstream = { contents: body.contents };
        if (body.generationConfig && typeof body.generationConfig === 'object' && !Array.isArray(body.generationConfig)) {
            upstream.generationConfig = body.generationConfig;
        }
        return {
            body: JSON.stringify(upstream),
            contentType: 'application/json',
            geminiModel: body.model,
            usageEvent: { kind: 'image_generation', model: body.model, imageCount: 1 },
        };
    }
    if (path === '/v1/images/generations') {
        const imageCount = body.n ?? 1;
        checkImageRequest(body.model, imageCount);
        const allowed = ['model', 'n', 'prompt', 'size', 'quality', 'output_format', 'output_compression', 'moderation'];
        if (Object.keys(body).some(key => !allowed.includes(key))) {
            throw new ServiceError(400, 'The image request contains unsupported fields.');
        }
        return { body: JSON.stringify(body), contentType, usageEvent: { kind: 'image_generation', model: body.model, imageCount } };
    } else {
        if (!visionModels.includes(body.model) || !Array.isArray(body.messages) || body.messages.length < 1 || body.messages.length > 2) {
            throw new ServiceError(400, 'This quality check request is unsupported.');
        }
        return {
            body: JSON.stringify({
                model: body.model,
                messages: body.messages,
                response_format: { type: 'json_object' },
                reasoning_effort: 'low',
                max_completion_tokens: 4096,
            }),
            contentType,
            usageEvent: { kind: 'ad_review', model: body.model, imageCount: 0 },
        };
    }
}

export class MediaforgeAccount extends DurableObject {
    constructor(ctx, env) {
        super(ctx, env);
        this.account = new Account(ctx.storage, env, ctx.id.toString());
    }

    async signIn(identity, identityToken, origin = null) {
        try {
            return json(await this.account.createSession(identity, identityToken, origin));
        } catch (error) {
            return errorResponse(error);
        }
    }

    async session(secret, origin = null) {
        try {
            return json(await this.account.session(secret, origin));
        } catch (error) {
            return errorResponse(error);
        }
    }

    async portrait(secret, version = null) {
        try {
            const bytes = await this.account.portrait(secret, version);
            return new Response(bytes, {
                headers: {
                    'Content-Type': 'image/jpeg',
                    'Cache-Control': 'private, max-age=86400',
                    'X-Content-Type-Options': 'nosniff',
                    'Referrer-Policy': 'no-referrer',
                },
            });
        } catch (error) {
            return errorResponse(error);
        }
    }

    async logout(secret) {
        try {
            await this.account.logout(secret);
            return json({ signedOut: true });
        } catch (error) {
            return errorResponse(error);
        }
    }

    async usage(secret, month) {
        try {
            await this.account.session(secret);
            return json(await this.account.monthlyUsage(month));
        } catch (error) {
            return errorResponse(error);
        }
    }

    async adminUsage(secret, month) {
        try {
            const session = await this.account.session(secret);
            const email = String(session.member?.email ?? '').toLowerCase();
            if (!usageAdminEmails.has(email)) {
                throw new ServiceError(403, 'Admin access is required to view team usage.');
            }
            const ledger = this.env.ACCOUNTS.getByName(usageLedgerName);
            return json(await ledger.readTeamUsage(month));
        } catch (error) {
            return errorResponse(error);
        }
    }

    async recordTeamUsage(month, member, event) {
        await this.account.recordTeamLedgerUsage(month, member, event);
    }

    async readTeamUsage(month) {
        return this.account.teamLedgerReport(month);
    }

    async openAI(request, secret) {
        try {
            return await this.#callProvider(request, secret);
        } catch (error) {
            return errorResponse(error);
        }
    }

    async #callProvider(request, secret) {
        const session = await this.account.session(secret);
        const path = new URL(request.url).pathname;
        if (request.method === 'GET' && path === '/v1/models') {
            return json({ data: [...imageModels, ...geminiImageModels].map(id => ({ id })) });
        }
        if (request.method !== 'POST' || !paidPaths.has(path)) return json({ error: { message: 'Route not found.' } }, 404);
        const { success } = await this.env.GENERATION_LIMITER.limit({ key: this.ctx.id.toString() });
        if (!success) throw new ServiceError(429, 'Too many Mediaforge requests. Try again shortly.');
        const { body, contentType, usageEvent, geminiModel } = await generationBody(request, path);

        let provider;
        if (path === '/v1/gemini/generate') {
            if (!this.env.GOOGLE_API_KEY) throw new ServiceError(503, 'Gemini team generation is not configured.');
            provider = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(geminiModel)}:generateContent`, {
                method: 'POST',
                headers: { 'x-goog-api-key': this.env.GOOGLE_API_KEY, 'Content-Type': 'application/json' },
                body,
                signal: AbortSignal.timeout(1_190_000),
                redirect: 'manual',
            });
            if ((provider.status >= 300 && provider.status < 400) || provider.status === 401 || provider.status === 403) {
                throw new ServiceError(503, 'Gemini team generation is temporarily unavailable.');
            }
        } else {
            if (!this.env.OPENAI_ADMIN_KEY) throw new ServiceError(503, 'Mediaforge team billing is not configured.');
            const key = await this.account.providerKey(session.member.name);
            provider = await fetch('https://api.openai.com' + path, {
                method: 'POST',
                headers: { Authorization: 'Bearer ' + key, 'Content-Type': contentType },
                body,
                signal: AbortSignal.timeout(1_190_000),
                redirect: 'manual',
            });
            if ((provider.status >= 300 && provider.status < 400) || provider.status === 401 || provider.status === 403) {
                throw new ServiceError(503, 'OpenAI team generation is temporarily unavailable.');
            }
        }
        if (provider.ok && usageEvent) {
            const month = Account.monthKey();
            try {
                await this.account.recordUsage(session.member, usageEvent);
                await this.env.ACCOUNTS.getByName(usageLedgerName).recordTeamUsage(month, session.member, usageEvent);
            } catch {
                // Never fail an already-completed generation if usage logging hiccups.
            }
        }
        const headers = { 'Content-Type': provider.headers.get('Content-Type') ?? 'application/json', 'Cache-Control': 'no-store' };
        return new Response(provider.body, { status: provider.status, headers });
    }
}

function bearer(request) {
    const token = /^Bearer mf\.([a-f0-9]{64})\.([a-f0-9]{64})$/.exec(request.headers.get('Authorization') ?? '');
    if (!token) throw new ServiceError(401, 'Sign in to Mediaforge.');
    return { id: token[1], secret: token[2] };
}

async function googleSignInError(response) {
    const result = await response.json();
    return errorResponse(new ServiceError(response.status, result.error));
}

export default {
    async fetch(request, env) {
        try {
            const url = new URL(request.url);
            const { pathname } = url;
            if (request.method === 'GET' && pathname === '/health') return json({ status: 'ok' });
            const isGoogleStart = pathname === '/account/google/start';
            const isGoogleFinish = pathname === '/account/google/finish';
            if (request.method === 'POST' && isGoogleStart) {
                const ip = request.headers.get('CF-Connecting-IP') ?? 'local';
                if (!(await env.LOGIN_LIMITER.limit({ key: 'ip:' + await hash(ip) })).success) {
                    throw new ServiceError(429, 'Too many sign-in attempts. Try again shortly.');
                }
            }
            if (request.method === 'POST' && isGoogleStart) {
                if (!env.ACCOUNT_STORAGE_KEY) throw new ServiceError(503, 'Mediaforge login is temporarily unavailable.');
                const response = await env.GOOGLE_SIGN_IN.start('mediaforge');
                return response.ok ? response : googleSignInError(response);
            }
            if (request.method === 'POST' && isGoogleFinish) {
                if (!env.ACCOUNT_STORAGE_KEY) throw new ServiceError(503, 'Mediaforge login is temporarily unavailable.');
                const { proof } = await readJSON(await boundedBody(request, 1024));
                const response = await env.GOOGLE_SIGN_IN.finish('mediaforge', proof);
                if (!response.ok) return googleSignInError(response);
                const result = await response.json();
                if (result.pending === true) return json({ pending: true });
                if (!result.member?.id || !result.member?.email) throw new ServiceError(503, 'Could not verify your Soundbrenner account.');
                return await env.ACCOUNTS.getByName(result.member.id).signIn(result.member, null, url.origin);
            }
            if (request.method === 'POST' && pathname === '/account/login') {
                throw new ServiceError(410, 'Update Mediaforge to sign in with your Soundbrenner Google account.');
            }

            const isSession = request.method === 'GET' && pathname === '/account/session';
            const isPortrait = request.method === 'GET' && pathname === '/account/portrait';
            const isLogout = request.method === 'POST' && pathname === '/account/logout';
            const isUsage = request.method === 'GET' && pathname === '/account/usage';
            const isAdminUsage = request.method === 'GET' && pathname === '/admin/usage';
            const isProvider = (request.method === 'GET' && pathname === '/v1/models')
                || (request.method === 'POST' && paidPaths.has(pathname));
            if (!isSession && !isPortrait && !isLogout && !isUsage && !isAdminUsage && !isProvider) {
                return json({ error: { message: 'Route not found.' } }, 404);
            }

            const { id, secret } = bearer(request);
            const account = env.ACCOUNTS.get(env.ACCOUNTS.idFromString(id));
            if (isSession) return await account.session(secret, url.origin);
            if (isPortrait) return await account.portrait(secret, url.searchParams.get('v'));
            if (isLogout) return await account.logout(secret);
            if (isUsage) return await account.usage(secret, validMonthParam(request.url));
            if (isAdminUsage) return await account.adminUsage(secret, validMonthParam(request.url));
            return await account.openAI(request, secret);
        } catch (error) {
            return errorResponse(error);
        }
    },
};
