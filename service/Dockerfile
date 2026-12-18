# Compile and run with the same Python version because bytecode is version-specific.
FROM python:3.13.18-slim-bookworm AS build
WORKDIR /build
COPY app.py .
RUN python -m compileall -q -b app.py

FROM python:3.13.18-slim-bookworm
WORKDIR /app
COPY --from=build /build/app.pyc ./app.pyc
USER 10001:10001
EXPOSE 8080
CMD ["python", "-u", "app.pyc"]
