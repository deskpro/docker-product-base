require 'json'
require 'fileutils'
require 'uri'

# Shared by the AppArmor specs. Talks to the probe in simulate-release/sim.php
# (DeskproSimulateRelease::apparmorProbe) and owns the tables of paths and
# programs the specs check against the allowlists in deskpro.apparmor.
module ApparmorProbe
  # a URL that nginx routes to each php-fpm pool
  POOL_URLS = {
    'dp_default' => '/apparmor-probe',
    'dp_internal' => '/sys/services/apparmor-probe',
    'dp_helpcenter' => '/kb/apparmor-probe',
    'dp_gql' => '/agent-api/apparmor-probe',
    'dp_assets' => '/file.php/apparmor-probe',
    'dp_broadcaster' => '/sys/services/broadcaster/apparmor-probe',
  }.freeze

  # the apparmor_hat each pool should get when the hats are on
  POOL_HATS = {
    'dp_default' => 'app_pool',
    'dp_internal' => 'app_pool',
    'dp_helpcenter' => 'app_pool',
    'dp_gql' => 'locked_pool',
    'dp_assets' => 'locked_pool',
    'dp_broadcaster' => 'locked_pool',
  }.freeze

  # One directory per @{dp_php_writable} entry: every PHP profile may write here.
  WRITABLE = %w[
    /tmp
    /var/lib/php/sessions
    /var/log/deskpro
    /var/log/php
    /srv/deskpro/INSTANCE_DATA/var
    /srv/deskpro/INSTANCE_DATA/attachments
    /srv/deskpro/dpv5/var
    /srv/deskpro/agent/api/bootstrap/cache
    /srv/deskpro/admin/api/bootstrap/cache
    /srv/deskpro/services/apparmor-probe-svc/bootstrap/cache
  ].freeze

  # @{dp_cli_writable}: php CLI may write here, php-fpm may not.
  CLI_ONLY_WRITABLE = %w[
    /srv/deskpro/tools/apparmor-probe-tool/bootstrap/cache
    /srv/deskpro/services/email-processing/bootstrap/cache
  ].freeze

  # @{dp_php_never_write} entries a dp_app worker could otherwise write
  # (the probe directory is world-writable), plus a path on no list at all.
  NEVER_WRITE = %w[
    /srv/deskpro/INSTANCE_DATA/deskpro-config.d
    /srv/deskpro/serve
    /srv/deskpro/bin
    /srv/deskpro/services/apparmor-probe-svc/vendor
    /deskpro
    /etc
    /usr
    /srv/deskpro/apparmor-probe-unlisted
  ].freeze

  # never-write paths that file permissions already keep dp_app out of, so
  # they only prove anything for root's php CLI (which has dac_override)
  NEVER_WRITE_ROOT_ONLY = %w[
    /root
    /run/container-config
  ].freeze
  NEVER_WRITE_ROOT_ONLY_FILES = %w[
    /srv/deskpro/INSTANCE_DATA/config.php
  ].freeze

  # the probe's exec table: what php CLI may run
  CLI_EXEC_ALLOWED = %w[pdftotext php sh env mariadb gzip].freeze
  CLI_EXEC_DENIED = %w[bash id].freeze

  module_function

  def probe_dir(dir)
    File.join(dir, 'apparmor-probe')
  end

  def probe_file(dir)
    File.join(probe_dir(dir), 'probe')
  end

  # Creates a world-writable apparmor-probe directory inside each dir, so a
  # failed write there can only be AppArmor. Returns what to remove after.
  def make_probe_dirs(dirs)
    dirs.map do |dir|
      target = probe_dir(dir)
      top = target
      top = File.dirname(top) until File.exist?(File.dirname(top))
      FileUtils.mkdir_p(target)
      FileUtils.chmod(01777, target)
      top
    end
  end

  def remove_probe_dirs(created)
    FileUtils.rm_rf(created)
  end

  def web(pool, write: [])
    query = write.map { |p| "write[]=#{URI.encode_www_form_component(p)}" }.join('&')
    url = "http://127.0.0.1#{POOL_URLS.fetch(pool)}#{query.empty? ? '' : "?#{query}"}"
    out = IO.popen(['curl', '-sg', '--max-time', '10', '-w', "\n%{http_code}", url], &:read)
    body, _, code = out.rpartition("\n")
    raise "probe #{url} failed: curl exit #{$?.exitstatus}, HTTP #{code}, body: #{body[0, 500]}" unless code == '200'
    JSON.parse(body)
  end

  def cli(write: [])
    code = 'require "/srv/deskpro/sim.php"; echo json_encode(DeskproSimulateRelease::apparmorProbe(array_slice($argv, 1)));'
    out = IO.popen(['php', '-r', code, '--', *write], &:read)
    raise "cli probe failed: #{out[0, 500]}" unless $?.success?
    JSON.parse(out)
  end

  def label(pid)
    File.read("/proc/#{pid}/attr/current").delete("\0").strip
  end

  def boot_log
    File.read('/var/log/docker-boot.log')
  end

  # pool name => everything rendered under that pool's [section]s
  def pool_config
    sections = File.read('/etc/php/8.3/fpm/pool.d/01-deskpro.conf').split(/^\[([^\]]+)\]$/)[1..]
    sections.each_slice(2).each_with_object(Hash.new('')) do |(name, body), h|
      h[name] += body
    end
  end

  def disabled_functions(pool)
    pool_config[pool].scan(/^php_admin_value\[disable_functions\] = (.*)$/).flatten.join(',').split(/\s*,\s*/)
  end

  def locked_pools
    POOL_HATS.select { |_, hat| hat == 'locked_pool' }.keys
  end
end
