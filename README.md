# health-agent

A personal health agent: answers health questions using your own encrypted medical
records as context, and — when it can't answer confidently — drafts a short, anonymized
forum question and asks you to approve it before doing anything with it.

Built on the same architecture as the sibling project `job-scout` (OpenClaw running as a
long-lived AWS ECS Fargate service), adapted for a chat interface instead of a daily
scraper: a React frontend (run locally, talks to the deployed gateway) plus Telegram as a
secondary channel, instead of job-scout's Telegram-only setup.

## What it does

- **Answers health questions**, using your own stored records as context when relevant.
- **Stores medical records encrypted** — via a custom OpenClaw skill, the agent envelope-encrypts
  anything you tell it to remember (AWS KMS + AES-256-GCM) and stores it in S3 (or locally in dev).
  The KMS key's policy is scoped so **only the ECS task role can decrypt** — not even this
  account's own admin/CI role can.
- **Asks before acting**: if it can't confidently answer, it drafts a short, PII-free candidate
  forum question, shows it to you, and only "posts" it (currently a stub — it just logs the
  question, no real forum integration yet) after you explicitly approve.
- **Two channels**: the React frontend (primary) and Telegram (secondary, for quick instructions
  from your phone). Both talk to the same OpenClaw agent, so anything you tell it via either
  channel persists in its own memory regardless of which one you used.

## Known limitation

TLS is via CloudFront's free default `*.cloudfront.net` domain, not a custom domain — chosen
because no Route53 zone/ACM cert exists in this AWS account yet, and buying a domain was more
setup than warranted for this prototype phase. Real HTTPS end-to-end (browser → CloudFront), but
revisit this (custom domain + ACM, or a VPN/tunnel) before this ever holds real PHI at scale.

## Architecture

```
GitHub Actions → Docker image → ECR
                              ↓
                         ECS (Fargate)
                              ↓
                    OpenClaw agent daemon
                    ├── React frontend (local, HTTP POST + SSE to /v1/chat/completions)
                    │     via CloudFront (HTTPS) → ALB (HTTP) → ECS task
                    └── Telegram DMs (secondary channel, allowlisted by chat ID)

Encrypted medical records: agent → envelope-encrypt (KMS + AES-256-GCM) → S3
  (KMS key policy: only the ECS task role can decrypt)
```

See `infra/main.tf` for the full Terraform, `docker-entrypoint.sh` for how OpenClaw is
configured at container start, and `skills/` for the two custom OpenClaw skills
(`medical-records`, `forum-post-approval`) that give the agent its tool-calling behavior.

## Local development

```bash
cp .env.example .env   # fill in your keys — see below for what's needed

npm install
npm run build
npm test

docker-compose up --build
```

`.env` needs:
- `GROQ_API_KEY` — OpenClaw's model provider for now (a small Groq-hosted model).
- `OPENCLAW_GATEWAY_TOKEN` — bearer token required by the gateway; the frontend needs the same value.
- `MEDICAL_RECORDS_KMS_KEY_ID` — a real AWS KMS key ARN/alias. There's no local KMS emulator, so
  even local-file-mode testing needs real AWS credentials with `kms:GenerateDataKey`/`kms:Decrypt`
  on a real key — use a throwaway dev key or the one Terraform creates.
- `TELEGRAM_BOT_TOKEN` / `TELEGRAM_CHAT_ID` — optional secondary channel.

To try the frontend locally against the running container: see `frontend/README.md`.

## Deployment

CI/CD runs on every push to `main` via GitHub Actions — no manual steps needed, once set up.

For first-time setup or a manual deploy:

```bash
# Requires: Docker Desktop, AWS CLI configured, infra/terraform.tfvars with secrets
aws s3 mb s3://health-agent-tf-state --region eu-west-2   # one-time, before first `terraform init`
./scripts/deploy.sh
```

### First-time AWS setup

1. Fill in `infra/terraform.tfvars` (gitignored — secrets only).
2. `cd infra && terraform init && terraform apply`.
3. Add the required GitHub Actions secrets (the role ARN is in the `github_actions_role_arn`
   Terraform output): `AWS_ROLE_ARN`, `GROQ_API_KEY`, `GATEWAY_TOKEN`, `TELEGRAM_BOT_TOKEN`,
   `TELEGRAM_CHAT_ID`, `BILLING_ALERT_EMAIL`.
4. Update the `github_repo` Terraform variable (used in the GitHub OIDC trust policy) once the
   repo exists, e.g. `your-org/health-agent`.

## What's still unverified (implementation-time flags)

A few OpenClaw config details were confirmed against `docs.openclaw.ai` while building this
(default gateway port `18789`, `--bind auto`, `Authorization: Bearer` + `OPENCLAW_GATEWAY_TOKEN`
env var, the `/v1/chat/completions` SSE shape, `GROQ_API_KEY` + `groq/llama-3.3-70b-versatile`).
Two things weren't fully confirmed and are worth checking on first real deploy:
- The exact HTTP health-check behavior for the ALB target group (it uses a loose `200-499`
  matcher since `/` requires auth by default and will likely 401 — that's treated as healthy).
- Whether OpenClaw's `user`-field session-key derivation behaves as expected under concurrent
  use from both the React frontend and Telegram at once.

## Future direction (not built yet)

Keeping a knowledge base up to date by consuming forum threads and other medical sources —
this will need a scraping/fetch layer and a cron-scheduled skill (this build is entirely
user-invoked, nothing is scheduled). Deliberately out of scope for now.
