#!/bin/bash
#######################################################################
# Works out whether PHP-FPM should move each pool's workers into that
# pool's own AppArmor child profile (the pool's `apparmor_hat`).
#
# The AppArmor profiles ship in /usr/local/share/deskpro/deskpro.apparmor and
# must be loaded on the HOST; a container cannot load them itself. The
# container is then started under the `deskpro-container` profile
# (e.g. `docker run --security-opt apparmor=deskpro-container`), which
# moves php-fpm into `deskpro-php-fpm` and php CLI into `deskpro-php-cli`.
#
# php-fpm refuses to start a pool whose apparmor_hat cannot be applied,
# so with PHP_FPM_APPARMOR_HATS=auto (the default) the hats are only
# turned on when this container really is confined by deskpro-container.
#
# Exports PHP_FPM_APPARMOR_HATS as "true" or "false" for the pool template.
#######################################################################

apparmor_main() {
  local setting label
  setting="$(container-var PHP_FPM_APPARMOR_HATS --default auto)"
  setting="${setting,,}"
  label="$(apparmor_current_label)"

  boot_log_message DEBUG "[apparmor] Current AppArmor label: ${label:-<none>}"

  case "$setting" in
    true|1)
      export PHP_FPM_APPARMOR_HATS=true
      ;;
    false|0)
      export PHP_FPM_APPARMOR_HATS=false
      ;;
    *)
      if [ "$setting" != "auto" ] && [ -n "$setting" ]; then
        boot_log_message WARNING "[apparmor] Unknown PHP_FPM_APPARMOR_HATS=$setting (expected auto, true or false) - treating as auto"
      fi
      if [ "$label" == "deskpro-container" ]; then
        export PHP_FPM_APPARMOR_HATS=true
      else
        export PHP_FPM_APPARMOR_HATS=false
      fi
      ;;
  esac

  if [ -n "$label" ] && [ "$label" != "unconfined" ]; then
    boot_log_message INFO "[apparmor] Confined by $label"
  fi
  if [ "$PHP_FPM_APPARMOR_HATS" == "true" ]; then
    boot_log_message INFO "[apparmor] PHP-FPM pools will switch into their per-pool profiles (PHP_FPM_APPARMOR_HATS=$setting)"
  elif [ -n "$label" ] && [ "$label" != "unconfined" ]; then
    boot_log_message INFO "[apparmor] PHP-FPM per-pool profiles disabled (PHP_FPM_APPARMOR_HATS=$setting)"
  fi

  if [ "$label" == "deskpro-container" ]; then
    apparmor_check_blobs_path
  fi
  # Deliberately not written back to /run/container-config: that directory
  # survives a restart, and the next boot must re-read the operator's value
  # (default auto), not this resolved one.
}

#######################################################################
# The policy only lets PHP write attachments under @{dp_blobs}, which is
# the default DESKPRO_BLOBS_PATH. A custom path would make every
# filesystem attachment write fail, and the denials are only logged on
# the host, so say so here.
#######################################################################
apparmor_check_blobs_path() {
  local default_path="/srv/deskpro/INSTANCE_DATA/attachments"
  local blobs_path
  blobs_path="$(container-var DESKPRO_BLOBS_PATH --not-empty --default "$default_path")"
  blobs_path="${blobs_path%/}"

  case "$blobs_path" in
    "$default_path"|"$default_path"/*) ;;
    *)
      boot_log_message WARNING "[apparmor] DESKPRO_BLOBS_PATH=$blobs_path is not under $default_path, the only attachments path the AppArmor policy lets PHP write. If attachments are stored on the filesystem, set @{dp_blobs} in deskpro.apparmor to match and reload the policy on the host, or every attachment write will fail."
      ;;
  esac
}

#######################################################################
# Prints the AppArmor profile name this process runs under (without the
# " (enforce)" / " (complain)" mode suffix), or nothing if AppArmor is
# not active. Prefers the AppArmor-specific attr file, which is the only
# correct one on kernels that stack several LSMs.
#######################################################################
apparmor_current_label() {
  local f raw=""
  for f in /proc/self/attr/apparmor/current /proc/self/attr/current; do
    if [ -r "$f" ] && raw="$(tr -d '\0' < "$f" 2>/dev/null)" && [ -n "$raw" ]; then
      break
    fi
    raw=""
  done
  printf '%s' "${raw% (*)}"
}

apparmor_main
unset apparmor_main apparmor_check_blobs_path apparmor_current_label
