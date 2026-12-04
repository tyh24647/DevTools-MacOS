/* Safari adapter for the shared in-app media detector. No cookies or buffers cross apps. */
(() => {
    "use strict";
    if (globalThis.__DTMediaHandoff || window.top !== window) return;
    const requests = new Map(), storageKey = "devtools.safari-media-requests";
    let toast, messageText, openLink, lastNotice = "";
    const validID = value => typeof value === "string" && /^[0-9a-f-]{36}$/i.test(value);
    function httpURL(value) { try { const url = new URL(value); return /^https?:$/.test(url.protocol) ? url.href : null; } catch { return null; } }
    function remember() { try { sessionStorage.setItem(storageKey, JSON.stringify([...requests].slice(-10))); } catch {} }
    function track(id) { document.dispatchEvent(new CustomEvent("DevToolsMediaTrack", {detail:id})); }
    function notify(text, href = "", label = "Open in DevTools") {
        if (!toast) {
            toast = document.createElement("div");
            toast.setAttribute("popover", "manual");
            toast.dataset.devtoolsMediaToast = "";
            toast.style.cssText = `
                position: fixed;
                inset: auto 12px max(12px, env(safe-area-inset-bottom));
                margin: 0 auto;
                box-sizing: border-box;
                width: calc(100% - 24px);
                max-width: 430px;
                padding: 16px;
                border: 1px solid rgb(255 255 255 / 30%);
                border-radius: 24px;
                background: #172033;
                color: white;
                box-shadow: inset 0 1px 0 rgb(255 255 255 / 18%), 0 10px 34px rgb(0 0 0 / 40%);
                z-index: 2147483647;
                font: 15px/1.5 system-ui;
            `;
            const solidSurface = window.matchMedia("(prefers-reduced-transparency: reduce), (prefers-contrast: more)");
            if (CSS.supports("backdrop-filter", "blur(20px)")) {
                const updateMaterial = () => {
                    toast.style.background = solidSurface.matches ? "#172033" :
                        "linear-gradient(150deg, rgb(37 49 67 / 82%), rgb(15 22 35 / 90%))";
                    toast.style.backdropFilter = solidSurface.matches ? "none" : "blur(20px) saturate(155%)";
                };
                updateMaterial();
                solidSurface.addEventListener("change", updateMaterial);
            }
            messageText = document.createElement("div"); messageText.setAttribute("role","status"); messageText.setAttribute("aria-live","polite");
            openLink = document.createElement("a"); openLink.style.cssText = "display:inline-block;color:#bcd9ff;min-height:44px;padding-top:10px;font-weight:600";
            const close = document.createElement("button"); close.type = "button"; close.textContent = "Dismiss";
            close.style.cssText = "float:right;border:0;background:transparent;color:white;min-height:44px;padding:8px";
            close.onclick = () => { if (typeof toast.hidePopover === "function" && toast.matches(":popover-open")) toast.hidePopover(); else toast.hidden = true; };
            toast.append(messageText,openLink,close); document.documentElement.append(toast);
        }
        if (lastNotice !== text) { messageText.textContent = text; lastNotice = text; }
        openLink.textContent = label; openLink.hidden = !href;
        if (href) openLink.href = href; else openLink.removeAttribute("href");
        toast.hidden = false;
        if ("popover" in HTMLElement.prototype && typeof toast.showPopover === "function") { if (!toast.matches(":popover-open")) toast.showPopover(); }
    }
    function playable(raw) {
        if (httpURL(raw)) return raw;
        const candidates = (globalThis.__DTMedia?.resources() || []).filter(entry => entry.hls && httpURL(entry.url));
        return candidates.length === 1 ? candidates[0].url : null;
    }
    globalThis.devtoolsMedia = {
        canSaveVideo(video,source) { return !!playable(source) && !video.mediaKeys; },
        async postMessage(raw) {
            const request = JSON.parse(raw);
            if (request.type === "console-tour-complete") {
                document.dispatchEvent(new CustomEvent("DevToolsConsoleTourComplete"));
                return true;
            }
            if (request.type === "video-download-tour-complete") {
                document.dispatchEvent(new CustomEvent("DevToolsVideoDownloadTourComplete"));
                return true;
            }
            if (request.type === "download-button-position-get") { try { return JSON.parse(localStorage.getItem("devtools.media-button-position") || "{}"); } catch { return {}; } }
            if (request.type === "download-button-position-save") {
                if (Number.isFinite(request.x) && Number.isFinite(request.y)) try { localStorage.setItem("devtools.media-button-position",JSON.stringify({x:request.x,y:request.y})); } catch {}
                return true;
            }
            if (request.type === "media-unavailable") { notify(request.reason); return true; }
            if (request.type === "share") { if (navigator.share && httpURL(request.url)) await navigator.share({url:request.url,title:document.title}); return true; }
            if (request.type === "stop") {
                const record = [...requests].find(([,value]) => value.url === request.url && !value.finished);
                if (record) location.href = "devtools://stop-download?request=" + record[0];
                return true;
            }
            if (["unload","leave"].includes(request.type)) return true;
            if (request.type !== "save") return false;
            const resource = playable(request.url);
            if (!resource) {
                notify("Safari cannot transfer this player’s private media buffers. Open the page in DevTools to inspect or record it there.","devtools://browse?url="+encodeURIComponent(location.href),"Open page in DevTools");
                return true;
            }
            const existing = [...requests].find(([,value]) => value.url === resource && !value.finished);
            if (existing) { track(existing[0]); return true; }
            const id = crypto.randomUUID();
            requests.set(id,{url:resource,page:location.href,finished:false}); remember(); track(id);
            const query = new URLSearchParams({url:resource,page:location.href,title:document.title.slice(0,160),request:id,hls:request.hls || /\.m3u8(?:[?#]|$)/i.test(resource) || resource !== request.url ? "1" : "0"});
            notify("Opening DevTools to start your download. Return to this Safari tab to see its progress.");
            location.href = "devtools://download?" + query;
            return true;
        }
    };
    document.addEventListener("DevToolsMediaStatus", event => {
        let status; try { status = JSON.parse(event.detail); } catch { return; }
        if (!validID(status.requestID)) return;
        const record = requests.get(status.requestID);
        if (!record || record.page !== location.href || status.pending) return;
        record.finished = !!status.finished; remember();
        globalThis.__DTMedia?.status(record.url,status.state,status.progress ?? null,!status.finished,!!status.live,!!status.live && !status.finished);
        const fraction = Number.isFinite(status.progress) ? ` ${Math.round(Math.min(1,Math.max(0,status.progress))*100)}%` : "";
        const expectedOpen = "devtools://open-download?request=" + status.requestID;
        const open = typeof status.openURL === "string" && status.openURL.toUpperCase() === expectedOpen.toUpperCase() ? status.openURL : "";
        if (status.finished) {
            if (!record.notified) { record.notified = true; notify(status.error ? `${status.state}: ${status.error}` : "Download finished. Your file is ready in DevTools.",open,"Open downloaded file"); }
        } else notify((status.state || "Downloading") + fraction + ". Keep DevTools open for long recordings.");
    });
    try {
        const saved = JSON.parse(sessionStorage.getItem(storageKey) || "[]");
        for (const [id,record] of saved.slice(-10)) if (validID(id) && record.page === location.href && httpURL(record.url)) { requests.set(id,record); track(id); }
    } catch {}
    globalThis.__DTMediaHandoff = {notify};
})();
