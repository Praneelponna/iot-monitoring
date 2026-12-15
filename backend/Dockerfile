# syntax=docker/dockerfile:1
# IoT pole monitoring API — multi-stage build, runs as the unprivileged `node` user.
#   docker build -t iot-pole-api ./backend

FROM node:24-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY tsconfig.json tsconfig.build.json ./
COPY src ./src
RUN npm run build && npm prune --omit=dev

FROM node:24-alpine AS runtime
ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=8080
WORKDIR /app
RUN apk add --no-cache tini
COPY --from=build --chown=node:node /app/node_modules ./node_modules
COPY --from=build --chown=node:node /app/dist ./dist
COPY --chown=node:node package.json ./
COPY --chown=node:node migrations ./migrations
USER node
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/health/live || exit 1
ENTRYPOINT ["/sbin/tini", "--"]
# Other entry points in the same image:
#   node dist/database/migrate.js            apply SQL migrations
#   node dist/database/seeds/seed-admin.js   create the first administrator
CMD ["node", "dist/main.js"]
