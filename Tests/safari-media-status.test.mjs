import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import vm from "node:vm";

const content = await readFile(
    new URL("../SafariExtension/Resources/content.js", import.meta.url), "utf8"
);

test("Safari resumes media status polling after an interrupted bridge request", async () => {
    const document = new EventTarget();
    const window = new EventTarget();
    document.visibilityState = "visible";
    const id = "9a236281-7921-4e1c-9699-df88c214e92d";
    const received = [];
    const replies = [];
    document.addEventListener("DevToolsMediaStatus", event => received.push(JSON.parse(event.detail)));
    vm.runInNewContext(content, {
        document, window, CustomEvent,
        location: { href: "https://example.com/video" },
        setInterval: () => 1,
        clearInterval: () => {},
        browser: {
            runtime: {
                sendMessage(message) {
                    if (message.type !== "media-status") return Promise.resolve({});
                    return new Promise(resolve => replies.push(resolve));
                }
            }
        }
    });

    document.dispatchEvent(new CustomEvent("DevToolsMediaTrack", { detail: id }));
    assert.equal(replies.length, 1);
    document.visibilityState = "hidden";
    document.dispatchEvent(new Event("visibilitychange"));
    document.visibilityState = "visible";
    window.dispatchEvent(new Event("focus"));
    assert.equal(replies.length, 2);

    const completed = { requestID: id, finished: true, error: "Transfer failed" };
    replies[1](completed);
    replies[0]({ requestID: id, finished: false, state: "Preparing download" });
    await new Promise(setImmediate);
    assert.deepEqual(received, [completed]);
    window.dispatchEvent(new Event("focus"));
    assert.equal(replies.length, 2);
});
