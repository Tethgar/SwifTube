(() => {
    const isYouTubeHost = (host) => {
        const value = host.toLowerCase();
        return value === "youtube.com" || value.endsWith(".youtube.com") || value === "youtu.be";
    };

    const parseURL = (value, base) => {
        try {
            return new URL(value, base);
        } catch (_) {
            return null;
        }
    };

    const isYouTubeURL = (url) => {
        if (!url || (url.protocol !== "http:" && url.protocol !== "https:")) {
            return false;
        }
        return isYouTubeHost(url.hostname);
    };

    // Only forward destinations that can become useful pages in SwifTube.
    const isSupportedYouTubeURL = (url) => {
        if (!isYouTubeURL(url)) {
            return false;
        }
        const host = url.hostname.toLowerCase();
        if (host === "youtu.be") {
            return url.pathname.length > 1;
        }
        const path = url.pathname.toLowerCase();
        return (
            path === "/watch" ||
            path.startsWith("/shorts/") ||
            path.startsWith("/live/") ||
            path.startsWith("/embed/") ||
            path.startsWith("/playlist") ||
            path.startsWith("/channel/") ||
            path.startsWith("/@") ||
            path.startsWith("/c/") ||
            path.startsWith("/user/")
        );
    };

    const sendToSwifTube = (url) => {
        try {
            const pending = browser.runtime.sendMessage({ type: "openInSwifTube", url: url.href });
            if (pending && typeof pending.catch === "function") {
                pending.catch(() => {});
            }
            return true;
        } catch (_) {
            return false;
        }
    };

    const handleLinkActivation = (event) => {
        if (event.defaultPrevented) {
            return;
        }
        if (event.type === "click" && event.button !== 0) {
            return;
        }
        if (event.type === "auxclick" && event.button !== 1) {
            return;
        }
        const target = event.target instanceof Element ? event.target : null;
        const anchor = target ? target.closest("a[href]") : null;
        if (!anchor || anchor.hasAttribute("download")) {
            return;
        }
        const url = parseURL(anchor.getAttribute("href"), document.baseURI);
        if (!url || !isSupportedYouTubeURL(url)) {
            return;
        }
        if (sendToSwifTube(url)) {
            event.preventDefault();
            event.stopPropagation();
        }
    };

    document.addEventListener("click", handleLinkActivation, true);
    document.addEventListener("auxclick", handleLinkActivation, true);

    // Direct navigations (typed URLs, bookmarks, redirects) also open the app.
    if (window.top === window.self) {
        const currentURL = parseURL(window.location.href, document.baseURI);
        if (currentURL && isSupportedYouTubeURL(currentURL)) {
            browser.runtime.sendMessage({ type: "openInSwifTube", url: currentURL.href })
                .then((response) => {
                    if (response && response.ok) {
                        window.location.replace("about:blank");
                    }
                })
                .catch(() => {});
        }
    }
})();
