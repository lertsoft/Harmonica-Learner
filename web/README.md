# Harmonica landing page

Independent SvelteKit site for <https://www.getharmonica.app/>. The landing page, FAQ, Privacy Policy, and Support pages are rendered on the server at build time and exported as complete HTML. JavaScript hydrates the audio examples; page content, links, metadata, FAQ answers, and breadcrumbs do not depend on it.

## Develop and verify

```bash
cd web
npm install
npm run dev
npm run check
npm run build
npm run check:seo
npm run preview
```

`build/` contains the deployable static site, including `index.html`, `faq.html`, `privacy.html`, `support.html`, `sitemap.xml`, `robots.txt`, and a standalone `404.html`. There is no SPA fallback. Unknown URLs must return HTTP 404 instead of rewriting to the home page. The host must resolve extensionless paths (for example, `/privacy` to `privacy.html`); `static/_redirects` canonicalizes `.html` and trailing-slash variants on hosts that support this format.

## Privacy and support handoff

Intended public URLs after deployment:

- Privacy Policy: `https://www.getharmonica.app/privacy`
- Support: `https://www.getharmonica.app/support`

The owner supplied `support@getharmonica.app` as the public contact on October 15, 2026. It is shared from `src/lib/site.ts`; no private review or TestFlight contact is used. The mailbox and live URLs must work before entering them in App Store Connect. See [the content audit and publishing handoff](../Docs/PublicSupportPrivacyPages.md) for source evidence and owner confirmations, including hosting logs and support-message retention. These changes do not deploy the site or update App Store Connect.

## Configuration

Copy `.env.example` to `.env` for local settings, or set these variables in the hosting build environment:

- `PUBLIC_SITE_URL`: canonical HTTPS origin, default `https://www.getharmonica.app`.
- `PUBLIC_APP_STORE_URL`: direct `https://apps.apple.com/...` product URL. Leave empty until a real listing is available; the download section explains that the link is coming soon.
- `PUBLIC_GOOGLE_SITE_VERIFICATION`: optional Search Console URL-prefix verification token. The domain property is already verified, so this is normally unnecessary.

Rebuild after changing these variables. Never use the landing page itself as the App Store destination.
