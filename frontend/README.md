# health-agent frontend (local-only mock)

A minimal chat UI, run locally, that talks directly to the deployed OpenClaw gateway's
OpenAI-compatible HTTP API (`POST /v1/chat/completions`, confirmed against
docs.openclaw.ai/gateway/openai-http-api). This is **not** deployed anywhere — it's a
local dev tool for testing the health agent, pointed at whichever gateway you're running
(local `docker-compose` instance, or the real AWS deployment via its CloudFront domain).

## Run it

```bash
cp .env.example .env   # fill in VITE_GATEWAY_URL and VITE_GATEWAY_TOKEN
npm install
npm run dev
```

`VITE_GATEWAY_URL` should be either:
- `http://localhost:18789` for a local `docker-compose up` gateway, or
- the `cloudfront_domain_name` Terraform output (`https://<id>.cloudfront.net`) for the deployed one.

`VITE_GATEWAY_TOKEN` must match the `gateway_token`/`OPENCLAW_GATEWAY_TOKEN` value configured
on whichever gateway you're pointing at.

This is a single-user personal tool — the token is read from a local `.env` file and sent as a
plain `Authorization: Bearer` header, which is fine for this use case but is not a production
auth flow.
