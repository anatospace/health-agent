# ---- Build stage ----
FROM node:22-slim AS builder

WORKDIR /build
COPY package*.json ./
RUN npm ci

COPY tsconfig.json ./
COPY src/ ./src/
RUN npx tsup src/health-cli.ts --format cjs --out-dir dist

# ---- Runtime stage ----
FROM node:22-slim

# System dependencies: AWS CLI installer
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates jq unzip \
    && rm -rf /var/lib/apt/lists/*

# AWS CLI v2
RUN curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip \
    && unzip -q /tmp/awscliv2.zip -d /tmp \
    && /tmp/aws/install \
    && rm -rf /tmp/awscliv2.zip /tmp/aws

# OpenClaw + the Groq provider plugin, baked in at build time rather than installed on every
# container start — a cold-start install (npm download + extract) was slow/variable enough to
# blow past the ALB health check's unhealthy threshold before the gateway even began listening.
RUN npm install -g openclaw \
    && openclaw plugins install @openclaw/groq-provider

# Install app dependencies
WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev

# Copy built code and skills
COPY --from=builder /build/dist/ ./dist/
COPY skills/ ./skills/

# Entrypoint: configure OpenClaw then start daemon
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

ENTRYPOINT ["docker-entrypoint.sh"]
