/* Injected only into DevToolsPageTools, with no registered native message handlers.
   WebKit worlds share the DOM: this is a native capability boundary, not a safe
   environment for untrusted code. Only enable source you trust with the site. */
(function (rows, config) {
    "use strict";
    if (window.top !== window || location.protocol !== "https:") return;

    function sameOrigin(website) {
        try {
            if ("Origin" in globalThis) {
                return Origin.from(location.href).isSameOrigin(Origin.from(website));
            }
            const current = new URL(location.href), approved = new URL(website);
            return current.origin !== "null" && current.origin === approved.origin;
        } catch { return false; }
    }
    function glob(pattern, value) {
        return new RegExp("^" + pattern.split("*").map(part => part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join(".*") + "$").test(value);
    }
    function match(pattern, value) {
        if (pattern === "<all_urls>") return /^https?:/.test(value);
        const parts = pattern.match(/^(\*|https?):\/\/([^/]+)(\/.*)$/);
        if (!parts) throw new Error("Use HTTP(S) @match URL patterns.");
        const url = new URL(value), host = parts[2];
        return (parts[1] === "*" || url.protocol === parts[1] + ":") &&
            (host === "*" || url.hostname === host || (host.startsWith("*.") &&
                (url.hostname === host.slice(2) || url.hostname.endsWith(host.slice(1))))) &&
            glob(parts[3], url.pathname + url.search);
    }
    function metadataAllows(source) {
        const block = source.match(/\/\/\s*==UserScript==([\s\S]*?)\/\/\s*==\/UserScript==/);
        if (!block) return true; // Plain pasted JS uses only the explicit website permission.
        const data = {};
        for (const line of block[1].split("\n")) {
            const field = line.match(/^\s*\/\/\s*@([\w-]+)\s*(.*)$/);
            if (field) (data[field[1]] ||= []).push(field[2].trim());
        }
        for (const tag of ["require", "resource", "connect", "updateURL", "downloadURL", "webRequest", "sandbox", "run-in"]) {
            if (data[tag]) throw new Error("Unsupported @" + tag);
        }
        if ((data.grant || []).some(grant => grant !== "none")) throw new Error("Only @grant none is supported.");
        if ((data["run-at"] || []).some(at => at !== "document-end")) throw new Error("Only document-end is supported.");
        const href = location.href.split("#")[0];
        const include = data.match || [], legacyInclude = data.include || [];
        if (legacyInclude.some(pattern => pattern.startsWith("/"))) throw new Error("Regex @include is unsupported.");
        return ((!include.length && !legacyInclude.length) || include.some(pattern => match(pattern, href)) ||
                legacyInclude.some(pattern => glob(pattern, href))) &&
            !(data["exclude-match"] || []).some(pattern => match(pattern, href)) &&
            !(data.exclude || []).some(pattern => glob(pattern, href));
    }

    // Apply the same blacklist/allowlist rules as the console. Active regex rules
    // fail closed here; imported code never runs an unbounded regex on the UI thread.
    if ((config.lists || []).some(list => list.selected && list.rules.some(rule => rule.enabled && rule.kind === "regex"))) return;
    if (!DevToolsRules.evaluate(config, location.href).run) return;
    for (const row of rows) {
        if (!row.enabled || !sameOrigin(row.website) || row.source.length > 256 * 1024) continue;
        try {
            if (row.kind === "css") {
                const style = document.createElement("style");
                style.textContent = row.source;
                (document.head || document.documentElement).append(style);
            } else if (row.kind === "userscript" && metadataAllows(row.source)) {
                // No GM functions, unsafeWindow, module loader or native capability is supplied.
                new Function("\"use strict\";\n" + row.source)();
            }
        } catch (error) { console.error("[DevTools page tool] " + row.name + ": " + error.message); }
    }
})
