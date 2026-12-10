<?php

class DeskproSimulateRelease
{
    public static function runWeb(): void
    {
        $inst = new static();
        $inst->web();
    }

    public static function runCli(string $project): void
    {
        $inst = new static();
        match ($project) {
            'fixtures' => $inst->fixturesCli($_SERVER['argv']),
            'install' => $inst->fixturesCli(['artisan', 'install']),
            'migrations' => $inst->migrationsCli($_SERVER['argv']),
        };
    }

    private function needsInstall(): bool
    {
        return file_exists('/run/sim/needs-installer');
    }

    private function needsMigrations(): bool
    {
        return file_exists('/run/sim/needs-migrations');
    }

    ###################################################################
    # WEB
    ###################################################################

    public function web(): void
    {
        // answered on any path prefix, so tests can reach every FPM pool
        // (e.g. /sys/services/apparmor-probe is served by dp_internal)
        if (str_ends_with(parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/', '/apparmor-probe')) {
            $write = array_values(array_filter((array)($_GET['write'] ?? []), 'is_string'));
            $this->sendJson(json_encode(static::apparmorProbe($write), JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES));
            return;
        }

        match ($_SERVER['REQUEST_URI'] ?? '/') {
            '/' => printf("Simulating source files\n"),
            '/phpinfo' => phpinfo(INFO_GENERAL | INFO_CONFIGURATION | INFO_MODULES | INFO_ENVIRONMENT | INFO_VARIABLES),
            '/api/v2/helpdesk/discover' => $this->simDiscoverEndpoint(),
            '/dump-config' => $this->webDumpConfig(),
            default => http_response_code(404),
        };
    }

    private function sendJson(string $json, int $httpStatus = 200): void
    {
        http_response_code($httpStatus);
        header('Content-Type: application/json; charset=utf-8');
        echo $json;
    }

    private function sendText(string $text, int $httpStatus = 200): void
    {
        http_response_code($httpStatus);
        header('Content-Type: text/plain; charset=utf-8');
        echo $text;
    }

    private function webDumpConfig(): void
    {
        $CONFIG = [];
        require('/srv/deskpro/INSTANCE_DATA/config.php');
        $this->sendJson(json_encode($CONFIG, JSON_PRETTY_PRINT | JSON_PARTIAL_OUTPUT_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES));
    }

    private function simDiscoverEndpoint(): void
    {
        if ($this->needsInstall()) {
            $this->sendText('DB needs install', 500);
            return;
        } else if ($this->needsMigrations()) {
            $this->sendText('DB needs migrations', 423);
            return;
        }

        $this->sendJson(<<<EOT
        {
            "data": {
                "helpdesk_uuid": "20DC3C26-4AAB-41CB-817F-F28B18BEE88C",
                "is_deskpro": true,
                "is_cloud": false,
                "helpdesk_url": "https:\/\/deskpro.test\/",
                "base_api_url": "https:\/\/deskpro.test\/api\/v2\/",
                "build": "0",
                "build_id": 0,
                "build_name": "0",
                "version": "0",
                "requirements": {
                    "schema": "^1.0",
                    "containerApi": "1.0.0"
                },
                "build_info": {
                    "id": "0",
                    "time": 599443200,
                    "coreVersion": "0.0.0",
                    "prereleaseTag": "dev",
                    "schemaVersion": "1.0.0"
                }
            },
            "meta": {},
            "linked": {}
        }
EOT);
    }

    ###################################################################
    # APPARMOR PROBE
    ###################################################################

    /**
     * Reports what the current PHP process is allowed to do, for the
     * AppArmor specs. Each check is true (allowed), false (blocked) or
     * null (not tried, because the PHP function itself is disabled).
     *
     * `write_denied_dir` is created world-writable by the spec, so only
     * AppArmor (not file permissions) can stop the write.
     *
     * `exec` tries each program in a fixed table. `write` tries to open each
     * of $writePaths for writing (without changing an existing file, and
     * removing it again if the probe created it).
     *
     * Functions that some pools disable are looked up and called by name
     * at runtime. OPcache shares compiled scripts between pools: a direct
     * call compiled in a pool where the function exists crashes the worker
     * (SIGSEGV) in a pool that disabled it, and the optimizer folds
     * function_exists() into a compile-time constant.
     */
    public static function apparmorProbe(array $writePaths = []): array
    {
        $label = '';
        foreach (['/proc/self/attr/apparmor/current', '/proc/self/attr/current'] as $f) {
            $label = trim((string)@file_get_contents($f), "\0\n ");
            if ($label !== '') {
                break;
            }
        }

        $defined = array_flip(get_defined_functions()['internal']);

        $run = static function (array $argv) use ($defined): ?bool {
            $procOpen = 'proc_open';
            $procClose = 'proc_close';
            if (!isset($defined[$procOpen], $defined[$procClose])) {
                return null;
            }
            $p = @$procOpen($argv, [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
            if (!is_resource($p)) {
                return false;
            }
            fclose($pipes[0]);
            stream_get_contents($pipes[1]);
            stream_get_contents($pipes[2]);
            fclose($pipes[1]);
            fclose($pipes[2]);
            return $procClose($p) === 0;
        };

        $shell = null;
        $exec = 'exec';
        if (isset($defined[$exec])) {
            $out = [];
            $rc = 1;
            @$exec('echo probe', $out, $rc);
            $shell = $rc === 0 && $out === ['probe'];
        }

        $write = static function (string $path): bool {
            $ok = @file_put_contents($path, 'probe') !== false;
            if ($ok) {
                @unlink($path);
            }
            return $ok;
        };

        $canOpenForWrite = static function (string $path): bool {
            $existed = file_exists($path);
            $fh = @fopen($path, 'c');
            if ($fh === false) {
                return false;
            }
            fclose($fh);
            if (!$existed) {
                @unlink($path);
            }
            return true;
        };

        $programs = [
            'pdftotext' => ['/usr/bin/pdftotext', '-v'],
            'php' => ['/usr/bin/php', '-v'],
            'sh' => ['/bin/sh', '-c', 'exit 0'],
            'env' => ['/usr/bin/env'],
            'mariadb' => ['/usr/bin/mariadb', '--version'],
            'gzip' => ['/bin/gzip', '--version'],
            'bash' => ['/bin/bash', '-c', 'exit 0'],
            'id' => ['/usr/bin/id'],
        ];

        return [
            'sapi' => PHP_SAPI,
            'pool' => getenv('DP_FPM_POOL') ?: null,
            'label' => $label,
            'exec_shell' => $shell,
            'exec_pdftotext' => $run(['/usr/bin/pdftotext', '-v']),
            'exec_not_allowlisted' => $run(['/usr/bin/id']),
            'write_tmp' => $write('/tmp/apparmor-probe-' . getmypid()),
            'write_denied_dir' => $write('/srv/deskpro/apparmor-probe/probe-' . getmypid()),
            'exec' => array_map($run, $programs),
            'write' => array_combine($writePaths, array_map($canOpenForWrite, $writePaths)) ?: [],
        ];
    }

    ###################################################################
    # FIXTURES CLI
    ###################################################################

    public function fixturesCli(array $argv): void
    {
        match ($argv[1] ?? '') {
            'test:wait-db' => $this->simCliTestDbWait(),
            'install' => $this->simCliInstall(),
            default => $this->cliExit(1, "Unknown command: " . implode(' ', $argv)),
        };
    }

    private function simCliTestDbWait(): void
    {
        echo "Simulating command: test:wait-db\n";
        $this->cliWait('SIM_WAITDB_WAIT');
        $this->cliExit(0, 'DB is ready');
    }

    private function simCliInstall(): void
    {
        echo "Simulating command: install\n";
        $this->cliWait('SIM_INSTALL_WAIT', 3);
        $this->cliExit(0, 'DB is ready');
    }

    ###################################################################
    # MIGRATIONS CLI
    ###################################################################

    public function migrationsCli(array $argv): void
    {
        match ($argv[1] ?? '') {
            'migrations:status' => $this->simCliMigrationStatus(),
            'migrations:exec' => $this->simCliMigrationsExec(),
            default => $this->cliExit(1, "Unknown command: " . implode(' ', $argv)),
        };
    }

    private function simCliMigrationStatus(): void
    {
        echo "Simulating command: migrations:status\n";

        if ($this->needsInstall()) {
            $this->cliExit(2 /*StatusCommand::EXIT_EMPTY_DB*/, 'DB needs install');
        } else if ($this->needsMigrations()) {
            $this->cliExit(10 /*StatusCommand::EXIT_PENDING_MIGRATIONS*/, 'DB needs migrations');
        }

        $this->cliExit(0, 'No migrations needed');
    }

    private function simCliMigrationsExec(): void
    {
        echo "Simulating command: migrations:exec\n";

        $this->cliWait('SIM_MIGRATION_WAIT', 3);
        $this->cliExit(0, 'Done');
    }

    ###################################################################
    # CLI Utils
    ###################################################################

    private function cliExit(int $code = 0, ?string $message = null): void
    {
        if ($message) {
            printf("exit:%d %s\n", $code, $message);
        }

        exit($code);
    }

    private function cliWait(string $envVarName, int $default = 0): void
    {
        $secs = getenv($envVarName) ?: $default;
        if (!$secs) {
            return;
        }

        printf("Sleeping for %d seconds (%s)\n", $secs, $envVarName);
        sleep($secs);
    }
}
