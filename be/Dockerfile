ARG NODE_IMAGE=node:24.23-alpine

## deps
FROM ${NODE_IMAGE} AS deps
WORKDIR /app
RUN corepack enable
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml ./
RUN pnpm install --prod --frozen-lockfile

## runner
FROM ${NODE_IMAGE} AS runner
RUN apk add --no-cache dumb-init \
    && rm -rf /usr/local/lib/node_modules \
              /usr/local/bin/npm \
              /usr/local/bin/npx \
              /usr/local/bin/corepack \
              /usr/local/bin/yarn \
              /usr/local/bin/yarnpkg \
              /opt/yarn-* \
    && addgroup -g 1001 -S nodejs && adduser -S nodejs -u 1001 -G nodejs 
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY package.json app.js instrument.js ./
COPY config ./config
COPY controllers ./controllers
COPY middleware ./middleware
COPY models ./models
COPY routes ./routes
COPY services ./services
COPY utils ./utils
COPY docs/swagger.json ./docs/swagger.json
USER nodejs
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD ["node", "-e", "fetch('http://127.0.0.1:8080/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
ENTRYPOINT ["dumb-init", "--"]
CMD ["node", "app.js"]