FROM node:24-bookworm-slim AS build
WORKDIR /source/web
COPY web/package*.json ./
RUN npm ci --no-fund --no-audit
COPY ios/ ../ios/
COPY landing/ ../landing/
COPY web/ ./
RUN npm run build

FROM nginx:alpine
COPY web/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /source/web/dist/browser/ /usr/share/nginx/html/
COPY --from=build /source/web/dist/3rdpartylicenses.txt /usr/share/nginx/html/licenses/
EXPOSE 8080
