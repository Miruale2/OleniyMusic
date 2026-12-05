FROM golang:1.27-bookworm AS build
WORKDIR /src
COPY backend/go.mod backend/go.sum ./
RUN go mod download
COPY backend/ ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /oleniy ./cmd/oleniy \
    && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /migrate-mysql ./cmd/migrate-mysql \
    && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /bootstrap-admin ./cmd/bootstrap-admin

FROM debian:bookworm-slim
ENV MEDIA_ROOT=/media
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --create-home music \
    && mkdir -p /media && chown 10001:10001 /media
COPY --from=build /oleniy /migrate-mysql /bootstrap-admin /usr/local/bin/
USER 10001:10001
EXPOSE 8000
CMD ["oleniy", "catalog"]
