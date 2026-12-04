(() => {
    let inFlight = false;
    let lastNative = 0;
    let lastURL = "";
    let interval;
    let pendingTicket = "";
    const mediaRequests = new Map();
    const mediaPolls = new Map();
    async function readMediaStatus(requestID, page, attempt) {
        try {
            const status = await browser.runtime.sendMessage({type:"media-status",requestID});
            if (mediaPolls.get(requestID) !== attempt || page !== location.href ||
                document.visibilityState === "hidden" || status?.requestID !== requestID) return;
            document.dispatchEvent(new CustomEvent("DevToolsMediaStatus",{detail:JSON.stringify(status)}));
            if (status.finished) mediaRequests.delete(requestID);
        } catch { /* Retry after Safari suspends the bridge. */ }
        finally {
            if (mediaPolls.get(requestID) === attempt) mediaPolls.delete(requestID);
        }
    }
    function pollMedia() {
        if (document.visibilityState === "hidden") return;
        const now = Date.now();
        for (const [requestID, page] of mediaRequests) {
            if (page !== location.href) {
                mediaRequests.delete(requestID);
                mediaPolls.delete(requestID);
                continue;
            }
            const previous = mediaPolls.get(requestID);
            if (previous && now - previous.startedAt < 5000) continue;
            const attempt = {startedAt: now};
            mediaPolls.set(requestID, attempt);
            void readMediaStatus(requestID, page, attempt);
        }
    }
    document.addEventListener("DevToolsMediaTrack",event => {
        if (typeof event.detail !== "string" || !/^[0-9a-f-]{36}$/i.test(event.detail)) return;
        if (mediaRequests.size >= 10 && !mediaRequests.has(event.detail)) return;
        mediaRequests.set(event.detail,location.href); pollMedia();
    });
    document.addEventListener("DevToolsConsoleTourComplete", () => {
        browser.runtime.sendMessage({type:"console-tour-complete"}).catch(() => {});
    }, {once:true});
    document.addEventListener("DevToolsVideoDownloadTourComplete", () => {
        browser.runtime.sendMessage({type:"video-download-tour-complete"}).catch(() => {});
    }, {once:true});
    async function sync(ticket = "", force = false) {
        if (ticket) {
            pendingTicket = ticket;
        }
        if (inFlight || document.visibilityState === "hidden") {
            return;
        }
        if (!force && !pendingTicket && location.href === lastURL && Date.now() - lastNative < 10000) {
            return;
        }
        inFlight = true;
        lastURL = location.href;
        lastNative = Date.now();
        const sentTicket = pendingTicket;
        pendingTicket = "";
        try {
            const response = await browser.runtime.sendMessage({ type: "sync", ticket: sentTicket });
            if (response?.error) {
                console.warn("DevTools:", response.error);
            }
        } catch {
            // Preserve the share action if Safari temporarily suspends native messaging.
            pendingTicket ||= sentTicket;
        } finally {
            inFlight = false;
        }
    }
    function activate() {
        clearInterval(interval);
        mediaPolls.clear();
        if (document.visibilityState !== "hidden") {
            sync("", true);
            pollMedia();
            interval = setInterval(() => { sync(); pollMedia(); }, 1500);
        }
    }
    document.addEventListener("visibilitychange", activate);
    window.addEventListener("pageshow", activate);
    window.addEventListener("pagehide", () => {
        clearInterval(interval);
        mediaPolls.clear();
    });
    window.addEventListener("focus", activate);
    // A forged DOM event can only request a read. Native validates the URL-bound ticket.
    document.addEventListener("DevToolsNativeRefresh", (event) => {
        const ticket = typeof event.detail === "string" ? event.detail.slice(0, 64) : "";
        sync(ticket, true);
    });
    activate();
})();
