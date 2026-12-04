import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const runtime = fs.readFileSync(new URL('../BrowserResources/page-tools.js', import.meta.url), 'utf8');
const rules = fs.readFileSync(new URL('../BrowserResources/rule-engine.js', import.meta.url), 'utf8');
function run({url = 'https://example.com/page', website = 'https://example.com', enabled = true,
              source = 'globalThis.ran = true;', kind = 'userscript', config = {}, frame = false} = {}) {
    const styles = [], errors = [];
    const ctx = vm.createContext({URL, location: new URL(url), console: {error: text => errors.push(text)},
        document: {createElement: () => ({}), head: {append: el => styles.push(el)}}});
    ctx.window = ctx; ctx.top = frame ? {} : ctx;
    const assembled = runtime + '(' + JSON.stringify([{id:'a', enabled, source, website, kind}]) + ',' +
        JSON.stringify({enabled:true,runEverywhere:true,lists:[], ...config}) + ');';
    vm.runInContext(rules + '\n' + assembled, ctx);
    return {ctx, styles, errors};
}
test('approved enabled exact HTTPS origin runs without native or GM APIs', () => {
    const {ctx} = run({source:'globalThis.ran = true; globalThis.hasNative = typeof webkit; globalThis.hasGM = typeof GM;'});
    assert.equal(ctx.ran, true); assert.equal(ctx.hasNative, 'undefined'); assert.equal(ctx.hasGM, 'undefined');
});
test('rejects sibling, suffix spoof, scheme, port, opaque and malformed origins', () => {
    for (const url of ['https://sub.example.com/', 'https://example.com.evil.test/', 'http://example.com/',
        'https://example.com:8443/', 'data:text/html,hello']) assert.equal(run({url}).ctx.ran, undefined, url);
    assert.equal(run({website:'null'}).ctx.ran, undefined);
    assert.equal(run({website:'https://example.com:443'}).ctx.ran, true);
});
test('disabled scripts, subframes, global disable, blacklist and empty allowlist never run', () => {
    for (const options of [{enabled:false}, {frame:true}, {config:{enabled:false}},
        {config:{runEverywhere:false}}, {config:{lists:[{selected:true,kind:'block',rules:[{enabled:true,kind:'domain',pattern:'example.com'}]}]}}]) {
        assert.equal(run(options).ctx.ran, undefined);
    }
});
test('active regex rules fail closed for imported code', () => {
    assert.equal(run({config:{lists:[{selected:true,kind:'block',rules:[{enabled:true,kind:'regex',pattern:'other'}]}]}}).ctx.ran, undefined);
});
test('metadata narrows path and exclusions but never expands the approved origin', () => {
    const script = path => `// ==UserScript==\n// @match ${path}\n// @grant none\n// ==/UserScript==\nglobalThis.ran = true;`;
    assert.equal(run({source:script('https://example.com/other*')}).ctx.ran, undefined);
    assert.equal(run({source:script('https://example.com/page*')}).ctx.ran, true);
    assert.equal(run({url:'https://other.test/page',source:script('<all_urls>')}).ctx.ran, undefined);
    assert.equal(run({source:script('<all_urls>').replace('// @grant', '// @exclude *page*\n// @grant')}).ctx.ran, undefined);
});
test('remote dependency, privileged grants and unsupported timing fail closed', () => {
    for (const tag of ['@require https://evil.test/a.js','@grant GM_download','@updateURL https://evil.test/a.js','@run-at document-start']) {
        const {ctx,errors} = run({source:`// ==UserScript==\n// ${tag}\n// ==/UserScript==\nglobalThis.ran=true;`});
        assert.equal(ctx.ran, undefined); assert.equal(errors.length, 1);
    }
});
test('CSS is inserted as text and never evaluated as JavaScript', () => {
    const {ctx,styles} = run({kind:'css',source:'main { outline: 1px solid red; }'});
    assert.equal(styles[0].textContent, 'main { outline: 1px solid red; }'); assert.equal(ctx.ran, undefined);
});
test('script errors do not escape into the browser bootstrap', () => {
    assert.equal(run({source:'throw new Error("bad tool")'}).errors.length, 1);
});
