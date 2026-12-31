# ASTRO ADMIN PANEL

A Node.js + SQLite admin workspace for game categories, ordinary app asset uploads/downloads, update notices, time-based license-key generation, admin/seller accounts, and audit logs.

## Run locally

1. Install Node.js 20+.
2. Copy `.env.example` to `.env` and set strong `JWT_SECRET` and `ADMIN_INITIAL_PASSWORD` values.
3. Run `npm install` then `npm start`.
4. Open `http://localhost:3000` and sign in as `admin` using `ADMIN_INITIAL_PASSWORD`.

## GitHub Actions

Push the project to a repository's `main` branch, or open Actions and run **ASTRO Admin Panel - Build and Test** manually. Download the `ASTRO-ADMIN-PANEL` artifact from the workflow run.

## Deploy

Use a Node.js host with a persistent disk mounted at `DATA_DIR`. Set `JWT_SECRET`, `ADMIN_INITIAL_PASSWORD`, and `DATA_DIR` as environment variables. Do not deploy with the development fallback secret. Keep the SQLite database and uploaded files on persistent storage.

## API client manifest

`GET /api/client/manifest/:slug` returns enabled game metadata, ordinary file metadata, and update notices. It does not deliver executable payloads or run uploaded code. Authenticated file downloads use `GET /api/assets/:id/download`.

## Scope and safety

This project is for normal documents, images, configuration assets, update announcements, and license/account administration. It intentionally does not provide kernel exploit payload injection, remote execution, or exploit activation.

## License

This admin panel is a separate implementation. The included 3106 source archive remains governed by its own upstream GPL-3.0 licensing and notices; do not remove or overwrite those notices when redistributing that source.
