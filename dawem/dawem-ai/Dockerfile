FROM python:3.11-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    EMBEDDER_BACKEND=gemini \
    CHUNK_STORE_BACKEND=sqlite \
    LOCAL_DB_PATH=/app/data/dawem_local.db \
    DAWEM_CORS_ORIGINS=* \
    PORT=7860

RUN useradd -m -u 1000 user
WORKDIR /app

COPY requirements-cloud.txt .
RUN pip install --no-cache-dir -r requirements-cloud.txt

COPY dawem_ai ./dawem_ai
COPY web_dist ./web_dist

RUN mkdir -p /app/data && chown -R user:user /app
USER user

EXPOSE 7860
CMD ["sh", "-c", "uvicorn dawem_ai.api.app:app --host 0.0.0.0 --port ${PORT:-7860}"]
