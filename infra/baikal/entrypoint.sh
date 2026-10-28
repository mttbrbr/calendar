#!/bin/sh
set -eu
test "${CALENDAR_TEST_LAB:-}" = 1
php /usr/local/bin/calendar-seed.php
chown -R www-data:www-data /var/lib/calendar-test /var/www/baikal/config /var/www/baikal/Specific
exec docker-php-entrypoint "$@"
