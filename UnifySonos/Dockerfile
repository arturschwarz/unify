FROM python:3.14-alpine
RUN apk add --no-cache ffmpeg && adduser -D -u 1000 unify && mkdir /data && chown unify /data
COPY unify_sonos.py /app/unify_sonos.py
USER unify
ENV PYTHONUNBUFFERED=1
VOLUME /data
HEALTHCHECK --interval=60s --timeout=5s CMD wget -qO- "http://127.0.0.1:${PORT:-8674}/v1" || exit 1
CMD ["python3", "/app/unify_sonos.py"]
