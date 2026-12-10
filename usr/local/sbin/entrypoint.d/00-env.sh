#!/bin/bash
#######################################################################
# This source just sets up basic environment
#######################################################################

export PYTHONDONTWRITEBYTECODE=1

if [ ! -d "/run/container-config" ]; then
  mkdir /run/container-config
  chmod 1711 /run/container-config
fi

# vector uses a checksum of the first line to efficiently
# determine when logs are rotated.
# when we rotate logs we add a line with this magic const
# so we can subsequently ignore it in processing.
export VECTOR_MARKER="E48C59D7-3E1C-4BAF-B6BC-07DC4D99699F-315F22F7-5F3C-47BB-92E1-67EFE58EBFB0"

# init log files - helps vector checkpoint better
# /var/log/nginx and /var/log/php are owned by the service users, so root
# must not write them with a plain redirect (see safe-log-file)
for f in \
  "/var/log/nginx/access.log" \
  "/var/log/nginx/error.log" \
  "/var/log/php/error.log" \
  "/var/log/php/fpm_error.log" \
  "/var/log/php/fpm_slow.log" \
  "/var/log/php/access.log" \
  "/var/log/supervisor/tasks.log" \
  "/var/log/supervisor/email_collect.log" \
  "/var/log/supervisor/email_process.log" \
  "/var/log/supervisor/nginx.log" \
  "/var/log/supervisor/php_fpm.log" \
  "/var/log/supervisor/tasks.log" \
  "/var/log/supervisor/svc_messenger.log" \
  "/var/log/supervisor/svc_messenger_api.log"
do
  case "$f" in
    /var/log/nginx/*) owner="nginx:adm" ;;
    /var/log/php/*) owner="dp_app:adm" ;;
    *) owner="" ;;
  esac

  /usr/local/sbin/safe-log-file init "$f" "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Log file started: $f -- ${VECTOR_MARKER}" ${owner:+"$owner"}
  /usr/local/sbin/safe-log-file init "$f.1" "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] Log file started: $f.1 -- ${VECTOR_MARKER}"
done

touch /var/log/vector.log
chown vector:adm /var/log/vector.log

# Ensure cron status file exists
echo '{ "lastStart": null, "lastFinish": null, "lastError": null, "lastSuccess": null }' > /run/deskpro-cron-status.json
chown root:dp_app /run/deskpro-cron-status.json
chmod 774 /run/deskpro-cron-status.json
