ARG NODE_IMAGE=public.ecr.aws/docker/library/node:22-alpine@sha256:1314fb30ec37592d5845e5a160d522c0e680972aa534549940b8d73bde88481a
FROM ${NODE_IMAGE}
WORKDIR /app
COPY cronjobs/package*.json ./
RUN npm ci --omit=dev --no-audit
COPY cronjobs/db.js cronjobs/escalate.js cronjobs/daily-report.js ./
USER node
ENTRYPOINT ["node"]
CMD ["escalate.js"]
