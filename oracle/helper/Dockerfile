# Contrail helper. Multi-arch base image: builds natively on the Oracle Ampere (ARM64) VM, and on x86 too.
FROM node:22-bookworm-slim

ENV NODE_ENV=production
WORKDIR /app
COPY package.json package-lock.json ./
# sharp ships ready-made libvips builds for linux-arm64 and linux-x64; nothing is compiled here.
RUN npm ci --omit=dev && npm cache clean --force
COPY src ./src

# The node image's unprivileged user.
USER node
CMD ["node", "src/index.mjs"]
