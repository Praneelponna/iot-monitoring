# syntax=docker/dockerfile:1
# IoT pole simulator — DEMO DATA ONLY. Zero dependencies.
# Device credentials are mounted at runtime (never baked into the image).
FROM node:24-alpine
WORKDIR /sim
COPY --chown=node:node package.json index.mjs ./
COPY --chown=node:node devices ./devices
COPY --chown=node:node scenarios ./scenarios
USER node
ENTRYPOINT ["node", "index.mjs"]
CMD ["--scenario", "demo"]
