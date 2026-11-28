ARG NODE_IMAGE=public.ecr.aws/docker/library/node:22-alpine@sha256:1314fb30ec37592d5845e5a160d522c0e680972aa534549940b8d73bde88481a
FROM ${NODE_IMAGE}
COPY shared/package*.json /app/shared/
RUN npm ci --omit=dev --no-audit --prefix /app/shared
COPY shared/ /app/shared/
ARG SVC
WORKDIR /app/services/${SVC}
COPY services/${SVC}/package*.json ./
RUN npm ci --omit=dev --no-audit
COPY services/${SVC}/ ./
USER node
EXPOSE 3000
CMD ["node", "src/index.js"]
