FROM python:3.13.18-slim-trixie
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
RUN apt-get update && apt-get install -y --no-install-recommends libgdal36 ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY backend/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && pip check
ADD --checksum=sha256:89780de007c6cc852d912f8a00be62e6084d8e88a11272b10b2c1020e9ade549 https://registry.npmjs.org/@scalar/api-reference/-/api-reference-1.88.0.tgz /tmp/scalar.tgz
RUN mkdir -p core/static/scalar && tar xzf /tmp/scalar.tgz -C core/static/scalar --strip-components=3 package/dist/browser/standalone.js && \
    tar xOf /tmp/scalar.tgz package/LICENSE > core/static/scalar/LICENSE.txt && rm /tmp/scalar.tgz
COPY backend/ .
COPY docs/analytics/events-v1.schema.json /docs/analytics/
COPY ios/Tools/build_street_index.py Tools/build_street_index.py
COPY landing/ /landing/
COPY ios/CurbWatch/Resources/syracuse-risk.json seeds/syracuse.json
RUN SECRET_KEY=build-only DB_PASSWORD=unused BROKER_PASSWORD=unused python manage.py collectstatic --noinput
RUN groupadd -g 10001 curbwatch && useradd -u 10001 -g curbwatch -m -s /usr/sbin/nologin curbwatch
RUN mkdir -p /landing/maps/v1 && chown 10001:10001 /landing/maps/v1
COPY compose.yaml /compose.yaml
ENV HOME=/home/curbwatch
USER 10001:10001
CMD ["gunicorn", "config.wsgi", "-b", "0.0.0.0:8000", "--workers", "2", "--threads", "3"]
