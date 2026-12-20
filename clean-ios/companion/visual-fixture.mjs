/* Only used by simulator-e2e.mjs on the authenticated loopback test listener. */
import {timingSafeEqual} from 'node:crypto';

const scope = /^\/__omh_visual\/([a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})\/(report|snapshot|interaction|release)$/;
const phase = '(?:animated|static|sampling|hidden|incorrect)';
const schema = new RegExp('^Visual parity: palette=(?:desktop|incorrect); chips=(?:desktop|missing); ' +
    'motion=(reduced|full); silver=' + phase + '; thinking=(' + phase + '); observed-thinking=(true|false); reply=' + phase + '$');

const pointKeys = ['model', 'composer', 'send'];
const flags = ['shell', 'heading', 'composerNamed', 'sendNamed', 'legacyConnect', 'legacyOpenCode',
    'providerListed', 'providerSelected', 'composerFocused', 'draftExact', 'replyExact'];
const bounded = n => Number.isInteger(n) && n >= 0 && n <= 4096;
function readLayout(raw) {
    if (!raw || raw.length > 650) return undefined;
    let value;
    try { value = JSON.parse(raw); } catch { return undefined; }
    if (!value || typeof value !== 'object' || Object.keys(value).length !== flags.length + pointKeys.length + 1 ||
        !bounded(value.width) || value.width < 1 || !flags.every(key => typeof value[key] === 'boolean')) return undefined;
    if (!pointKeys.every(key => value[key] === null || (Array.isArray(value[key]) && value[key].length === 2 &&
        value[key].every(bounded) && value[key][0] <= value.width))) return undefined;
    return value;
}

export function makeVisualFixture(token, releaseTimeoutMs = 24_000) {
    const authentication = Buffer.from('Basic ' + Buffer.from('omh:' + token).toString('base64'));
    let session, current, interaction, sequence = 0, released = false;
    let releaseWaiter;

    function handle(req, res) {
        if (!req.url?.startsWith('/__omh_visual/')) return false;
        const finish = (status, body) => {
            res.writeHead(status, {'cache-control':'no-store', 'content-type':'text/plain; charset=utf-8',
                ...(status === 401 ? {'www-authenticate':'Basic realm="OpenMind Harness", charset="UTF-8"'} : {})});
            res.end(body);
            return true;
        };
        const supplied = Buffer.from(req.headers.authorization ?? '');
        if (supplied.length !== authentication.length || !timingSafeEqual(supplied, authentication)) return finish(401);
        const url = new URL(req.url, 'https://[::1]:4443');
        const target = scope.exec(url.pathname);
        if (!target) return finish(404);
        const [, id, operation] = target;
        if (operation === 'report') {
            if (req.method !== 'GET') return finish(405);
            if (session && id !== session) return finish(409);
            const revision = Number(url.searchParams.get('seq'));
            const state = url.searchParams.get('state');
            if (!Number.isSafeInteger(revision) || revision < 1 || !state || state.length > 240 || !schema.test(state)) {
                return finish(400);
            }
            const report = url.searchParams.get('ui');
            const layout = report ? readLayout(report) : undefined;
            if (report && !layout) return finish(400);
            if (revision > sequence) {
                session = id;
                sequence = revision;
                interaction = layout;
                if (state !== current) console.log('Simulator visual:', state);
                current = state;
            }
            return finish(204);
        }
        if (operation === 'snapshot') {
            if (req.method !== 'GET') return finish(405);
            return session === id ? finish(200, current) : finish(204);
        }
        if (operation === 'interaction') {
            if (req.method !== 'GET') return finish(405);
            return session === id && interaction ? finish(200, JSON.stringify(interaction)) : finish(204);
        }
        if (req.method !== 'POST') return finish(405);
        if (session !== id || released) return finish(409);
        const thinking = schema.exec(current ?? '');
        if (!thinking || !current.includes('palette=desktop') || thinking[3] !== 'true' ||
            thinking[2] !== (thinking[1] === 'reduced' ? 'static' : 'animated')) return finish(409);
        released = true;
        releaseWaiter?.(true);
        return finish(204);
    }

    function waitForRelease() {
        if (!session || releaseWaiter) return Promise.resolve(false);
        if (released) return Promise.resolve(true);
        return new Promise(resolve => {
            const deadline = setTimeout(() => finish(false), releaseTimeoutMs);
            function finish(success) {
                clearTimeout(deadline);
                releaseWaiter = undefined;
                resolve(success);
            }
            releaseWaiter = finish;
        });
    }

    return {handle, waitForRelease};
}
