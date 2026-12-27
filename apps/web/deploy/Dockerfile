# The website as a container: the built page behind nginx. One Dockerfile, two images from the same commit, like
# the two iPhone apps: joeyy-web-test (try.thejoeyy.site) and joeyy-web-prod. SITE picks which and has no default,
# and vite.config.ts refuses the other environment's API. infra/deploy-web.sh builds both, from apps/web:
#   az acr build --registry <registry> --image joeyy-web-test:<tag> --build-arg SITE=test --file deploy/Dockerfile .
FROM node:22-slim AS build
ARG SITE
WORKDIR /web
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY . .
RUN mkdir site.d \
    && case "$SITE" in \
      test) npx vite build --mode api && cp deploy/test-api.conf site.d/ ;; \
      prod) VITE_API_BASE=https://api.thejoeyy.site npx vite build --mode prod ;; \
      *) echo "Build with --build-arg SITE=test or SITE=prod." >&2; exit 1 ;; \
    esac \
    && mkdir -p dist/.well-known \
    && cp "deploy/app-links.$SITE.json" dist/.well-known/apple-app-site-association

FROM nginx:1.27-alpine
COPY deploy/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /web/site.d /etc/nginx/site.d
COPY --from=build /web/dist /usr/share/nginx/html
EXPOSE 80
