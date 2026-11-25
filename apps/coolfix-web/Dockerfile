# Build context is ./apps so the shared modules in common/ are available.
FROM node:22-alpine AS bundle
WORKDIR /otel
COPY coolfix-web/otel/package.json coolfix-web/otel/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY coolfix-web/otel/entry.js .
RUN npx esbuild entry.js --bundle --minify --format=iife --target=es2020 --outfile=otel.js

FROM python:3.12-slim
WORKDIR /app
COPY common/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY common/ ./common/
COPY coolfix-web/app.py .
COPY coolfix-web/static/ ./static/
COPY --from=bundle /otel/otel.js ./static/otel.js
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000"]
