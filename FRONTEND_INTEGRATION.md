# Connecting a frontend to this agent

A guide for wiring **any** frontend (this repo's own mock, or a separate app) up to the deployed
health-agent backend.

**Recommended: proxy through your own server**, so the bearer token never reaches the browser.
CORS is also confirmed working for direct browser calls (see bottom), if a server-side proxy
genuinely isn't an option for your setup — but proxying is the default recommendation below.

## Step 1: Get the token

Ask the project owner for the current `OPENCLAW_GATEWAY_TOKEN` value (or find it in
`infra/terraform.tfvars` if you have access to this repo's AWS deployment — it's gitignored, so
it won't be in version control).

## Step 2: Add a server-side proxy route

Store the token as a **plain env var, with no public/client-exposed prefix** (no `NEXT_PUBLIC_`,
no `VITE_`, etc.) — that's what keeps it out of the browser bundle entirely:

```bash
GATEWAY_URL=https://dt2lozk8ne2zy.cloudfront.net
GATEWAY_TOKEN=<ask project owner>
```

Then add a same-origin API route that attaches the token server-side. Next.js example (verified
working — this exact file exists in the `zoe` frontend prototype at
`src/app/api/chat/route.ts`):

```ts
// src/app/api/chat/route.ts
import { NextRequest } from "next/server";

const GATEWAY_URL = process.env.GATEWAY_URL ?? "https://dt2lozk8ne2zy.cloudfront.net";
const GATEWAY_TOKEN = process.env.GATEWAY_TOKEN;

export async function POST(request: NextRequest) {
  if (!GATEWAY_TOKEN) {
    return Response.json({ error: "GATEWAY_TOKEN is not configured on the server." }, { status: 500 });
  }

  const body = await request.json();

  const upstream = await fetch(`${GATEWAY_URL}/v1/chat/completions`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${GATEWAY_TOKEN}` },
    body: JSON.stringify(body)
  });

  if (body.stream) {
    return new Response(upstream.body, {
      status: upstream.status,
      headers: {
        "Content-Type": upstream.headers.get("Content-Type") ?? "text/event-stream",
        "Cache-Control": "no-cache",
        Connection: "keep-alive"
      }
    });
  }

  const data = await upstream.json();
  return Response.json(data, { status: upstream.status });
}
```

Other frameworks: same idea, whatever their server-route mechanism is (an Express/Fastify route,
a Remix/SvelteKit server action, a Vercel/Netlify serverless function, etc.) — a thin passthrough
that adds the `Authorization` header server-side.

## Step 3: Prove the *gateway itself* works, independent of your app

Before wiring up your frontend, confirm the backend responds at all — this isolates "is my proxy
broken" from "is the backend broken":

```bash
curl https://dt2lozk8ne2zy.cloudfront.net/v1/chat/completions \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer <token>" \
  -d '{
    "model": "openclaw/default",
    "messages": [{"role": "user", "content": "In one sentence, what is fibromyalgia?"}],
    "stream": false,
    "user": "curl-test-1"
  }'
```

Expect a JSON response in 5–20 seconds (the agent does real reasoning, not a mocked delay). Once
that works, test your own proxy route the same way (`curl http://localhost:3000/api/chat ...`,
no `Authorization` header needed since your route adds it) before touching any UI code.

**Gotcha if you're running the dev server yourself via a background/detached shell process**:
some setups silently break outbound network access for backgrounded-then-`disown`'d processes —
if your proxy route's `fetch` hangs for minutes and fails with `ENOTFOUND`, restart the dev
server as a normal foreground process (or through whatever your terminal/tool's actual
"run in background" feature is, not a manual `&` + `disown`) and retry.

## Step 4: The fetch call from your UI

Call your own route, not the gateway directly:

```ts
const res = await fetch("/api/chat", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({
    model: "openclaw/default",   // fixed string — addresses the OpenClaw agent, not an LLM model directly
    messages: [{ role: "user", content: question }],
    stream: false,                 // or true for SSE streaming — see below
    user: sessionId,               // stable per-conversation id (crypto.randomUUID(), persisted in localStorage)
  }),
});
const data = await res.json();
const answer = data.choices[0].message.content;
```

No token here at all — your server route already attached it. Passing a stable `user` value lets
the agent's own session/memory carry over between calls; reuse it across a conversation, generate
a new one for a genuinely new conversation.

### Streaming (optional)

Set `stream: true` and the response becomes `text/event-stream`, standard OpenAI-style chunks:

```
data: {"choices":[{"delta":{"content":"..."}}]}

data: [DONE]
```

Read it with `res.body.getReader()`, split on `\n`, parse lines starting with `data: `, stop at
`data: [DONE]`. The proxy route above already forwards the stream through unchanged. Full working
client-side example: `frontend/src/api/client.ts` in this repo.

## The approval-flow convention

When the agent can't confidently answer, it drafts a short forum question and prefixes its reply
with the literal marker `APPROVAL NEEDED:`:

```ts
const marker = "APPROVAL NEEDED:";
if (answer.includes(marker)) {
  const draft = answer.split(marker)[1]?.trim();
  // render draft text + Approve/Reject buttons
}
```

Clicking Approve/Reject just sends `"Approved."` or `"Rejected."` as the *next* chat message
(same `user` session id) — not a separate endpoint call. See `frontend/src/components/ApprovalPrompt.tsx`
for a working implementation.

## What has no real backend equivalent yet

- **Encrypted request payloads**: nothing on the backend receives or decrypts a custom
  client-side envelope. TLS already encrypts the request in transit; medical-record encryption
  (KMS + AES-256-GCM) happens server-side, at rest, only for records the agent is told to store.
- **Document upload/attachment**: no upload endpoint exists. Medical records are only stored via
  the agent being told about them in a chat message (see `skills/medical-records/SKILL.md`).
- **Session/question history**: no "list past conversations" endpoint. That's a frontend-side
  concern for now.

## If you genuinely can't proxy (static SPA, no server component)

CORS is solved on the gateway side regardless (see below), so calling
`https://dt2lozk8ne2zy.cloudfront.net/v1/chat/completions` directly from the browser with
`Authorization: Bearer <token>` does work. The tradeoff: the token ships in your JS bundle and is
readable via devtools by anyone who loads the page. Only acceptable for an internal/throwaway
prototype, never for anything a real user opens.

## CORS (already solved either way, FYI)

OpenClaw's own docs say the gateway isn't designed for direct browser access. CloudFront sits in
front of it as a reverse proxy and handles CORS itself — two small CloudFront Functions (see
`infra/main.tf`'s `cors_preflight` and `cors_add_headers` functions), one answering preflight
`OPTIONS`, one adding `Access-Control-Allow-Origin` to real responses. If you proxy (recommended
above), this is moot anyway since your calls become same-origin.
