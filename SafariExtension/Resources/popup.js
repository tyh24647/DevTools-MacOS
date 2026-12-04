const $ = (id) => document.getElementById(id);
// Switch the install destination once the public App Store product page is live.
const appStoreReleased = false;
const installDestination = appStoreReleased
    ? { url: "https://apps.apple.com/app/id6831456709", label: "Install from the App Store", store: "the App Store" }
    : { url: "https://testflight.apple.com/join/WU8mERDk", label: "Install via TestFlight", store: "TestFlight" };
$("install-devtools").href = installDestination.url;
$("install-devtools").textContent = installDestination.label;
let currentURL = "";
async function send(message) {
    $("error-card").hidden = true;
    $("error-details").open = false;
    try {
        const result = await browser.runtime.sendMessage(message);
        if (result?.error) {
            throw new Error(result.error);
        }
        if (!result) throw new Error("Safari returned no response.");
        if (result.config) {
            if ($("page-rules").hidden) $("enabled").disabled = false;
            $("page-rules").hidden = false;
            $("enabled").checked = result.config.enabled;
            $("safari-console").checked = result.config.safariConsoleEnabled !== false;
            $("video-downloader").closest("label").style.display = result.config.experimentalToolsAvailable ? "" : "none";
            $("video-downloader").checked = result.config.videoDownloaderEnabled !== false;
            $("feature-options").hidden = !result.config.enabled;
            $("console-actions").hidden = !result.config.enabled || !$("safari-console").checked;
            $("plan").textContent = result.config.pro ? "Pro" : "Free";
            const chosen = $("lists").value;
            $("lists").replaceChildren(
                ...result.config.lists.map((list) => {
                    const option = document.createElement("option");
                    option.value = list.id;
                    option.textContent = `${list.kind === "block" ? "Blacklist" : "AllowList"}: ${list.name}${list.selected ? "" : " (inactive)"}`;
                    return option;
                })
            );
            if ([...$("lists").options].some((option) => option.value === chosen)) {
                $("lists").value = chosen;
            }
            $("add").disabled = !result.config.lists.length;
        }
        currentURL = result.url || currentURL;
        $("status").hidden = false;
        $("status").textContent = [
            result.decision?.reason,
            result.decision?.run && !$("safari-console").checked && $("video-downloader").checked ? "Video downloader is active." : "",
            result.status?.hidden ? "Console hidden." : "",
            ...(result.status?.warnings || [])
        ]
            .filter(Boolean)
            .join(" ");
        $("version").textContent = result.status?.versions?.eruda
            ? `Eruda ${result.status.versions.eruda}`
            : "Safari extension";
        $("show").disabled = !result.decision?.run || !$("safari-console").checked;
        $("hide").disabled = !result.status?.active;
        return result;
    } catch (error) {
        const details = error.message || String(error);
        const connectionFailed = /browser is not defined|webPageRuntime\.sendMessage|no response|native (?:app|application|host)|app group/i.test(details);
        if ($("page-rules").hidden) $("status").hidden = true;
        $("install-devtools").hidden = !connectionFailed;
        if (connectionFailed) {
            $("error").textContent = `DevTools couldn’t connect to Safari. If the app is installed, open DevTools and try the Safari extension again. Otherwise, install DevTools through ${installDestination.store}.`;
        } else if (message.type === "add") {
            $("error").textContent = "DevTools couldn’t save this rule. Check the pattern and try again.";
        } else {
            $("error").textContent = "DevTools couldn’t update this page. Reload the Safari tab and try again.";
        }
        $("error-message").replaceChildren(...details.split(/\r\n?|\n/).map(line => {
            const row = document.createElement("div");
            const prompt = document.createElement("span");
            const output = document.createElement("code");
            prompt.className = "error-prompt";
            prompt.textContent = "safari $";
            output.textContent = line;
            row.append(prompt, output);
            return row;
        }));
        $("error-card").hidden = false;
    }
}
function updatePattern() {
    try {
        const url = new URL(currentURL);
        $("pattern").value =
            $("kind").value === "domain"
                ? url.hostname
                : $("kind").value === "wildcard"
                  ? `${url.origin}/*`
                  : url.href;
        if ($("kind").value === "regex") {
            $("pattern").value = `^${url.origin.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}/`;
        }
    } catch {
        $("pattern").value = "";
    }
}
const featureToggles = ["enabled", "safari-console", "video-downloader"];
for (const id of featureToggles) {
    const toggle = $(id);
    toggle.addEventListener("change", async () => {
        for (const key of featureToggles) $(key).disabled = true;
        try {
            if (!await send({ type: id, value: toggle.checked })) toggle.checked = !toggle.checked;
        } finally {
            for (const key of featureToggles) $(key).disabled = false;
        }
    });
}
$("show").addEventListener("click", () => send({ type: "show" }));
$("hide").addEventListener("click", () => send({ type: "hide" }));
$("kind").addEventListener("change", updatePattern);
$("add").addEventListener("click", async () => {
    const result = await send({
        type: "add",
        listID: $("lists").value,
        kind: $("kind").value,
        pattern: $("pattern").value.trim()
    });
    if (result) {
        $("status").textContent = `Rule saved. ${result.decision?.reason || ""}`;
    }
});
send({ type: "status" }).then(updatePattern);
