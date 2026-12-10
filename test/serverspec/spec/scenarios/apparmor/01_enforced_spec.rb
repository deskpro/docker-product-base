require 'spec_helper'
require 'json'

# Runs against a container started with --security-opt apparmor=deskpro-container
# on a host that has /usr/local/share/deskpro/deskpro.apparmor loaded in enforce
# mode. Earthly's Docker-in-Docker can't do that, so this is run by the
# apparmor job in .github/workflows/pr_tests.yml on the Ubuntu runner directly.
#
# /srv/deskpro/apparmor-probe is made world-writable below, so when a write
# there fails it is AppArmor, not file permissions, that stopped it.
describe "AppArmor confinement of PHP" do
  before(:all) do
    system('/usr/local/bin/is-ready --check-tasks --wait --timeout 60 -v') or raise "is-ready failed"
    system('mkdir -p /srv/deskpro/apparmor-probe && chmod 1777 /srv/deskpro/apparmor-probe') or raise "mkdir failed"
  end

  after(:all) do
    system('rm -rf /srv/deskpro/apparmor-probe /etc/apparmor-probe-shell')
  end

  def web_probe(path)
    out = `curl -s --max-time 10 -w '\n%{http_code}' http://127.0.0.1#{path}`
    body, _, code = out.rpartition("\n")
    raise "probe #{path} failed: curl exit #{$?.exitstatus}, HTTP #{code}, body: #{body[0, 500]}" unless code == '200'
    JSON.parse(body)
  end

  def cli_probe
    out = `php -r 'require "/srv/deskpro/sim.php"; echo json_encode(DeskproSimulateRelease::apparmorProbe());'`
    raise "cli probe failed" unless $?.success?
    JSON.parse(out)
  end

  describe command('cat /proc/1/attr/current') do
    its(:stdout) { should match /^deskpro-container \(enforce\)/ }
  end

  describe "rendered pool config" do
    # pool name => the apparmor_hat lines inside that pool's [section]
    let(:hats) do
      sections = File.read('/etc/php/8.3/fpm/pool.d/01-deskpro.conf').split(/^\[([^\]]+)\]$/)[1..]
      sections.each_slice(2).each_with_object(Hash.new { |h, k| h[k] = [] }) do |(name, body), h|
        h[name] += body.scan(/^apparmor_hat = (\S+)$/).flatten
      end
    end

    %w[dp_default dp_internal dp_helpcenter].each do |pool|
      it("puts #{pool} in app_pool") { expect(hats[pool]).to eq ['app_pool'] }
    end
    %w[dp_gql dp_assets dp_broadcaster].each do |pool|
      it("puts #{pool} in locked_pool") { expect(hats[pool]).to eq ['locked_pool'] }
    end
  end

  describe command('cat "/proc/$(cat /run/php-fpm.pid)/attr/current"') do
    its(:stdout) { should match /^deskpro-php-fpm \(enforce\)/ }
  end

  # anything that isn't PHP is no stricter than docker-default
  describe command('touch /etc/apparmor-probe-shell && rm /etc/apparmor-probe-shell') do
    its(:exit_status) { should eq 0 }
  end

  %w[/apparmor-probe /sys/services/apparmor-probe].each do |path|
    describe "php-fpm app_pool worker (#{path})" do
      before(:all) { @probe = web_probe(path) }

      it { expect(@probe['label']).to eq 'deskpro-php-fpm//app_pool (enforce)' }
      it('cannot start a shell') { expect(@probe['exec_shell']).to be false }
      it('can run pdftotext') { expect(@probe['exec_pdftotext']).to be true }
      it('cannot run other programs') { expect(@probe['exec_not_allowlisted']).to be false }
      it('can write /tmp') { expect(@probe['write_tmp']).to be true }
      it('cannot write outside the allowlist') { expect(@probe['write_denied_dir']).to be false }
    end
  end

  describe "php-fpm locked_pool worker (dp_gql)" do
    before(:all) { @probe = web_probe('/agent-api/apparmor-probe') }

    it { expect(@probe['pool']).to eq 'dp_gql' }
    it { expect(@probe['label']).to eq 'deskpro-php-fpm//locked_pool (enforce)' }
    it('cannot write outside the allowlist') { expect(@probe['write_denied_dir']).to be false }
  end

  describe "php CLI (run as root)" do
    before(:all) { @probe = cli_probe }

    it { expect(@probe['label']).to eq 'deskpro-php-cli (enforce)' }
    it('can start a shell') { expect(@probe['exec_shell']).to be true }
    it('can run pdftotext') { expect(@probe['exec_pdftotext']).to be true }
    it('cannot run other programs') { expect(@probe['exec_not_allowlisted']).to be false }
    it('can write /tmp') { expect(@probe['write_tmp']).to be true }
    it('cannot write outside the allowlist') { expect(@probe['write_denied_dir']).to be false }
  end

  # a shell started by PHP is held to PHP's exec allowlist
  describe command(%q{php -r 'echo shell_exec("/usr/bin/id 2>&1");'}) do
    its(:stdout) { should_not match /uid=/ }
  end

  # root's PHP still can't touch the never-write list
  describe command(%q{php -r 'var_dump(@file_put_contents("/etc/apparmor-probe", "x"));'}) do
    its(:stdout) { should include 'bool(false)' }
  end
  describe command(%q{php -r 'var_dump(@file_put_contents("/srv/deskpro/INSTANCE_DATA/config.php", "x", FILE_APPEND));'}) do
    its(:stdout) { should include 'bool(false)' }
  end
end
