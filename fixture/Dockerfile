FROM node:24-trixie-slim AS build
WORKDIR /build
ENV NEXT_TELEMETRY_DISABLED=1
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY next.config.mjs ./
COPY app ./app
RUN npm run build

FROM node:24-trixie-slim
WORKDIR /srv/fixture
RUN groupadd -g 1001 smoke && useradd --system -u 1001 -g nogroup \
    -d /srv/fixture -s /usr/sbin/nologin smoke
ENV NODE_ENV=production PORT=3000 HOSTNAME=0.0.0.0 NEXT_TELEMETRY_DISABLED=1
COPY --from=build --chown=smoke:smoke /build/.next/standalone ./
COPY --from=build --chown=smoke:smoke /build/.next/static ./.next/static
USER smoke
EXPOSE 3000
HEALTHCHECK --interval=3s --timeout=4s --start-period=5s --retries=8 \
    CMD ["node", "-e", "fetch('http://127.0.0.1:3000/api/health',{signal:AbortSignal.timeout(2500)}).then(r=>process.exit(r.ok?0:1),()=>process.exit(1))"]
CMD ["node", "server.js"]
