// Run with: node --test .github/scripts/test-blocking-page.js
// Traffic analysis → lists, pointwise exclusions and blocking (1.5.33): the page's own code over
// stand-ins for its fields. Which list an entry lands in, what is refused, what the user is told.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const page = fs.readFileSync(path.join(__dirname, '../../addon/amneziawg_page.asp'), 'utf8');
const between = (from, to) => {
    const a = page.indexOf(from), b = page.indexOf(to, a + 1);
    assert.ok(a >= 0 && b > a, `markers not found: ${from} … ${to}`);
    return page.slice(a, b);
};
// One top-level function: a single line, or everything up to the brace in column 0.
const fn = name => {
    const lines = page.slice(page.search(new RegExp(`^function ${name}\\(`, 'm'))).split('\n');
    assert.ok(lines[0].startsWith(`function ${name}(`), `function ${name} not found`);
    return lines[0].endsWith('}') ? lines[0] : lines.slice(0, lines.indexOf('}') + 1).join('\n');
};
const dictionary = between('var AWG_I18N = {', 'function T(key){').replace(/<%[\s\S]*?%>/g, 'null');
const source = [
    dictionary, ...['T', 'escHtml', 'awgCsv', 'awgUtf8Len', 'awgSettingsOverflow', 'awgSettingsSnapshot', 'geoFold', 'geoKeyJs',
        'geoPolicyIndexById', 'geoDecodeName', 'geoRef', 'geoRefId', 'awgPolicyLabel', 'geoNormUrl', 'geoNormUrlsB64',
        'awgOwnerIsPublic', 'awgCleanDomain', 'awgCleanIp'].map(fn),
    page.match(/^var AWG_CS_VALUE_MAX = .*$/m)[0], page.match(/^var AWG_CS_TOTAL_MAX = .*$/m)[0],
    between('// Small helpers over the comma lists', '// === GeoIP / GeoSite ==='),
    between('// ---- Analyzer → lists ---', '// "Copy diagnostic data"')
].join('\n');

const b64 = s => Buffer.from(s, 'utf8').toString('base64');
const un64 = s => Buffer.from(s || '', 'base64').toString('utf8').split('\n').filter(Boolean);
const POLICY = { v2fly: '', v2flyIp: '', customDomains: '', customIps: '', files: '', urls: '', antifilter: '', mode: 'vpn', excDomains: '', excIps: '', excFiles: '', excUrls: '' };

// answers: ip -> announced prefix ('' = nobody announces it), missing = no answer at all; files: url part -> text
function browser({ policies = [{ id: 1, name: 'Geo' }], settings = {}, answers = {}, files = {}, lang = 'en', yes = true, device = 'vpn_geo' } = {}) {
    const els = {}, timers = [], asked = [], confirms = [], fetched = [];
    const el = id => els[id] ??= { id, value: '', checked: false, open: false, innerHTML: '', className: '', style: {}, focus() { this.focused = true; } };
    const text = h => h.replace(/<[^>]*>/g, '').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, '&');
    const urlRows = {}; let rows = [];
    function XHR() {}
    XHR.prototype.open = function (method, url) { this.url = url; fetched.push(url); };
    XHR.prototype.send = function () {
        const hit = Object.keys(files).find(k => this.url.includes(k));
        if (hit === undefined) return this.onerror();
        this.status = files[hit] === null ? 404 : 200; this.responseText = files[hit] ?? 'not found'; this.onload();
    };
    const c = {
        custom_settings: { ...settings }, AWG_LANG: lang, geoActiveIdx: 0, geoLoadedIds: [],
        geoPolicies: policies.map(p => ({ ...POLICY, ...p })),
        awgAnalyzeSel: {}, awgOwnerCache: {}, URL,
        geoCaptureActive() {}, geoRenderActive() {}, geoSwitchTo(i) { c.geoActiveIdx = i; }, awgAnalyzeSyncSelAll() {},
        serializeGeoUrls: kind => (urlRows[kind] || []).length ? b64(urlRows[kind].join('\n')) : '',
        loadGeoUrls: (data, kind) => { urlRows[kind] = un64(data); },
        awgOwnerRipe: (url, cb) => {
            const ip = decodeURIComponent(url.split('resource=')[1]); asked.push(ip);
            timers.push(() => { if (ip in answers) cb(answers[ip] === null ? null : { data: { prefix: answers[ip] } }); });
        },
        XMLHttpRequest: XHR, setTimeout: f => { const t = { f }; timers.late = t; return t; }, clearTimeout: t => { if (t) t.f = null; },
        confirm: m => { confirms.push(m); return yes; }, atob, btoa, unescape, escape,
        document: { getElementById: el, querySelectorAll: () => rows }
    };
    vm.createContext(c);
    vm.runInContext(source, c);
    c.awgAnDevRef = device; c.awgAnDevName = 'TV'; el('awg_an_policy').value = String(c.geoPolicies[0]?.id ?? '');
    c.blkLoad();
    const b = {
        c, el, asked, confirms, fetched,
        line: () => text(el('awg_an_line').innerHTML), good: () => / ok$/.test(el('awg_an_line').className),
        p: i => c.geoPolicies[i || 0], blk: f => el('awg_blk_' + f).value, blkUrls: () => urlRows.blk || [],
        // rows of the table: [name, ip, verdict, all addresses of the name]
        rows(...list) {
            rows = list.map(([dom, ip, v, ips], n) => ({ checked: false, getAttribute: a => ({ 'data-key': 'k' + n, 'data-dom': dom || '', 'data-ip': ip || '', 'data-v': v || 'direct', 'data-ips': ips || '' })[a] }));
            c.awgAnalyzeSel = {};
        },
        tick(...which) { for (const n of which) { rows[n].checked = true; c.awgAnalyzeSel['k' + n] = c.awgAnRow(rows[n]); } c.awgAnReset(); },
        lookups() { let n = 100; while (timers.length && n--) timers.shift()(); },
        tooLate() { const f = timers.late.f; if (f) f(); },
        add: out => c.awgAnAdd(out)
    };
    return b;
}

test('addresses and names: the small helpers', () => {
    const { c } = browser(), same = (a, b) => assert.deepEqual(JSON.parse(JSON.stringify(a)), b);
    same(['91.108.4.0/22', '1.2.3.4', '1.2.3.4/0', '1.2.3.4/33', '256.1.1.1', '1.2.3', 'x', ''].map(x => !!c.cidrParse(x)), [true, true, false, false, false, false, false, false]);
    same([['1.2.3.4', '1.2.0.0/16'], ['1.2.0.0/16', '1.2.0.0/16'], ['1.2.0.0/15', '1.2.0.0/16'], ['200.1.1.1', '128.0.0.0/1'], ['1.3.0.0', '1.2.0.0/16']].map(a => c.cidrIn(...a)), [true, true, false, true, false]);
    same(c.domNearest('a.b.shop.com', ['shop.com'], ['*.b.shop.com']), { d: 'b.shop.com', side: 'b' });
    same(c.domNearest('myshop.com', ['shop.com'], []), null);
    same(['*.Site.com', '+.site.com', '.site.com', 'site.com.', '||Site.com^', '||site.com^$third-party', 'full:site.com', 'domain:site.com', '1.2.3.4/32'].map(c.csvKey), Array(8).fill('site.com').concat('1.2.3.4'));
    same(c.awgAnNetSize('5.0.0.0/8') !== '' && c.awgAnNetSize('5.5.5.0/24') === '', true);
    same(['8.8.8.8', '192.168.1.1', '100.64.0.1', '198.18.0.5', '198.51.100.1', '::1', ''].map(c.awgOwnerIsPublic), [true, false, false, false, true, false, false]);
});

test('"Direct" with an include policy: hosts and subnets become pointwise exclusions', () => {
    const b = browser({ policies: [{ id: 1, name: 'Geo', customDomains: 'youtube.com' }], answers: { '84.252.144.10': '84.252.144.0/20', '194.54.14.168': '194.54.14.0/24' } });
    b.rows(['online.sberbank.ru', '84.252.144.10', 'geo'], ['', '142.250.74.110', 'geo'], ['online.sberbank.ru', '', 'geo', '84.252.144.10,194.54.14.168']);
    b.tick(0, 1); b.add('direct');
    assert.equal(b.p().excDomains, 'online.sberbank.ru'); assert.equal(b.p().excIps, '142.250.74.110');
    assert.equal(b.p().customDomains, 'youtube.com'); assert.equal(b.p().customIps, ''); assert.ok(b.good());
    // the subnets of a name: of every address known for it, whichever row they stand in
    b.tick(0); b.c.awgAnTakeNets(); b.lookups();
    assert.deepEqual(b.asked, ['84.252.144.10', '194.54.14.168']); assert.match(b.line(), /84\.252\.144\.0\/20.*194\.54\.14\.0\/24/);
    b.add('direct'); assert.equal(b.p().excIps, '142.250.74.110,84.252.144.0/20,194.54.14.0/24');
    assert.match(b.line(), /After|after/i); assert.deepEqual(JSON.parse(JSON.stringify(b.c.awgAnTouched)), { pid: 1, ch: 'exc' });
});

test('an exclude policy: "Direct" is its lists, "Via VPN" its exclusions', () => {
    const b = browser({ policies: [{ id: 1, name: 'A' }, { id: 3, name: 'All but', mode: 'direct' }] });
    b.rows(['bank.example', '192.0.2.1', 'geo'], ['site.example', '192.0.2.2', 'direct']); b.el('awg_an_policy').value = '3';
    b.tick(0); b.add('direct'); b.tick(1); b.add('vpn');
    assert.equal(b.p(1).customDomains, 'bank.example'); assert.equal(b.p(1).excDomains, 'site.example');
    assert.equal(b.p(0).customDomains + b.p(0).excDomains, '');
});

test('the same entry never stands on both sides; what a parent covers is not repeated', () => {
    const b = browser({ policies: [{ id: 1, name: 'Geo', customDomains: '*.moved.example,parent.example', customIps: '192.0.2.7/32', excDomains: 'keep.example' }] });
    b.rows(['moved.example', '', 'geo'], ['', '192.0.2.7', 'geo'], ['x.keep.example', '', 'direct'], ['y.keep.example', '', 'geo']);
    b.tick(0, 1); b.add('direct');
    assert.equal(b.p().customDomains, 'parent.example'); assert.equal(b.p().customIps, ''); assert.equal(b.p().excDomains, 'keep.example,moved.example'); assert.equal(b.p().excIps, '192.0.2.7');
    b.tick(2); b.add('direct'); assert.equal(b.p().excDomains, 'keep.example,moved.example', 'covered by keep.example, and its row agrees');
    b.tick(3); b.add('direct'); assert.equal(b.p().excDomains, 'keep.example,moved.example,y.keep.example', 'it goes through the VPN all the same: a downloaded list names it');
    // an exclusion is taken back, and a parent on the lists covers the name: a change, not "it is there already"
    const back = browser({ policies: [{ id: 1, name: 'Geo', customDomains: 'parent.example', excDomains: 'www.parent.example' }] });
    back.rows(['www.parent.example', '', 'geo']); back.tick(0); back.add('vpn');
    assert.equal(back.p().excDomains, ''); assert.equal(back.p().customDomains, 'parent.example'); assert.match(back.line(), /moved/); assert.equal(back.c.awgAnTouched.ch, 'inc');
});

test('an address inside an excluded subnet: said, because the exclusion wins', () => {
    const b = browser({ policies: [{ id: 1, name: 'Geo', excIps: '5.5.0.0/16' }] });
    b.rows(['', '5.5.5.5', 'direct'], ['site.example', '5.5.5.6', 'direct', '192.0.2.1,5.5.5.6'], ['free.example', '192.0.2.2', 'direct', '192.0.2.2']);
    b.tick(0); b.add('vpn');
    assert.equal(b.p().customIps, '5.5.5.5'); assert.match(b.line(), /5\.5\.5\.5: .*5\.5\.0\.0\/16/); assert.ok(!b.good());
    // the same for a name whose address lies in there; as an exclusion of its own it needs no warning
    b.tick(1); b.add('vpn'); assert.equal(b.p().customDomains, 'site.example'); assert.match(b.line(), /site\.example: .*5\.5\.0\.0\/16/); assert.ok(!b.good());
    b.tick(2); b.add('vpn'); assert.ok(b.good(), b.line()); b.tick(1); b.add('direct'); assert.equal(b.p().excDomains, 'site.example'); assert.ok(b.good(), b.line());
    // the other way round there is nothing to warn of: an exclusion inside a subnet on the lists wins
    const e = browser({ policies: [{ id: 1, name: 'Geo', customIps: '5.5.0.0/16' }] }); e.rows(['', '5.5.5.5', 'geo']); e.tick(0); e.add('direct');
    assert.equal(e.p().excIps, '5.5.5.5'); assert.equal(e.p().customIps, '5.5.0.0/16'); assert.ok(e.good(), e.line());
});

test('an exclusion in the own files of the policy wins as well: said, with the place where it stands', () => {
    const files = 'names,' + b64('# not other.example\r\nS2.example, *.s3.example\r\n') + ';nets,' + b64('5.5.6.0/24\n') + ';broken,%%%';
    const rows = [['s2.example', '192.0.2.14', 'direct'], ['s3.example', '192.0.2.15', 'direct'], ['', '5.5.6.102', 'direct'], ['cdn.s4.example', '5.5.6.17', 'direct', '192.0.2.9,5.5.6.17'],
        ['other.example', '192.0.2.3', 'direct'], ['www.s2.example', '192.0.2.4', 'direct']];
    const said = [/s2\.example: .* s2\.example \(Custom files\)/, /s3\.example: .* s3\.example \(Custom files\)/, /5\.5\.6\.102: .* 5\.5\.6\.0\/24 \(Custom files\)/, /cdn\.s4\.example: .* 5\.5\.6\.0\/24 \(Custom files\)/];
    for (const mode of ['vpn', 'direct']) for (let n = 0; n < rows.length; n++) {
        const b = browser({ policies: [{ id: 1, name: 'Geo', mode, excFiles: files }] }); b.rows(...rows);
        b.tick(n); b.add(mode); assert.match(b.line(), said[n] || /added/); assert.equal(b.good(), !said[n], b.line());      // onto the lists
        assert.equal(b.p().customDomains + b.p().customIps, rows[n][0] || rows[n][1]); assert.equal(b.p().excFiles, files);
        b.tick(n); b.add(mode === 'vpn' ? 'direct' : 'vpn'); assert.ok(b.good(), b.line());                                  // an exclusion: they agree
    }
});

test('a device no geo policy rules: nothing goes where it would soon mean the opposite', () => {
    const phone = browser({ policies: [{ id: 1, name: 'Geo' }, { id: 2, name: 'All but', mode: 'direct' }], device: 'vpn_all' });
    phone.rows(['bank.example', '', 'vpn']); phone.tick(0); phone.c.awgAnHint(); phone.add('direct');
    assert.equal(phone.p(0).excDomains, ''); assert.ok(!phone.good()); assert.equal(phone.line(), phone.el('awg_an_hint').textContent); assert.match(phone.line(), /exclude/);
    assert.equal(Object.keys(phone.c.awgAnalyzeSel).length, 1, 'the ticks stay');
    phone.el('awg_an_policy').value = '2'; phone.add('direct'); assert.equal(phone.p(1).customDomains, 'bank.example'); assert.ok(phone.good());
    const tv = browser({ policies: [{ id: 1, name: 'All but', mode: 'direct' }, { id: 2, name: 'Geo' }], device: 'direct' });
    tv.rows(['site.example', '', 'direct']); tv.tick(0); tv.c.awgAnHint(); tv.add('vpn'); assert.equal(tv.p(0).excDomains, ''); assert.match(tv.line(), /include/);
    tv.el('awg_an_policy').value = '2'; tv.add('vpn'); assert.equal(tv.p(1).customDomains, 'site.example');
});

test('blocking: asked first, for the whole home, never a private address; no → nothing changes', () => {
    const b = browser({ settings: { awg_blk_allow: 'ads.example' } });
    b.rows(['ads.example', '5.5.5.5', 'direct'], ['', '5.5.5.6', 'direct'], ['', '192.168.1.5', 'direct']);
    b.tick(0, 1, 2); b.add('block');
    assert.match(b.confirms[0], /ads\.example\n5\.5\.5\.6\n/); assert.doesNotMatch(b.confirms[0], /192\.168/);
    assert.equal(b.blk('domains'), 'ads.example'); assert.equal(b.blk('ips'), '5.5.5.6'); assert.equal(b.blk('allow'), '', 'the exact "never block" gives way');
    b.tick(2); b.add('block'); assert.equal(b.confirms.length, 1); assert.equal(b.blk('ips'), '5.5.5.6'); assert.ok(!b.good());
    const n = browser({ yes: false }); n.rows(['ads.example', '', 'direct']); n.tick(0); n.add('block');
    assert.equal(n.blk('domains'), ''); assert.equal(Object.keys(n.c.awgAnalyzeSel).length, 1, 'the ticks stay');
});

test('blocking while it is paused says so', () => {
    const b = browser({ settings: { awg_blk_off: '1' } });
    b.rows(['ads.example', '', 'direct']); b.tick(0); b.add('block');
    assert.equal(b.blk('domains'), 'ads.example'); assert.ok(!b.good()); assert.match(b.line(), /paused/i);
});

test('unblocking: an own entry goes, a list or a parent gets an exception', () => {
    const b = browser({ settings: { awg_blk_domains: 'ads.example,parent.example', awg_blk_ips: '5.5.5.0/24', awg_blk_v2fly: '' } });
    b.rows(['ads.example', '', 'block'], ['x.parent.example', '', 'block'], ['byaddr.example', '5.5.5.5', 'block', '5.5.5.5'], ['open.example', '192.0.2.3', 'direct']);
    b.tick(0, 1, 2); assert.equal(b.el('awg_an_block').value, 'Unblock'); b.add('block');
    assert.equal(b.confirms.length, 0); assert.equal(b.blk('domains'), 'parent.example'); assert.equal(b.blk('ips'), '5.5.5.0/24'); assert.equal(b.blk('allow'), 'x.parent.example,5.5.5.5');
    b.tick(0, 3); assert.equal(b.el('awg_an_block').value, 'Block', 'not everything is blocked');
    // from a downloaded list: only the exception can open it
    const l = browser({ settings: { awg_blk_v2fly: 'category-ads-all' } });
    l.rows(['mc.example', '', 'block']); l.tick(0); l.add('block'); assert.equal(l.blk('allow'), 'mc.example');
});

test('unblocking rows of connections: it is the address that is blocked, with or without a name', () => {
    const b = browser({ settings: { awg_blk_v2fly_ip: 'facebook', awg_blk_ips: '5.5.5.9' } });
    b.rows(['', '5.5.5.5', 'block'], ['chat.example', '5.5.5.6', 'block'], ['', '5.5.5.9', 'block']);
    b.tick(0, 1); b.add('block'); assert.equal(b.blk('allow'), '5.5.5.6,5.5.5.5'); assert.ok(b.good(), b.line()); assert.equal(b.blk('ips'), '5.5.5.9');
    b.tick(2); b.add('block'); assert.equal(b.blk('ips'), ''); assert.equal(b.blk('allow'), '5.5.5.6,5.5.5.5,5.5.5.9', 'a GeoIP list may hold it as well');
    const own = browser({ settings: { awg_blk_ips: '5.5.5.9' } }); own.rows(['', '5.5.5.9', 'block']); own.tick(0); own.add('block');
    assert.equal(own.blk('ips') + own.blk('allow'), '', 'only an own entry: it goes, and nothing else is needed');
    // the same by a name that leads there; a subnet around it, or a GeoIP list, still needs the exception
    const named = (set, want) => { const n = browser({ settings: set }); n.rows(['chat.example', '5.5.5.9', 'block', '5.5.5.9']); n.tick(0); n.add('block'); assert.equal(n.blk('ips') + ' | ' + n.blk('allow'), want); assert.ok(n.good(), n.line()); };
    named({ awg_blk_ips: '5.5.5.9,6.6.6.6' }, '6.6.6.6 | '); named({ awg_blk_ips: '5.5.5.9,5.5.5.0/24' }, '5.5.5.0/24 | 5.5.5.9'); named({ awg_blk_ips: '5.5.5.9', awg_blk_v2fly_ip: 'facebook' }, ' | 5.5.5.9');
    // a whole subnet: own entries inside it would stay blocked
    const net = browser({ settings: { awg_blk_ips: '5.5.5.0/24,5.5.5.9' }, answers: { '5.5.5.9': '5.5.5.0/24' } });
    net.rows(['', '5.5.5.9', 'block']); net.tick(0); net.c.awgAnTakeNets(); net.lookups(); net.add('block'); assert.equal(net.blk('ips') + ' | ' + net.blk('allow'), '5.5.5.9 | 5.5.5.0/24');
    // every address of a name: the site picks one of them at random
    const all = browser({ settings: { awg_blk_v2fly_ip: 'facebook' } }); all.rows(['chat.example', '5.5.5.6', 'block', '5.5.5.6,5.5.5.7']); all.tick(0); all.add('block');
    assert.equal(all.blk('allow'), '5.5.5.6,5.5.5.7');
});

test('whoever sends a blocked site somewhere wants it open', () => {
    const b = browser({ settings: { awg_blk_v2fly: 'category-ads-all' } });
    b.rows(['mc.example', '', 'block']); b.tick(0); b.add('direct');
    assert.equal(b.p().excDomains, 'mc.example'); assert.equal(b.blk('allow'), 'mc.example');
});

test('no room in the settings: nothing changes, neither in the policy nor in the block lists', () => {
    const big = Array.from({ length: 180 }, (_, i) => `name${1000 + i}.example`).join(',');       // 2879 bytes
    const b = browser({ policies: [{ id: 1, name: 'Geo', excDomains: big, customDomains: 'x.example' }], settings: { awg_blk_domains: 'x.example' } });
    b.rows(['x.example', '', 'block'], ['a-rather-long-name.example', '', 'geo']); b.tick(0, 1); b.add('direct');
    assert.equal(b.p().excDomains, big); assert.equal(b.p().customDomains, 'x.example'); assert.equal(b.blk('domains'), 'x.example'); assert.equal(b.blk('allow'), '');
    assert.ok(!b.good()); assert.match(b.line(), /2900/); assert.equal(Object.keys(b.c.awgAnalyzeSel).length, 2, 'the ticks stay');
});

test('subnets: a guess where there is no answer, nested ones once, unannounced ones left out', () => {
    const b = browser({ answers: { '5.5.5.5': '5.5.0.0/16', '5.5.6.6': '5.5.6.0/24', '5.5.7.7': '5.5.7.0/24', '9.9.9.9': '', '8.8.8.8': null } });
    b.rows(['', '5.5.6.6', 'direct'], ['', '5.5.5.5', 'direct'], ['', '5.5.7.7', 'direct'], ['', '9.9.9.9', 'direct'], ['', '8.8.8.8', 'direct'], ['', '7.7.7.7', 'direct'], ['', '10.0.0.1', 'direct']);
    b.tick(0, 1, 2, 3, 4, 5, 6); b.c.awgAnTakeNets(); const waiting = b.line();
    b.add('direct'); assert.equal(b.p().excIps, '', 'a button pressed while the lookup runs adds nothing'); assert.equal(b.line(), waiting);
    b.lookups(); b.tooLate();                      // 7.7.7.7 never gets an answer
    assert.deepEqual([...b.c.awgAnPick.nets].map(n => n.c + (n.guess ? ' ?' : '')), ['5.5.0.0/16', '8.8.8.0/24 ?', '7.7.7.0/24 ?']); assert.equal(b.c.awgAnPick.skip, 2);
    // an answer of a shape nobody expected is none
    const odd = browser({ answers: { '5.5.5.5': ['5.5.0.0/16'], '6.6.6.6': '6.0.0.0/7' } }); odd.rows(['', '5.5.5.5', 'direct'], ['', '6.6.6.6', 'direct']); odd.tick(0, 1); odd.c.awgAnTakeNets(); odd.lookups();
    assert.deepEqual([...odd.c.awgAnPick.nets].map(n => n.c + (n.guess ? ' ?' : '')), ['5.5.5.0/24 ?', '6.6.6.0/24 ?']);
    // the answer to a lookup the user has left behind
    const g = browser({ answers: { '5.5.5.5': '5.5.0.0/16' } }); g.rows(['', '5.5.5.5', 'direct']); g.tick(0);
    g.c.awgAnTakeNets(); g.c.awgAnReset(); g.lookups(); assert.deepEqual(g.asked, ['5.5.5.5']); assert.equal(g.c.awgAnPick, null);
});

test('all networks of an owner: a few as text, many as a link the router can fetch', () => {
    const net = n => Array.from({ length: n }, (_, i) => `23.${i}.0.0/16`).join('\n') + '\n';
    const few = browser({ files: { '/as/13238/': net(14) } });
    few.c.awgAnTakeAs(13238); few.add('direct'); assert.equal(few.p().excIps.split(',').length, 14);
    const many = browser({ files: { 'cdn.jsdelivr.net': null, 'raw.githubusercontent.com': net(400) } });
    many.c.awgAnTakeAs(16509); assert.equal(many.fetched.length, 2, 'the second source after the first one failed');
    many.add('direct'); assert.deepEqual(un64(many.p().excUrls), ['https://raw.githubusercontent.com/ipverse/as-ip-blocks/master/as/16509/ipv4-aggregated.txt']);
    // the link behaves like any entry: it moves over from the opposite list, and is opened again
    const link = un64(many.p().excUrls);
    many.c.awgAnTakeAs(16509); many.add('vpn'); assert.equal(many.p().excUrls, ''); assert.deepEqual(un64(many.p().urls), link); assert.match(many.line(), /moved/);
    many.c.awgAnTakeAs(16509); many.add('block'); assert.deepEqual(many.blkUrls(), link); assert.deepEqual(un64(many.p().urls), link);
    many.c.awgAnTakeAs(16509); many.add('direct'); assert.deepEqual(many.blkUrls(), []); assert.deepEqual(un64(many.p().excUrls), link); assert.match(many.line(), /No longer blocked/);
    many.rows(['', '23.1.0.1', 'block']); many.tick(0); many.c.awgAnTakeAs(16509); many.add('block'); assert.ok(!many.good(), 'the link is not on the block lists'); assert.deepEqual(many.blkUrls(), []);
    many.tick(0); many.c.awgAnTakeAs(16509); many.add('direct'); assert.deepEqual(un64(many.p().excUrls), link); assert.ok(!many.good(), 'in the policy, but blocked all the same'); assert.match(many.line(), /single subnets/);
    many.c.blkPut({ d: [], i: [], a: [], u: link.slice() }); many.tick(0); many.c.awgAnTakeAs(16509); many.add('block'); assert.deepEqual(many.blkUrls(), [], 'and off them again');
    const none = browser(); none.c.awgAnTakeAs(1); assert.equal(none.c.awgAnPick, null); assert.ok(!none.good());
});

test('an owner is no tick: what is ticked stays; the note about "Apply" goes only with a save that carried all of it', () => {
    const b = browser({ answers: { '5.5.5.5': '5.5.0.0/16' } }), c = b.c, note = b.el('awg_an_unsaved');
    b.rows(['a.example', '192.0.2.1', 'direct'], ['', '5.5.5.5', 'direct']); b.tick(0); c.awgOwnerCache['5.5.5.5'] = { t: 'ok', v: 'Net', asn: 5 };
    c.awgOwnerClick('5.5.5.5'); b.lookups(); b.add('vpn'); assert.equal(b.p().customIps, '5.5.0.0/16'); assert.equal(Object.keys(c.awgAnalyzeSel).length, 1);
    const before = c.awgAnAdds; note.style.display = ''; b.add('vpn'); assert.equal(b.p().customDomains, 'a.example'); assert.equal(Object.keys(c.awgAnalyzeSel).length, 0);
    c.awgAnSaved(before); assert.equal(note.style.display, ''); c.awgAnSaved(c.awgAnAdds); assert.equal(note.style.display, 'none');
});

test('without a policy to add to: said, nothing lost', () => {
    const b = browser({ policies: [{ id: 1, name: 'Geo' }] });
    b.el('awg_an_policy').value = ''; b.rows(['a.example', '', 'direct']); b.tick(0); b.add('direct');
    assert.ok(!b.good()); assert.ok(b.el('awg_an_policy').focused); assert.equal(Object.keys(b.c.awgAnalyzeSel).length, 1);
});

test('the section ⇄ the settings: what is empty is deleted, the rest survives', () => {
    const settings = { awg_blk_v2fly: 'category-ads-all', awg_blk_domains: 'a.example', awg_blk_ips: '5.5.5.0/24', awg_blk_allow: 'b.example,5.5.5.7', awg_blk_urls: b64('https://lists.example/a.txt') };
    const b = browser({ settings }), o = { awg_dns: '1.1.1.1', awg_blk_off: '1', awg_blk_v2fly_ip: 'cn' };
    b.c.blkFold(o); assert.deepEqual({ ...o }, { awg_dns: '1.1.1.1', ...settings });
    b.el('awg_blk_domains').value = ' \n'; b.el('awg_blk_off').checked = true; b.c.blkFold(o);
    assert.equal('awg_blk_domains' in o, false); assert.equal(o.awg_blk_off, '1');
});

test('what people type for a site is understood, what cannot be blocked is named', () => {
    const b = browser({ settings: { awg_blk_domains: 'x.example' } }), o = {}, note = b.el('awg_blk_note');
    b.el('awg_blk_domains').value = 'https://сайт.рф/page, *.пример.рф\nvk.com/feed ads.example:443 1.2.3.0/24 ||f.example^ *.g.example +.h.example tiktok';
    b.el('awg_blk_allow').value = 'http://ok.сайт.рф/'; b.el('awg_blk_ips').value = '5.5.5.5:443, https://5.5.6.6/x 5.5.7.0/24 5.5.8.1-5.5.8.9 2001:db8::1'; b.c.blkFold(o);
    assert.equal(o.awg_blk_ips, '5.5.5.5,5.5.6.6,5.5.7.0/24,5.5.8.1-5.5.8.9,2001:db8::1');
    assert.equal(o.awg_blk_domains, 'xn--80aswg.xn--p1ai,xn--e1afmkfd.xn--p1ai,vk.com,ads.example,1.2.3.0/24,||f.example^,*.g.example,+.h.example,tiktok'); assert.equal(o.awg_blk_allow, 'ok.xn--80aswg.xn--p1ai');
    b.el('awg_blk_domains').value = 'a.example,\nb.example'; b.c.blkFold(o); assert.equal(b.blk('domains'), 'a.example,\nb.example', 'a field with nothing to change keeps its line breaks');
    const say = d => { b.c.custom_settings.awg_blk_domains = d; b.c.blkRenderStats({ running: true, blk: { dom: 1, ip: 0, left: 0, cap: 5000, miss: 0, err: '' } }); return note.style.display === 'none' ? '' : note.innerHTML; };
    assert.equal(say('a.example,*.b.example,||c.example^,full:d.example,1.2.3.0/24,5.5.8.1-5.5.8.9'), ''); assert.match(say('a.example,tiktok,::1'), /tiktok, ::1/);
});

test('what the router says about blocking, next to the title', () => {
    const b = browser({ settings: { awg_blk_domains: 'a.example' } }), cnt = b.el('awg_blk_cnt'), note = b.el('awg_blk_note');
    const say = s => { b.c.blkRenderStats(s); return cnt.textContent; };
    assert.match(say({ running: true, blk: { dom: 4211, ip: 12, left: 0, cap: 5000, miss: 0, err: '' } }), /4211.*12/); assert.equal(note.style.display, 'none');
    assert.match(say({ running: true, blk: { dom: 5000, ip: 0, left: 700, cap: 5000, miss: 2, err: 'domip' }, agh: true }), /⚠/); assert.equal(note.innerHTML.split('<br>').length, 5);
    // a list that is on its way is no mistake; the button is called what it is called at that moment
    say({ running: true, blk: { dom: 0, ip: 0, left: 0, cap: 5000, miss: 1, load: true, err: '' } }); assert.match(note.innerHTML, /still downloading/i);
    say({ running: true, geo_busy: true, blk: { dom: 0, ip: 0, left: 0, cap: 5000, miss: 1, load: false, err: '' } }); assert.match(note.innerHTML, /still downloading/i);
    say({ running: true, geo_downloaded: false, blk: { dom: 0, ip: 0, left: 0, cap: 5000, miss: 1, load: false, err: '' } }); assert.match(note.innerHTML, /not downloaded.*Download lists/i);
    say({ running: true, geo_downloaded: true, blk: { dom: 0, ip: 0, left: 0, cap: 5000, miss: 1, load: false, err: '' } }); assert.match(note.innerHTML, /not downloaded.*Update now/i);
    assert.ok(say({ running: false, blk: {} })); assert.equal(note.style.display, 'none');
    b.c.custom_settings.awg_blk_off = '1'; assert.match(say({ running: true, blk: {} }), /paused/i);
    b.c.custom_settings = {}; assert.equal(say({ running: true, blk: {} }), '');
});

test('analysis: the last word of the capture before does not end the one just started', () => {
    const els = {}, el = id => els[id] ??= { id, style: {}, value: '', innerHTML: '', textContent: '' };
    let now = 1e6;
    const c = { AWG_LANG: 'en', awgAnalyzeIp: '192.168.1.20', awgAnalyzeSel: {}, awgAnalyzeActive: false, awgAnalyzeTimer: null, Date: { now: () => now },
        document: { getElementById: el }, clearInterval() {}, awgPolicyLabel: p => p, awgOwnerCell: () => '', awgAnalyzeSyncSelAll() {}, awgOwnerResolveVisible() {} };
    vm.createContext(c);
    vm.runInContext([dictionary, page.match(/^var awgAnalyzeOld = .*$/m)[0], ...['T', 'escHtml', 'awgVerdictInfo', 'awgAnalyzeShowEmpty', 'awgAnalyzeSetToggle', 'awgAnalyzeRender'].map(fn)].join('\n'), c);
    const says = (active, started, ...names) => c.awgAnalyzeRender({ device: '192.168.1.20', policy: 'vpn_geo', active, started, entries: names.map(name => ({ name, proto: 'dns', verdict: 'nodns' })) });
    const start = () => { c.awgAnalyzeActive = true; c.awgAnalyzeWait = now; el('awg_analyze_rows').innerHTML = ''; };      // what onSubmit does
    const on = () => c.awgAnalyzeActive, rows = () => el('awg_analyze_rows').innerHTML;
    start(); says(true, 100, 'one.com'); assert.ok(on() && /one\.com/.test(rows()) && /No DNS answer/.test(rows()));
    says(false, 100, 'one.com'); assert.ok(!on(), 'it ends when its own time is up');
    start(); now += 700; says(false, 100, 'one.com'); assert.ok(on() && rows() === '', 'the old file: neither its end nor its rows');
    now += 1500; says(true, 100, 'one.com'); assert.ok(on() && rows() === '', 'a Stop the router has not come to yet');
    now += 1500; says(false, 0); assert.ok(on(), 'the start itself clears the old one first');
    now += 1500; says(true, 200, 'two.com'); assert.ok(on() && /two\.com/.test(rows()));
    now += 1500; says(false, 200, 'two.com'); assert.ok(!on());
    start(); now += 31000; says(false, 200, 'two.com'); assert.ok(!on(), 'the router never came to it: no waiting for ever');
    start(); c.awgAnalyzeRender({ active: false, device: '', policy: '', started: 0, entries: [], error: 'bad_ip' }); assert.ok(!on(), 'refused');
});

test('both languages have the same texts, with the same places for values, and every text in use exists', () => {
    const c = { }; vm.createContext(c); vm.runInContext(dictionary, c);
    const { en, ru } = c.AWG_I18N, holes = s => (s.match(/\{\d+\}/g) || []).sort().join();
    assert.deepEqual(Object.keys(en).filter(k => !(k in ru)), []); assert.deepEqual(Object.keys(ru).filter(k => !(k in en)), []);
    assert.deepEqual(Object.keys(en).filter(k => [...new Set(holes(en[k]).split(','))].join() !== [...new Set(holes(ru[k]).split(','))].join()), []);
    const used = new Set([...page.matchAll(/\bT\('([A-Z][A-Z0-9_]+)'/g), ...page.matchAll(/data-i18n(?:-[a-z]+)?="([A-Z][A-Z0-9_]+)"/g)].map(m => m[1]));
    assert.ok(used.size > 200); assert.deepEqual([...used].filter(k => !(k in en) && !k.endsWith('_')), []);
});

test('no stray ASP opener: httpd would execute it, or hang on it', () => {
    const known = /^<% (?:nvram_get\("[a-z_]+"\)|get_custom_settings\(\)); %>/;
    const tags = [...page.matchAll(/<%[\s\S]{0,40}/g)].map(m => m[0]);
    assert.ok(tags.length > 0); assert.deepEqual(tags.filter(t => !known.test(t)), []); assert.equal(page.includes('<' + '#'), false);
});
