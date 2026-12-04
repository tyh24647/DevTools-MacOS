import test from "node:test";
import assert from "node:assert/strict";
import vm from "node:vm";
import fs from "node:fs/promises";

const background = await fs.readFile(
    new URL("../SafariExtension/Resources/background.js", import.meta.url),
    "utf8"
);
const rules = await fs.readFile(
    new URL("../SafariExtension/Resources/rule-engine.js", import.meta.url),
    "utf8"
);

function harness(initiallyEnabled = false) {
    const native = [];
    const scripts = [];
    let listener;
    let snapshotError = false;
    let enabled = initiallyEnabled;
    let safariConsoleEnabled = true;
    const context = vm.createContext({
        URL,
        setTimeout,
        clearTimeout,
        console,
        Worker: class {
            constructor() {
                throw new Error("Worker unavailable");
            }
        },
        browser: {
            runtime: {
                getURL: (file) => "safari-web-extension://devtools/" + file,
                onMessage: {
                    addListener: (fn) => {
                        listener = fn;
                    }
                },
                async sendNativeMessage(app, message) {
                    native.push(message);
                    if (message.operation === "setEnabled") {
                        enabled = message.value;
                        return { ok: true };
                    }
                    if (message.operation === "setSafariConsoleEnabled") {
                        safariConsoleEnabled = message.value;
                        return { ok: true };
                    }
                    if (snapshotError) {
                        return { error: "Settings unavailable" };
                    }
                    return {
                        config: { enabled, safariConsoleEnabled, runEverywhere: true, lists: [] },
                        remoteAssetsAllowed: false
                    };
                }
            },
            tabs: {
                query: async () => [{ id: 10, url: "https://example.com/" }],
                get: async (id) => ({ id, url: "https://example.com/" }),
                onRemoved: { addListener: () => {} }
            },
            scripting: {
                async executeScript(details) {
                    scripts.push(details);
                    return [{ result: { active: false } }];
                }
            },
            webNavigation: { onHistoryStateUpdated: { addListener: () => {} } }
        }
    });
    vm.runInContext(rules, context);
    vm.runInContext(background, context);
    return {
        context,
        native,
        scripts,
        send: (...args) => listener(...args),
        breakSnapshot: () => {
            snapshotError = true;
        }
    };
}

test("page and content-script senders cannot mutate settings", async () => {
    const h = harness();
    for (const sender of [
        { url: "https://example.com/" },
        { url: "https://example.com/", frameId: 0, tab: { id: 10 } }
    ]) {
        const result = await h.send({ type: "enabled", value: true }, sender);
        assert.match(result.error, /Unsupported sender/);
    }
    assert.equal(h.native.length, 0);
});
test("top-frame synchronization is read-only", async () => {
    const h = harness();
    await h.send(
        { type: "sync", value: true, pro: true },
        { tab: { id: 10 }, frameId: 0, url: "https://example.com/" }
    );
    assert.deepEqual(
        h.native.map((item) => item.operation),
        ["snapshot"]
    );
});
test("the extension popup can toggle the native global setting", async () => {
    const h = harness();
    const result = await h.send(
        { type: "enabled", value: false },
        { url: "safari-web-extension://devtools/popup.html" }
    );
    assert.equal(result.decision.run, false);
    assert.deepEqual(
        h.native.map((item) => item.operation),
        ["setEnabled", "snapshot"]
    );
});
test("only the Safari popup can disable the console and review builds never inject media", async () => {
    const h = harness(true);
    const action = { type: "safari-console", value: false };
    const denied = await h.send(action, { tab: { id: 10 }, frameId: 0, url: "https://example.com/" });
    assert.match(denied.error, /Unsupported sender/);
    assert.equal(h.native.length, 0);

    const result = await h.send(action, { url: "safari-web-extension://devtools/popup.html" });
    assert.equal(result.config.safariConsoleEnabled, false);
    assert.equal(result.decision.run, true);
    const injected = h.scripts.flatMap(script => script.files || []);
    assert.ok(!injected.includes("media-resources.js"));
    assert.ok(!injected.includes("media-handoff.js"));
    assert.ok(!injected.some(file => file.includes("eruda.js")));
    assert.equal(h.scripts.at(-1).args[0], true);
});
test("native storage failure requests console teardown", async () => {
    const h = harness();
    h.breakSnapshot();
    const result = await h.send(
        { type: "sync" },
        { tab: { id: 10 }, frameId: 0, url: "https://example.com/" }
    );
    assert.match(result.error, /Settings unavailable/);
    assert.match(h.scripts[0].func.toString(), /stop/);
});
test("an unavailable regex worker fails closed", async () => {
    const h = harness();
    const result = await h.context.evaluateRules(
        {
            enabled: true,
            runEverywhere: true,
            lists: [
                {
                    selected: true,
                    kind: "block",
                    rules: [{ enabled: true, kind: "regex", pattern: "secret" }]
                }
            ]
        },
        "https://example.com/"
    );
    assert.equal(result.run, false);
    assert.equal(result.error, true);
});

test("Safari media status uses the sender page rather than a claimed page", async () => {
    const h = harness();
    const id = "9a236281-7921-4e1c-9699-df88c214e92d";
    await h.send({ type: "media-status", requestID: id, page: "https://other.test/" },
        { tab: { id: 10 }, frameId: 0, url: "https://example.com/" });
    assert.equal(h.native.length, 1);
    assert.equal(h.native[0].operation, "mediaStatus");
    assert.equal(h.native[0].page, "https://example.com/");
    assert.equal(h.native[0].requestID, id);
});

test("Safari media status rejects malformed IDs and non-web senders", async () => {
    const h = harness();
    for (const [id, url] of [["bad", "https://example.com/"],
        ["9a236281-7921-4e1c-9699-df88c214e92d", "file:///secret"]]) {
        const result = await h.send({ type: "media-status", requestID: id },
            { tab: { id: 10 }, frameId: 0, url });
        assert.match(result.error, /Invalid media status/);
    }
    assert.equal(h.native.length, 0);
});

test("only a top-frame web page can record console tutorial completion", async () => {
    const h = harness();
    await h.send({type:"console-tour-complete"},
        {tab:{id:10},frameId:0,url:"https://example.com/"});
    assert.equal(h.native.length,1);
    assert.equal(h.native[0].operation,"consoleTourComplete");
    for (const sender of [{url:"https://example.com/"},
        {tab:{id:10},frameId:1,url:"https://example.com/"}]) {
        await h.send({type:"console-tour-complete"},sender);
    }
    assert.equal(h.native.length,1);
});
