FROM postgres:18-alpine
LABEL org.opencontainers.image.source="https://github.com/tidewire/postgres" \
      org.opencontainers.image.description="PostgreSQL 18 with the Kamailio provisioning schema" \
      org.opencontainers.image.licenses="MIT"

# schema and initial settings, executed on first start (empty data volume)
COPY init/ /docker-entrypoint-initdb.d/

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --start-interval=2s --retries=3 \
    CMD ["sh", "-c", "pg_isready -q -U \"$POSTGRES_USER\" -d \"$POSTGRES_DB\""]
# no log line for every checkpoint (every 5 minutes)
CMD ["postgres", "-c", "log_checkpoints=off"]
