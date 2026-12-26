const MAX_URL_LENGTH = 4096;

const isYouTubeURL = (raw) => {
    if (typeof raw !== "string" || raw.length === 0 || raw.length > MAX_URL_LENGTH) {
        return false;
    }
    try {
        const parsed = new URL(raw);
        if (parsed.protocol !== "https:" && parsed.protocol !== "http:") {
            return false;
        }
        const host = parsed.hostname.toLowerCase();
        return host === "youtube.com" || host.endsWith(".youtube.com") || host === "youtu.be";
    } catch (_) {
        return false;
    }
};

// Safari ignores the application identifier and always routes native messages
// to the containing app's SafariWebExtensionHandler.
browser.runtime.onMessage.addListener((message, sender) => {
    if (sender && sender.id && sender.id !== browser.runtime.id) {
        return Promise.resolve({ ok: false });
    }
    if (!message || message.type !== "openInSwifTube" || !isYouTubeURL(message.url)) {
        return Promise.resolve({ ok: false });
    }
    return new Promise((resolve) => {
        try {
            browser.runtime.sendNativeMessage("application.id", { url: message.url }, (response) => {
                if (browser.runtime.lastError) {
                    resolve({ ok: false });
                    return;
                }
                resolve(response || { ok: false });
            });
        } catch (_) {
            resolve({ ok: false });
        }
    });
});
