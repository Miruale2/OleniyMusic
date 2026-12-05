FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --create-home music \
    && mkdir -p /media && chown 10001:10001 /media
COPY bin/oleniy bin/bootstrap-admin /usr/local/bin/
RUN chmod 0755 /usr/local/bin/oleniy /usr/local/bin/bootstrap-admin
USER 10001:10001
ENV MEDIA_ROOT=/media
EXPOSE 8000
CMD ["oleniy", "all"]
