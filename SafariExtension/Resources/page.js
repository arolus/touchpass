// Runs inside the page after a click on Download Video and returns direct links to
// the videos of the post being read. The page belongs to the signed-in reader, so this
// also finds videos the site does not show to everyone. Links must belong to exactly
// this post: pages carry other people's videos too. Safari copies the function into the
// page, so it cannot use anything outside itself.

async function readMedia(site, id) {
    if (!id) return [];
    const isMedia = (url) => typeof url === "string" && /^https:\/\/[^/?#@:]+\.(fbcdn\.net|cdninstagram\.com)\//.test(url);

    // Instagram and Threads: a post with its own code; an album holds several videos.
    const ofPost = (post) => [post, ...(post.carousel_media ?? [])]
        .map((part) => part?.video_versions?.[0]?.url).filter(isMedia);

    // Facebook: the links sit somewhere below an object with the video's id. The nearest
    // numeric id above them says whose they are.
    function search(node, owner) {
        if (!node || typeof node !== "object") return [];
        if (!Array.isArray(node)) {
            if (site === "Facebook") {
                if (typeof node.id === "string" && /^\d+$/.test(node.id)) owner = node.id;
                const url = node.browser_native_hd_url ?? node.browser_native_sd_url;
                if (owner === id && isMedia(url)) return [url];
            } else if (node.code === id) {
                const found = ofPost(node);
                if (found.length) return found;
            }
        }
        for (const value of Object.values(node)) {
            const found = search(value, owner);
            if (found.length) return found;
        }
        return [];
    }

    function inDocument(doc) {
        for (const script of doc.querySelectorAll('script[type="application/json"]')) {
            const text = script.textContent;
            if (!text.includes(id) || !/video_versions|browser_native_/.test(text)) continue;
            try {
                const found = search(JSON.parse(text), null);
                if (found.length) return found;
            } catch { /* not JSON after all */ }
        }
        return [];
    }

    if (site === "Instagram") {
        // The same request the site makes. A post's number is its code in base 64.
        const digits = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
        let number = 0n;
        for (const letter of id.slice(0, 11)) number = number * 64n + BigInt(digits.indexOf(letter));
        try {
            const answer = await fetch(`/api/v1/media/${number}/info/`, {
                headers: { "X-IG-App-ID": "936619743392459" }, credentials: "include",
            });
            const post = answer.ok ? (await answer.json()).items?.[0] : null;
            if (post?.code === id) return ofPost(post);
        } catch { /* signed out: the app has its own way */ }
        return inDocument(document);
    }

    const found = inDocument(document);
    if (found.length || site !== "Facebook") return found;
    // The page was reached by clicking inside the site: its data is not in the document.
    try {
        const answer = await fetch(location.href, { credentials: "include" });
        return inDocument(new DOMParser().parseFromString(await answer.text(), "text/html"));
    } catch {
        return [];
    }
}
