FROM python:3.12-slim-bookworm
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 MEDIA_ROOT=/media
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --create-home music \
    && mkdir -p /media && chown 10001:10001 /media
WORKDIR /app
COPY backend/requirements.txt backend/constraints.txt ./
RUN pip install --no-cache-dir -c constraints.txt -r requirements.txt
COPY backend/music ./music
USER 10001:10001
EXPOSE 8000
CMD ["uvicorn", "music.catalog:app", "--host", "0.0.0.0", "--port", "8000", "--no-access-log"]
