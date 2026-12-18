---
title: AppArmor confinement of PHP
type: explanation
last_reviewed: 2026-12-10
status: current
---

# AppArmor confinement of PHP

The image ships an [AppArmor](https://apparmor.net/) policy, [`/usr/local/share/deskpro/deskpro.apparmor`](../../usr/local/share/deskpro/deskpro.apparmor), that locks PHP down so it can only:

- **execute** programs on an allowlist,
- **change or create** files on an allowlist,
- **never** change a second list of paths, whatever the first list says.

PHP can still *read* almost anything; the point is to stop code execution in PHP (a web RCE, a malicious email, a compromised dependency) from turning into a shell, a dropped binary or a tampered config.

This is opt-in and needs the host's cooperation. Without it the container behaves exactly as before.

## How it fits together

AppArmor profiles are loaded into the **host** kernel. A container cannot load or change its own profile, so the policy is shipped in the image for operators to load on each host.

```mermaid
flowchart TB
    host["host: apparmor_parser -r deskpro.apparmor"]
    host -.loads.-> c
    subgraph c [deskpro-container — entrypoint, supervisord, nginx, vector, tasksd …]
        fpm["php-fpm master<br/>deskpro-php-fpm"]
        cli["php CLI<br/>deskpro-php-cli"]
        fpm -->|apparmor_hat| app["dp_default, dp_internal, dp_helpcenter<br/>deskpro-php-fpm//app_pool"]
        fpm -->|apparmor_hat| locked["dp_gql, dp_assets, dp_broadcaster<br/>deskpro-php-fpm//locked_pool"]
    end
```

| Profile | Applies to | Exec allowlist |
| --- | --- | --- |
| `deskpro-container` | Everything that isn't PHP. A copy of Docker's `docker-default` that also switches PHP into its own profiles. | Anything (as `docker-default`). |
| `deskpro-php-fpm` | The php-fpm master. Also workers of any pool without an `apparmor_hat` (for example pools an operator adds through `/deskpro/config/php-fpm.d/`). | `@{dp_fpm_exec}` |
| `deskpro-php-fpm//app_pool` | Workers of pools with `apparmor_hat = app_pool`: `dp_default`, `dp_internal`, `dp_helpcenter`. | `@{dp_fpm_exec}`: `pdftotext` only. No shell. |
| `deskpro-php-fpm//locked_pool` | Workers of pools with `apparmor_hat = locked_pool`: `dp_gql`, `dp_assets`, `dp_broadcaster`. These pools also disable `exec()` and similar functions. | Nothing. |
| `deskpro-php-cli` | Every `php` process: cron and queue workers, email collect/process, installer and migrations, boot helpers such as `dump-cfg`, and `php` run from a shell opened with `exec`/`bash`. Not a `php` that `docker exec` starts directly (see below). | `@{dp_cli_exec}`: `php`, `sh`/`dash`, `env`, `stty`/`tput`, `pdftotext`, `mysql`, `gzip`. |

Each pool's stanza in [`01-deskpro.conf.tmpl`](../../etc/php/8.3/fpm/pool.d/01-deskpro.conf.tmpl) picks its profile: `{{ template "app_pool" }}`, or `{{ template "no_exec_pool" }}`, which writes both the `disable_functions` line and `apparmor_hat = locked_pool`, so the two can't drift apart. A pool that uses neither (a new pool, or one an operator adds) keeps its workers in `deskpro-php-fpm`.

Two mechanisms move processes into the PHP profiles:

1. **Exec transitions.** In `deskpro-container`, executing `/usr/sbin/php-fpm8.3` or `/usr/bin/php8.3` switches to the matching PHP profile (`Px`). This fails closed: if the PHP profiles are not loaded, PHP refuses to start rather than run unconfined.
2. **`apparmor_hat`.** Each pool's workers switch into a child profile of `deskpro-php-fpm` straight after forking. [`16-apparmor.sh`](../../usr/local/sbin/entrypoint.d/16-apparmor.sh) turns this on only when the container really is running under `deskpro-container`; see `PHP_FPM_APPARMOR_HATS` below.

Programs that PHP starts stay in PHP's profile (`ix`). So a shell started from PHP CLI can itself only run the CLI allowlist: `sh -c 'curl …'` fails because `curl` isn't on it.

## The allowlists

They are AppArmor variables at the top of [`deskpro.apparmor`](../../usr/local/share/deskpro/deskpro.apparmor), and are the only part you should normally edit.

| Variable | Meaning |
| --- | --- |
| `@{dp_php_writable}` | Where PHP may create, change or delete files: `/tmp`, PHP sessions, `/var/log/{php,deskpro}`, `INSTANCE_DATA/var`, attachments (`@{dp_blobs}`), and the app's compiled caches (`dpv5/var`, Laravel `bootstrap/cache` for the agent/admin APIs and `services/*`). |
| `@{dp_cli_writable}` | Compiled caches that only php CLI may write: `tools/*/bootstrap/cache` and `services/email-processing/bootstrap/cache`. The php-fpm profiles `audit deny` writes here, so a compromised web worker can't plant PHP that a CLI worker later runs with the CLI's wider exec allowlist. |
| `@{dp_php_never_write}` | Explicit `audit deny` rules, which beat any allow: `INSTANCE_DATA/config.php` and `deskpro-config.d`, MySQL client certs, `/srv/deskpro/{serve,bin}`, every `vendor/`, `/deskpro` (operator mounts, including `entrypoint.d` scripts that boot as root), `/run/container-config`, `/etc`, `/usr`, `/root`. |
| `@{dp_fpm_exec}` | What php-fpm workers may execute. |
| `@{dp_cli_exec}` | What php CLI may execute. |
| `@{dp_blobs}` | The attachments directory. Change it if you change `DESKPRO_BLOBS_PATH`; under `deskpro-container` the boot log has a `WARNING` when the two don't match. |
| `@{dp_php_fpm_bin}`, `@{dp_php_cli_bin}` | The PHP binaries, used by the exec transitions and the exec allowlist. |

Two invariants are also enforced with `audit deny`, so they hold whatever the allowlists say, and every refusal is logged on the host:

- Nothing in `@{dp_php_writable}` can be executed or memory-mapped as code (`audit deny … mx`), so PHP can't drop a binary or `.so` and run it.
- `deny` always beats `allow` in AppArmor. So never add a path to `@{dp_php_writable}` that sits inside `@{dp_php_never_write}`: the deny silently wins.

The allowlists were built from a survey of the `deskpro-product` code (every `proc_open`/`exec`/Symfony `Process` call and every runtime write path). When the app starts running a new program or writing somewhere new, update the list in the same release.

### What these profiles can't stop

- **Interpreted code from writable directories.** AppArmor controls `exec` and `mmap`, not what PHP `include`s. The app compiles caches into `dpv5/var/kernel_cache` and `bootstrap/cache` and includes them, so those paths must stay writable. A PHP-level attacker who can write there can persist PHP code. `dpv5/var` is shared by the web pools and php CLI, so PHP planted there by a compromised web worker later runs under `deskpro-php-cli`, with the CLI exec allowlist (`sh`, `php`, `mysql` …) rather than the web pool's. The CLI-only caches in `@{dp_cli_writable}` don't have this problem. Closing this needs the product to pre-warm those caches at build time and move them read-only (`DPC_IS_READ_ONLY_FS`); then they can be moved from `@{dp_php_writable}` to `@{dp_php_never_write}`.
- **A `php` started directly by `docker exec` or `kubectl exec`** (`docker exec <c> php bin/console …`). The runtime puts the process it starts straight into `deskpro-container` (`aa_change_onexec`), so the `Px` rule that would move it into `deskpro-php-cli` never applies, and it runs with `docker-default`'s freedom. Anyone who can do this already controls the container, so it gives nothing to an attacker inside PHP. To keep operator commands confined, start them through a shell: `docker exec <c> sh -c 'php …'`, or from `exec bash`.
- **Anything PHP can already do in-process**, such as reading `config.php` and the secrets in `/run/container-config`, or talking to the database and network.
- **Network egress.** That is the [smokescreen](../reference/environment-variables.md#egress-proxy) egress proxy's job.

## Enabling it

1. **Check the host.** AppArmor must be enabled (`cat /sys/module/apparmor/parameters/enabled` prints `Y`), and `apparmor_parser` 3.0 or newer must be installed with the standard `abstractions/`. That covers Ubuntu, Debian and SUSE. Amazon Linux, Bottlerocket, RHEL/Fedora and ECS Fargate use SELinux or have no AppArmor, so they can't use this.
2. **Load the policy on every host or node**, from the image you run, pinned by digest. `apparmor_parser -r` replaces any loaded profile with the same name, so check the file only defines the five `deskpro-*` profiles before loading it. Otherwise whoever controls the image could replace host profiles such as `docker-default`:

   ```bash
   docker run --rm --entrypoint cat deskpro/docker-product-base@sha256:<digest> \
     /usr/local/share/deskpro/deskpro.apparmor > deskpro.apparmor
   printf '%s\n' deskpro-container deskpro-php-cli deskpro-php-fpm \
     'deskpro-php-fpm//app_pool' 'deskpro-php-fpm//locked_pool' > expected
   apparmor_parser --names deskpro.apparmor | sort | diff expected - \
     && sudo apparmor_parser -r -W deskpro.apparmor
   ```

   On Kubernetes, do this from a privileged DaemonSet or node bootstrap, with the same check.
3. **Start the container under the profile:**

   ```bash
   docker run --security-opt apparmor=deskpro-container deskpro/docker-product-base:<tag> web
   ```

   Compose: `security_opt: ["apparmor=deskpro-container"]`. Kubernetes 1.30+: `securityContext.appArmorProfile: {type: Localhost, localhostProfile: deskpro-container}`.
4. **Check it took**: `docker exec <c> cat /proc/1/attr/current` prints `deskpro-container (enforce)`, and the boot log contains `[apparmor] Confined by deskpro-container` and `[apparmor] PHP-FPM pools will switch into their per-pool profiles`.

### Roll out in complain mode first

Load the policy with `-C` (`sudo apparmor_parser -r -W -C deskpro.apparmor`). Nothing is blocked, and every access the policy *would* deny is logged on the host as `apparmor="ALLOWED"`, in `dmesg`, `journalctl -k` or `/var/log/audit/audit.log`. That includes the never-write list and the no-exec rule for writable paths: AppArmor doesn't log a plain `deny` rule, so the policy uses `audit deny` for these. Run real traffic and the cron, email and migration modes, then review:

```bash
sudo journalctl -k | grep -E 'apparmor="(ALLOWED|DENIED)".*profile="deskpro-php'
```

Each line names the profile, the `operation`, the `name` (path) and `requested_mask`. Either add the path to the right allowlist or confirm it's something PHP shouldn't do. Then reload without `-C` to enforce.

Denials are only visible on the host; nothing is logged inside the container.

## Configuration

| Variable | Default | Effect |
| --- | --- | --- |
| `PHP_FPM_APPARMOR_HATS` | `auto` | `auto`: pools use their child profiles only when the container runs under `deskpro-container`. `true`: always (php-fpm fails to start if the profiles aren't loaded). `false`: never; every worker stays in `deskpro-php-fpm`. |

## Updating the policy

- Reload it on hosts whenever an image upgrade changes `deskpro.apparmor`. Running containers pick up the new rules immediately.
- After editing, check it compiles: `earthly -P ./test+test-apparmor-profile`. This also checks that every `deskpro-php*` profile has a copy of the "shared PHP rules" block (between its `# --- shared PHP rules` markers) and that the copies are identical, so edit them all together, and give a new PHP profile its own copy.
- Enforcement is tested by the `AppArmor enforcement` job in [`.github/workflows/pr_tests.yml`](../../.github/workflows/pr_tests.yml). It loads the policy on the Ubuntu runner and runs the normal web specs plus [`spec/scenarios/apparmor`](../../test/serverspec/spec/scenarios/apparmor/) inside a confined container, and two more confined containers for `PHP_FPM_APPARMOR_HATS=false` and for a pool moved into `locked_pool` (`spec/scenarios/apparmor_hats_off`, `spec/scenarios/apparmor_hat_override`). The probe tables in [`apparmor_helper.rb`](../../test/serverspec/spec/scenarios/apparmor/apparmor_helper.rb) list one path per allowlist entry; add a row when you add an entry. Earthly's Docker-in-Docker can't do this, and neither can Docker Desktop or OrbStack, whose kernels have no AppArmor.
- If the PHP binary paths change (for example a PHP minor version bump), update `@{dp_php_fpm_bin}` and `@{dp_php_cli_bin}`.
