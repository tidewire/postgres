FROM postgres:17-alpine
LABEL org.opencontainers.image.source="https://github.com/tidewire/postgres" \
      org.opencontainers.image.description="PostgreSQL 17 with the Kamailio provisioning schema" \
      org.opencontainers.image.licenses="MIT"

# schema and initial settings, executed on first start (empty data volume)
COPY init/ /docker-entrypoint-initdb.d/
