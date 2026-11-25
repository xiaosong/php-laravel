# Base image
FROM php:8.5-fpm-alpine AS base

RUN apk upgrade --no-cache

FROM base AS build

RUN apk add --no-cache \
    $PHPIZE_DEPS \
    linux-headers \
    freetype-dev \
    libjpeg-turbo-dev \
    libwebp-dev \
    libzip-dev

#####################################
# PHP Extensions
#####################################

# Install core PHP extensions (bcmath, exif, gd, pdo_mysql, zip)
# PHP 8.5+ builds opcache statically and always loads it, so there is no opcache.so to enable.
RUN docker-php-ext-configure gd \
        --with-freetype \
        --with-jpeg \
        --with-webp && \
    docker-php-ext-install -j$(nproc) \
        bcmath \
        exif \
        gd \
        pdo_mysql \
        zip

# Install the PHP redis driver
RUN pecl install redis && \
    docker-php-ext-enable redis

FROM base AS target

ENV UID=1000
ENV GID=1000
ENV TZ=Asia/Shanghai

RUN mkdir -p /var/www/html

WORKDIR /var/www/html

# Pin to minor version so patch releases flow in on rebuild without silent major bumps.
COPY --from=composer:2.11 /usr/bin/composer /usr/local/bin/composer

# MacOS staff group's gid is 20, so is the dialout group in alpine linux. We're not using it, let's just remove it.
RUN delgroup dialout && \
    addgroup -g ${GID} --system laravel && \
    adduser -G laravel --system -D -s /bin/sh -u ${UID} laravel

# Errors go to stderr so Docker's log driver collects them: /var/log is root-owned
# and the container runs as laravel, so a file there could never be opened.
# access.format overrides fpm's default %R, which is the socket peer (the reverse
# proxy), not the client. Single quotes: the shell must not eat the \" escapes.
RUN sed -i "s/pm.max_children = 5/pm.max_children = 15/g" /usr/local/etc/php-fpm.d/www.conf && \
    sed -i "s/pm.max_spare_servers = 3/pm.max_spare_servers = 6/g" /usr/local/etc/php-fpm.d/www.conf && \
    sed -i "s/user = www-data/user = laravel/g" /usr/local/etc/php-fpm.d/www.conf && \
    sed -i "s/group = www-data/group = laravel/g" /usr/local/etc/php-fpm.d/www.conf && \
    echo "php_admin_flag[log_errors] = on" >> /usr/local/etc/php-fpm.d/www.conf && \
    echo "php_admin_flag[display_errors] = off" >> /usr/local/etc/php-fpm.d/www.conf && \
    echo "php_admin_flag[display_startup_errors] = off" >> /usr/local/etc/php-fpm.d/www.conf && \
    echo "php_admin_value[error_log] = /proc/self/fd/2" >> /usr/local/etc/php-fpm.d/www.conf && \
    echo 'access.format = "%{REMOTE_ADDR}e - %u %t \"%m %r\" %s"' >> /usr/local/etc/php-fpm.d/www.conf

#####################################
# Install necessary libraries
#####################################
RUN apk add --no-cache \
    freetype \
    libjpeg-turbo \
    libwebp \
    libzip \
    tzdata

#####################################
# Copy extensions from build stage
#####################################
# Whole tree, not the "no-debug-non-zts-<apino>" subdir: that name changes with every PHP version.
COPY --from=build /usr/local/lib/php/extensions/ /usr/local/lib/php/extensions/
COPY --from=build /usr/local/etc/php/conf.d/ /usr/local/etc/php/conf.d/

#####################################
# Timezone
#####################################
# PHP prefers date.timezone over TZ, so both are set to keep PHP and the OS clock in step.
RUN echo "date.timezone = ${TZ}" > /usr/local/etc/php/conf.d/timezone.ini

#####################################
# Cleanup
#####################################
RUN rm -rf /tmp/* /var/tmp/* /usr/src/php*

USER laravel

CMD ["php-fpm", "-y", "/usr/local/etc/php-fpm.conf", "-R"]
