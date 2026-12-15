FROM python:3.13.18-slim-trixie AS partman
ADD --checksum=sha256:8bbfaf122bc643bb9f10b254ae482a74abcc50a41f976c8f83cdbcfeec5b663e https://api.pgxn.org/dist/pg_partman/5.5.1/pg_partman-5.5.1.zip /src.zip
RUN python -m zipfile -e /src.zip /src
WORKDIR /src/pg_partman-5.5.1
# Same SQL assembly order as upstream's NO_BGW build. Celery runs maintenance.
RUN mkdir /extension && cp pg_partman.control /extension/ && \
    cat sql/types/*.sql sql/tables/*.sql sql/functions/*.sql sql/procedures/*.sql \
    > /extension/pg_partman--5.5.1.sql

FROM postgis/postgis:17-3.5
COPY --from=partman /extension/ /usr/share/postgresql/17/extension/
COPY db-init.sql /docker-entrypoint-initdb.d/99-app.sql
COPY enable.sql /enable.sql
