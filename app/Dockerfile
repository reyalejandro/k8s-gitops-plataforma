# Imagen de la API: dependencias en una etapa aparte, final sin pip ni herramientas de build, usuario no root.
FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7 AS dependencias
WORKDIR /deps
COPY requirements.txt .
RUN pip install --no-cache-dir --require-hashes --target=/deps/site -r requirements.txt

FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PYTHONPATH=/deps/site
# Parches de seguridad del sistema y fuera pip/setuptools: en ejecución no se instala nada, y sus dependencias
# internas (urllib3, msgpack) aparecían con vulnerabilidades en Trivy.
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && python -m pip uninstall -y pip setuptools wheel \
 && rm -rf /usr/local/lib/python3.13/ensurepip \
 && useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin api
COPY --from=dependencias /deps/site /deps/site
COPY servidor.py /app/servidor.py
WORKDIR /app
USER 10001
EXPOSE 8080
ENTRYPOINT ["python", "/app/servidor.py"]
