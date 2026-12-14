FROM python:3.13.18-slim-trixie
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
RUN apt-get update && apt-get install -y --no-install-recommends libgdal36 ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY backend/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && pip check
COPY backend/ .
COPY landing/ /landing/
COPY ios/CurbWatch/Resources/syracuse-risk.json /seed/syracuse.json
RUN SECRET_KEY=build-only DB_PASSWORD=unused BROKER_PASSWORD=unused python manage.py collectstatic --noinput
RUN groupadd -g 10001 curbwatch && useradd -u 10001 -g curbwatch -m -s /usr/sbin/nologin curbwatch
ENV HOME=/home/curbwatch
USER 10001:10001
CMD ["gunicorn", "config.wsgi", "-b", "0.0.0.0:8000", "--workers", "2", "--threads", "3"]
