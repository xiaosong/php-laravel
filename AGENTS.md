# AGENTS.md

Builds and publishes the `xiaosong/php-laravel` PHP-FPM image. This repo is a
Dockerfile plus GitHub Actions workflows; there is no application code.

After any change run:

    python3 scripts/check_dockerfile.py
    python3 scripts/check_workflow.py
    python3 scripts/check_instructions.py

`scripts/fpm-config-check.sh`, `scripts/fpm-request-check.sh` and
`scripts/fpm-parallel-check.sh` validate the php-fpm pool config, a real FastCGI
request, and concurrent runs locally, without Docker.
`.github/workflows/checks.yml` runs the authoritative versions inside the image.