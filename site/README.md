# MetalDuck website

The landing page at https://metalduck-production.up.railway.app.

It is a small React app (Vite + TypeScript). The animated pieces come from
[React Bits](https://reactbits.dev); see `src/reactbits/NOTICE.md`. The demo near the top
(`src/FrameDemo.tsx`) draws a 30 fps source and the same motion with MetalDuck's
in-between frames, at the real rates.

## Run it locally

```bash
cd site
npm install
npm run dev
```

Then open http://localhost:4173.

## Deploy

The site is hosted on Railway. The `Dockerfile` builds the app and serves `dist/` with Caddy
on the port Railway provides. The service follows the `main` branch with `/site` as its root
directory, so merging to `main` publishes the site.

## Updating for a new release

The page describes the product, not a release: it names no version, and its download link always
opens the latest one. Edit it when a feature, requirement or limit changes.

The app screenshots
(`public/assets/app-*.png`) are captures of the real window, scaled to 1800 px wide. Check
the Window field before publishing one: it shows the title of an open tab.
