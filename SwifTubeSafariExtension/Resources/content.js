(() => {
    const isYouTubeHost = (host) => {
        const value = host.toLowerCase();
        return value === "youtube.com" || value === "www.youtube.com" || value === "m.youtube.com" || value === "youtu.be";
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
        if (path === "/watch") {
            return Boolean(url.searchParams.get("v"));
        }
        if (path === "/playlist" || path.startsWith("/playlist/")) {
            return Boolean(url.searchParams.get("list"));
        }
        return (
            (path.startsWith("/shorts/") && path.length > "/shorts/".length) ||
            (path.startsWith("/live/") && path.length > "/live/".length) ||
            (path.startsWith("/embed/") && path.length > "/embed/".length) ||
            (path.startsWith("/channel/") && path.length > "/channel/".length) ||
            (path.startsWith("/@") && path.length > "/@".length) ||
            (path.startsWith("/c/") && path.length > "/c/".length) ||
            (path.startsWith("/user/") && path.length > "/user/".length)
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
        if (!event.isTrusted || event.defaultPrevented) {
            return;
        }
        if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
            return;
        }
        if (event.type === "click" && event.button !== 0) {
            return;
        }
        if (event.type === "auxclick" && event.button !== 1) {
            return;
        }
        const path = typeof event.composedPath === "function" ? event.composedPath() : [];
        let anchor = null;
        for (const node of path) {
            if (node instanceof Element && node.matches("a[href]")) {
                anchor = node;
                break;
            }
        }
        if (!anchor && event.target instanceof Element) {
            anchor = event.target.closest("a[href]");
        }
        if (!anchor || anchor.hasAttribute("download")) {
            return;
        }
        const rawHref = (anchor.getAttribute("href") || "").trim();
        if (!rawHref || rawHref.startsWith("#")) {
            return;
        }
        const url = parseURL(rawHref, document.baseURI);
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
    let lastOpenedHref = null;
    const checkCurrentLocation = () => {
        if (window.top !== window.self) {
            return;
        }
        const currentURL = parseURL(window.location.href, document.baseURI);
        if (!currentURL || !isSupportedYouTubeURL(currentURL)) {
            return;
        }
        if (lastOpenedHref === currentURL.href) {
            return;
        }
        lastOpenedHref = currentURL.href;
        const expectedHref = currentURL.href;
        browser.runtime.sendMessage({ type: "openInSwifTube", url: expectedHref })
            .then((response) => {
                if (response && response.ok && window.location.href === expectedHref) {
                    window.location.replace("about:blank");
                }
            })
            .catch(() => {});
    };

    checkCurrentLocation();
    window.addEventListener("yt-navigate-finish", checkCurrentLocation, true);
    window.addEventListener("popstate", checkCurrentLocation, true);
    window.addEventListener("pageshow", (event) => {
        if (event.persisted) {
            lastOpenedHref = null;
            checkCurrentLocation();
        }
    }, true);
})();
