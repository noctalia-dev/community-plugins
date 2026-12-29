(() => {
  const INBOX_URL = "https://www.instagram.com/direct/inbox/";

  const ALLOWED_PREFIXES = [
    "/direct/",
    "/accounts/",
    "/challenge/",
    "/consent/",
    "/oauth/",
    "/two_factor/",
    "/api/",
    "/graphql/",
    "/static/",
    "/legal/",
    "/privacy/",
    "/terms/",
  ];

  function isAllowedPath(pathname) {
    if (!pathname) return false;
    if (pathname === "/direct") return true;
    return ALLOWED_PREFIXES.some((prefix) => pathname.startsWith(prefix));
  }

  function enforceDirectOnly() {
    try {
      const url = new URL(window.location.href);
      if (url.hostname === "instagram.com" || url.hostname === "www.instagram.com") {
        if (!isAllowedPath(url.pathname)) {
          window.location.replace(INBOX_URL);
        }
      }
    } catch (_) {
      // ignore invalid URLs
    }
  }

  // Enforce immediately on initial load
  enforceDirectOnly();

  // Enforce on SPA navigation (pushState / replaceState / popstate)
  const origPushState = history.pushState;
  history.pushState = function (...args) {
    const ret = origPushState.apply(this, args);
    enforceDirectOnly();
    return ret;
  };

  const origReplaceState = history.replaceState;
  history.replaceState = function (...args) {
    const ret = origReplaceState.apply(this, args);
    enforceDirectOnly();
    return ret;
  };

  window.addEventListener("popstate", enforceDirectOnly, true);

  // Fallback guard for client-side route transitions
  setInterval(enforceDirectOnly, 400);

  // Intercept direct clicks on links to Reels/Explore/Home
  document.addEventListener(
    "click",
    (e) => {
      const anchor = e.target && e.target.closest ? e.target.closest("a[href]") : null;
      if (!anchor) return;
      try {
        const targetUrl = new URL(anchor.href, window.location.origin);
        if (
          (targetUrl.hostname === "instagram.com" || targetUrl.hostname === "www.instagram.com") &&
          !isAllowedPath(targetUrl.pathname)
        ) {
          e.preventDefault();
          e.stopPropagation();
          if (!window.location.pathname.startsWith("/direct")) {
            window.location.replace(INBOX_URL);
          }
        }
      } catch (_) {
        // ignore
      }
    },
    true
  );
})();
