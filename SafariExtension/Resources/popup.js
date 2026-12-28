// The toolbar button's menu. The app does the downloading: messages go to Handler.swift
// in this extension, which passes them on and reports the progress back.

const api = globalThis.browser ?? globalThis.chrome;
const $ = (id) => document.getElementById(id);
let tab = null;
let timer = null;
let sent = 0;   // when Download was clicked and the app has not answered yet

const native = (message) => api.runtime.sendNativeMessage("com.arsidian.touchpass", message);

// What to show for the handler's answer. Kept apart from the page for the tests.
function view(answer, waitedMs) {
    const show = { message: "", download: Boolean(answer.site), bar: null, cancel: false, reveal: false, poll: false };
    if (answer.error) return { ...show, message: answer.error, download: false };
    if (waitedMs !== null) {
        show.download = false;
        show.poll = waitedMs < 15000;
        show.message = show.poll ? "Starting…" : "TouchPass did not answer. Is it running?";
        return show;
    }
    if (answer.state === "working") {
        show.download = Boolean(answer.site) && !answer.current;
        show.message = answer.message + (answer.waiting ? ` (${answer.waiting} more waiting)` : "");
        show.bar = answer.progress ?? "unknown";
        show.cancel = show.poll = true;
        return show;
    }
    if (answer.current && answer.state === "done") return { ...show, message: `Saved to Downloads: ${answer.message}`, reveal: true };
    if (answer.current && answer.state === "failed") return { ...show, message: answer.message };
    show.message = answer.site ? `From ${answer.site} to Downloads`
        : "Open a video or a post on YouTube, Instagram, Threads or Facebook.";
    return show;
}

async function refresh() {
    clearTimeout(timer);
    let answer;
    try {
        answer = await native({ command: "status", url: tab?.url ?? "" });
    } catch (error) {
        answer = { error: `TouchPass is not available: ${error.message}` };
    }
    // The status file is older than the click until the app picks the request up.
    if (sent && answer.date > sent) sent = 0;
    const show = view(answer, sent ? Date.now() - sent : null);
    $("message").textContent = show.message;
    $("download").disabled = !show.download;
    $("bar").hidden = show.bar === null;
    if (typeof show.bar === "number") $("bar").value = show.bar; else $("bar").removeAttribute("value");
    $("cancel").hidden = !show.cancel;
    $("reveal").hidden = !show.reveal;
    if (show.poll) timer = setTimeout(refresh, 500);
    return answer;
}

async function download() {
    $("download").disabled = true;
    $("message").textContent = "Reading the page…";
    const { site, id } = await native({ command: "status", url: tab.url });
    let media = [];
    if (site && site !== "YouTube") {
        const reading = api.scripting.executeScript({ target: { tabId: tab.id }, func: readMedia, args: [site, id ?? null] })
            .then((results) => results?.[0]?.result ?? []).catch(() => []);
        media = await Promise.race([reading, new Promise((done) => setTimeout(() => done([]), 6000))]);
    }
    sent = Date.now();
    const answer = await native({ command: "download", url: tab.url, media });
    if (answer.error) {
        sent = 0;
        $("message").textContent = answer.error;
        return;
    }
    refresh();
}

if (typeof document !== "undefined" && api) {
    $("download").addEventListener("click", download);
    $("cancel").addEventListener("click", () => native({ command: "cancel" }).then(refresh));
    $("reveal").addEventListener("click", () => native({ command: "reveal" }).then(() => window.close()));
    api.tabs.query({ active: true, currentWindow: true }).then(([current]) => {
        tab = current;
        refresh();
    });
}
