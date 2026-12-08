# AGENTS.md

Builds and publishes the `xiaosong/php-laravel` PHP-FPM image. This repo is a
Dockerfile plus GitHub Actions workflows; there is no application code.

After any change run:

    python3 scripts/check_dockerfile.py
    python3 scripts/check_workflow.py

`scripts/fpm-config-check.sh` and `scripts/fpm-request-check.sh` validate the
php-fpm pool config and a real FastCGI request locally, without Docker.
`.github/workflows/checks.yml` runs the authoritative versions inside the image.