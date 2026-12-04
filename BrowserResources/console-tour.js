(() => {
    "use strict";
    if (globalThis.__DTConsoleTour) return;
    let active, pending;
    const completed = new Set();
    function start(engine, alreadyCompleted) {
        if (alreadyCompleted || completed.has("console") || active || pending) return;
        // Let Eruda finish its initial hide transition before showing the coach marks.
        pending = setTimeout(() => { pending = null; startNow(engine, alreadyCompleted); }, 350);
    }
    function startNow(engine, alreadyCompleted, mediaButton) {
        const media = !!mediaButton;
        const kind = media ? "video-download" : "console";
        const key = "devtools." + kind + "-tour-v1";
        if (alreadyCompleted || completed.has(kind) || active || window.top !== window || !/^https?:$/.test(location.protocol)) return;
        try { if (localStorage.getItem(key) === "done") return; } catch {}
        const target = mediaButton || engine?.get?.("entryBtn")?._$el?.get?.(0) || document.querySelector(".vc-switch");
        if (!target || !target.isConnected) return;
        const rect = target.getBoundingClientRect();
        if (rect.width < 1 || rect.height < 1 || getComputedStyle(target).visibility === "hidden") return;
        const previousFocus = document.activeElement;
        const host = document.createElement("div");
        host.setAttribute(media ? "data-devtools-video-tour" : "data-devtools-console-tour", "");
        host.setAttribute("popover", "manual");
        host.style.cssText = "all:initial;position:fixed;inset:0;margin:0;width:100%;height:100%;max-width:none;max-height:none;border:0;padding:0;background:transparent;pointer-events:none;z-index:2147483647;color-scheme:dark;font:16px/1.5 system-ui;color:#fff";
        const root = host.attachShadow({mode:"open"});
        root.innerHTML = `<style>
          :host{font:16px/1.5 system-ui;color:#fff}*{box-sizing:border-box}
          .spot{position:absolute;border:3px solid #b8c8ff;border-radius:16px;box-shadow:0 0 0 200vmax #070b16b8;pointer-events:auto;background:transparent;color:white;padding:0;cursor:pointer}
          .card{position:absolute;pointer-events:auto;width:min(360px,calc(100% - 32px));max-height:calc(100% - 32px);overflow:auto;padding:20px;background:#192338;border:1px solid #7484ae;border-radius:20px;box-shadow:0 12px 40px #0006}
          h2{font-size:21px;line-height:1.3;margin:5px 0 10px}p{margin:0 0 14px;color:#e0e7fa}.step{font-size:12px;color:#b8c8ff;font-weight:700;letter-spacing:.08em}
          .actions{display:flex;gap:10px;flex-wrap:wrap}button{font:inherit;min-height:44px;border:0;border-radius:12px;padding:10px 15px;cursor:pointer}.primary{background:#bdcaff;color:#101a34;font-weight:650}.skip{background:#2b3854;color:white}
          .arrow{position:absolute;color:#c9d4ff;font-size:38px;line-height:1;pointer-events:none}button:focus-visible{outline:3px solid white;outline-offset:3px}
        </style><button class="spot" aria-label="${media ? "Learn how downloads work" : "Open DevTools console"}"></button><span class="arrow" aria-hidden="true">↓</span><section class="card" role="dialog" aria-labelledby="title" aria-describedby="description"><div class="step">DEVTOOLS · 1 OF 2</div><h2 id="title">${media ? "Save video from Safari" : "Your console is right here"}</h2><p id="description">${media ? "This button appears when DevTools detects a video it can save. Tap the player to show or hide it, or hold and drag the button to move it." : "Tap the highlighted DevTools button to open the console on this page. You can move that button later by dragging it."}</p><div class="actions"><button class="primary">${media ? "Next" : "Open console"}</button><button class="skip">Skip tutorial</button></div></section>`;
        const spot = root.querySelector(".spot"), card = root.querySelector(".card"), arrow = root.querySelector(".arrow");
        const primary = root.querySelector(".primary"), skip = root.querySelector(".skip");
        let step = 1, frame, deadline = Date.now() + 120000;
        function close(remember = false) {
            cancelAnimationFrame(frame);
            window.removeEventListener("keydown", keyboard, true);
            window.removeEventListener("pagehide", cancel);
            host.remove(); active = null;
            if (remember) {
                completed.add(kind);
                try { localStorage.setItem(key,"done"); } catch {}
                // The native bridge also remembers completion across websites.
                globalThis.devtoolsMedia?.postMessage(JSON.stringify({type:kind + "-tour-complete"}))?.catch?.(() => {});
            }
            if (previousFocus?.isConnected && previousFocus !== document.body) previousFocus.focus({preventScroll:true});
        }
        function cancel() { close(false); }
        function keyboard(event) { if (event.key === "Escape") { event.preventDefault(); close(true); } }
        function next() {
            if (step === 2) { close(true); return; }
            // Eruda listens for touch gestures; its public API also supports keyboard activation.
            if (!media) {
                if (engine) { engine.show("console"); engine.show(); } else target.click();
            }
            step = 2;
            spot.hidden = true; arrow.hidden = true;
            root.querySelector(".step").textContent = "DEVTOOLS · 2 OF 2";
            root.querySelector("h2").textContent = media ? "Record, save, and open" : "Explore the page";
            root.querySelector("p").textContent = media ?
                "Tap the download button and choose Open to start in DevTools. For a live stream, tap Stop and finalize when you’re done. Return to this Safari tab and choose Open downloaded file when it’s ready." :
                "Use Console for logs and JavaScript, Elements to inspect the page, and Network for requests. Tap the DevTools button again to close the panel. Your page stays right where you left it.";
            primary.textContent = "Got it"; skip.hidden = true;
            primary.focus({preventScroll:true});
        }
        function position() {
            if (!target.isConnected || Date.now() > deadline) { close(false); return; }
            const viewport = window.visualViewport;
            const left = viewport?.offsetLeft || 0, top = viewport?.offsetTop || 0;
            const width = viewport?.width || innerWidth, height = viewport?.height || innerHeight;
            const r = target.getBoundingClientRect();
            if (step === 1 && (r.width < 1 || r.height < 1 || r.bottom < top || r.right < left || r.top > top+height || r.left > left+width)) { close(false); return; }
            spot.style.cssText = `left:${r.left-6}px;top:${r.top-6}px;width:${r.width+12}px;height:${r.height+12}px`;
            const cardWidth = Math.min(360,width-32);
            card.style.width = cardWidth+"px";
            card.style.maxHeight = Math.max(100,height-32)+"px";
            card.style.left = Math.max(left+16,Math.min(r.left+r.width/2-cardWidth/2,left+width-cardWidth-16))+"px";
            const above = r.top-top > card.offsetHeight+65;
            const y = step === 2 ? top+16 : above ? r.top-card.offsetHeight-50 : r.bottom+50;
            card.style.top = Math.max(top+16,Math.min(y,top+height-card.offsetHeight-16))+"px";
            if (step === 2) card.style.boxShadow = "0 0 0 200vmax #070b1680";
            arrow.textContent = above ? "↓" : "↑";
            arrow.style.left = Math.max(left+8,Math.min(r.left+r.width/2-16,left+width-40))+"px";
            arrow.style.top = (above ? r.top-44 : r.bottom+8)+"px";
            frame = requestAnimationFrame(position);
        }
        primary.onclick = next; spot.onclick = next; skip.onclick = () => close(true);
        window.addEventListener("keydown",keyboard,true); window.addEventListener("pagehide",cancel,{once:true});
        document.documentElement.append(host);
        if ("popover" in HTMLElement.prototype && typeof host.showPopover === "function") host.showPopover();
        else host.style.display = "block";
        active = {close, kind}; position(); primary.focus({preventScroll:true});
    }
    globalThis.__DTConsoleTour = {
        start,
        startMedia(target) {
            if (!pending && document.visibilityState === "visible") startNow(null, false, target);
        },
        cancelConsole() {
            clearTimeout(pending);
            pending = null;
            if (active?.kind === "console") active.close(false);
        },
        cancelMedia() {
            if (active?.kind === "video-download") active.close(false);
        },
        cancel:() => { clearTimeout(pending); pending = null; active?.close(false); }
    };
})();
