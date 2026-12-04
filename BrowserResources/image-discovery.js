// Evaluated on demand in the browser's isolated content world.
(() => {
    const groups = new Set();
    const aliases = new Map();
    const imageExtension = /\.(?:avif|bmp|gif|heic|heif|ico|jpe?g|jxl|png|svg|tiff?|webp)$/i;
    const resizeParameters = new Set(["w", "width", "h", "height", "dpr"]);

    function imageURL(raw, base) {
        if (!raw || raw.length > 8192) return null;
        try {
            const url = new URL(raw, base);
            if (!/^https?:$/.test(url.protocol) || url.username || url.password) return null;
            url.hash = "";
            return url;
        } catch {
            return null;
        }
    }

    function variant(url) {
        const key = new URL(url);
        let width = 0, height = 0, density = 1;
        const dimensions = key.pathname.match(/-(\d{2,5})x(\d{2,5})(?=\.[^.\/]+$)/i);
        if (dimensions) {
            width = Number(dimensions[1]);
            height = Number(dimensions[2]);
            key.pathname = key.pathname.replace(dimensions[0], "");
        }
        for (const [name, value] of url.searchParams) {
            if (!resizeParameters.has(name.toLowerCase()) || !/^\d+(?:\.\d+)?$/.test(value)) continue;
            if (/^(w|width)$/i.test(name)) width = Math.max(width, Number(value));
            if (/^(h|height)$/i.test(name)) height = Math.max(height, Number(value));
            if (/^dpr$/i.test(name)) density = Number(value);
            key.searchParams.delete(name);
        }
        return { key: key.href, width: Math.max(width, height) * density, original: key.href === url.href };
    }

    function candidate(raw, base, width = 0) {
        const url = imageURL(raw, base);
        if (!url) return null;
        const info = variant(url);
        return { url: url.href, key: info.key, width: width || info.width, original: info.original };
    }

    function srcset(value, base, naturalWidth) {
        // A URL token can contain commas. Only trailing commas and descriptor
        // separators end a candidate.
        const result = [];
        let remaining = value.replace(/^[\s,]+/, "");
        while (remaining) {
            const token = remaining.match(/^\S+/)[0];
            remaining = remaining.slice(token.length).trimStart();
            const raw = token.replace(/,+$/, "");
            let descriptor = "";
            if (token === raw) {
                const separator = remaining.indexOf(",");
                descriptor = separator < 0 ? remaining : remaining.slice(0, separator);
                remaining = separator < 0 ? "" : remaining.slice(separator + 1);
            }
            remaining = remaining.replace(/^[\s,]+/, "");
            const size = descriptor.trim().match(/^(\d+(?:\.\d+)?)(w|x)$/);
            const width = size ? Number(size[1]) * (size[2] === "x" ? Math.max(1, naturalWidth) : 1) : 0;
            const image = candidate(raw, base, width);
            if (image) result.push(image);
        }
        return result;
    }

    function add(images) {
        images = images.filter(Boolean);
        if (!images.length) return;
        const matches = new Set(images.map(image => aliases.get(image.key)).filter(Boolean));
        const group = matches.values().next().value ?? new Map();
        for (const other of matches) {
            if (other === group) continue;
            for (const image of other.values()) {
                images.push(image);
            }
            groups.delete(other);
        }
        for (const image of images) {
            const previous = group.get(image.url);
            if (!previous || image.width > previous.width) group.set(image.url, image);
            aliases.set(image.key, group);
        }
        groups.add(group);
    }

    function scan(doc, depth = 0) {
        for (const img of doc.images) {
            if (img.closest("#eruda, [data-devtools-preview]")) continue;
            const active = candidate(img.currentSrc, img.baseURI);
            const fallback = candidate(img.getAttribute("src"), img.baseURI);
            const variants = srcset(img.srcset, img.baseURI, img.naturalWidth);
            let activePicture = false;
            if (img.parentElement?.localName === "picture" && active) {
                for (const source of img.parentElement.querySelectorAll(":scope > source")) {
                    const options = srcset(source.srcset, source.baseURI, img.naturalWidth);
                    if (options.some(image => image.url === active.url)) {
                        add(options);
                        activePicture = true;
                        // Fallback sources may be a different crop.
                        break;
                    }
                }
            }
            if (!activePicture) {
                const selected = variants.some(image => image.url === active?.url) ? null :
                    candidate(img.currentSrc, img.baseURI, img.naturalWidth);
                add([selected, fallback, ...variants]);
            }
        }
        for (const element of doc.querySelectorAll("svg image")) {
            add([candidate(element.href?.baseVal, element.baseURI)]);
        }
        for (const video of doc.querySelectorAll("video[poster]")) {
            add([candidate(video.poster, video.baseURI)]);
        }
        for (const entry of doc.defaultView.performance.getEntriesByType("resource")) {
            const url = imageURL(entry.name, doc.baseURI);
            if (url && (entry.initiatorType === "img" || entry.contentType?.startsWith("image/") || imageExtension.test(url.pathname))) {
                add([candidate(url.href, doc.baseURI)]);
            }
        }
        if (depth >= 4) return;
        for (const frame of doc.querySelectorAll("iframe, frame")) {
            if (frame.contentDocument) scan(frame.contentDocument, depth + 1);
        }
    }

    scan(document);
    return [...groups].slice(0, 500).map(group => {
        const images = [...group.values()];
        const ranked = images.sort((left, right) => right.width - left.width || Number(right.original) - Number(left.original));
        const knownOriginal = ranked.find(image => image.original && !image.width &&
            ranked.some(variant => variant.key === image.key && !variant.original));
        return [...new Set([knownOriginal?.url, ...ranked.map(image => image.url)].filter(Boolean))].slice(0, 4);
    });
})()
