# Build context is ./apps so the shared modules in common/ are available.
FROM python:3.12-slim
WORKDIR /app
COPY common/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY common/ ./common/
COPY coolfix-triage/worker.py .
CMD ["python", "worker.py"]
