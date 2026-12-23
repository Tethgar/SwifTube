// Safari ignores the application identifier and always routes native messages
// to the containing app's SafariWebExtensionHandler.
browser.runtime.onMessage.addListener((message) => {
    if (!message || message.type !== "openInSwifTube" || typeof message.url !== "string") {
        return Promise.resolve({ ok: false });
    }
    return new Promise((resolve) => {
        browser.runtime.sendNativeMessage("application.id", { url: message.url }, (response) => {
            resolve(response || { ok: false });
        });
    });
});
