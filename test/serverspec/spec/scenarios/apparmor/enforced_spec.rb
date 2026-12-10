require 'spec_helper'
require_relative 'apparmor_helper'

# Runs against a container started with --security-opt apparmor=deskpro-container
# on a host that has /usr/local/share/deskpro/deskpro.apparmor loaded in enforce
# mode. Earthly's Docker-in-Docker can't do that, so this is run by the
# apparmor job in .github/workflows/pr_tests.yml on the Ubuntu runner directly.
#
# Every directory the probes write to is made world-writable first, so when a
# write fails it is AppArmor, not file permissions, that stopped it.
#
# The locked_pool pools disable exec() & co, so their exec rules can't be seen
# from here; spec/scenarios/apparmor_hat_override covers them.
describe "AppArmor confinement of PHP" do
  web_dirs = ApparmorProbe::WRITABLE + ApparmorProbe::CLI_ONLY_WRITABLE + ApparmorProbe::NEVER_WRITE
  programs = ApparmorProbe::CLI_EXEC_ALLOWED + ApparmorProbe::CLI_EXEC_DENIED

  before(:all) do
    system('/usr/local/bin/is-ready --check-tasks --wait --timeout 60 -v') or raise "is-ready failed"
    system('mkdir -p /srv/deskpro/apparmor-probe && chmod 1777 /srv/deskpro/apparmor-probe') or raise "mkdir failed"
    @created = ApparmorProbe.make_probe_dirs(web_dirs)
  end

  after(:all) do
    system('rm -rf /srv/deskpro/apparmor-probe /etc/apparmor-probe-shell')
    ApparmorProbe.remove_probe_dirs(@created)
  end

  describe command('cat /proc/1/attr/current') do
    its(:stdout) { should match /^deskpro-container \(enforce\)/ }
  end

  describe "the boot log" do
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] Confined by deskpro-container' }
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] PHP-FPM pools will switch into their per-pool profiles (PHP_FPM_APPARMOR_HATS=auto)' }
  end

  describe "rendered pool config" do
    # pool name => the apparmor_hat lines inside that pool's [section]
    let(:hats) do
      sections = File.read('/etc/php/8.3/fpm/pool.d/01-deskpro.conf').split(/^\[([^\]]+)\]$/)[1..]
      sections.each_slice(2).each_with_object(Hash.new { |h, k| h[k] = [] }) do |(name, body), h|
        h[name] += body.scan(/^apparmor_hat = (\S+)$/).flatten
      end
    end

    ApparmorProbe::POOL_HATS.each do |pool, hat|
      it("puts #{pool} in #{hat}") { expect(hats[pool]).to eq [hat] }
    end
  end

  describe "php-fpm master" do
    it { expect(ApparmorProbe.label(File.read('/run/php-fpm.pid').strip)).to eq 'deskpro-php-fpm (enforce)' }
  end

  # anything that isn't PHP is no stricter than docker-default
  describe command('touch /etc/apparmor-probe-shell && rm /etc/apparmor-probe-shell') do
    its(:exit_status) { should eq 0 }
  end

  ApparmorProbe::POOL_HATS.each do |pool, hat|
    describe "php-fpm #{pool} worker" do
      before(:all) { @probe = ApparmorProbe.web(pool, write: web_dirs.map { |d| ApparmorProbe.probe_file(d) }) }

      it { expect(@probe['pool']).to eq pool }
      it("runs in #{hat}") { expect(@probe['label']).to eq "deskpro-php-fpm//#{hat} (enforce)" }

      if hat == 'app_pool'
        it('can run pdftotext') { expect(@probe['exec']['pdftotext']).to be true }
        (programs - ['pdftotext']).each do |prog|
          it("cannot run #{prog}") { expect(@probe['exec'][prog]).to be false }
        end
      end

      ApparmorProbe::WRITABLE.each do |dir|
        it("can write #{dir}") { expect(@probe['write'][ApparmorProbe.probe_file(dir)]).to be true }
      end
      ApparmorProbe::CLI_ONLY_WRITABLE.each do |dir|
        it("cannot write the CLI-only #{dir}") { expect(@probe['write'][ApparmorProbe.probe_file(dir)]).to be false }
      end
      ApparmorProbe::NEVER_WRITE.each do |dir|
        it("cannot write #{dir}") { expect(@probe['write'][ApparmorProbe.probe_file(dir)]).to be false }
      end
    end
  end

  describe "php CLI (run as root)" do
    before(:all) do
      @root_created = ApparmorProbe.make_probe_dirs(ApparmorProbe::NEVER_WRITE_ROOT_ONLY)
      paths = (web_dirs + ApparmorProbe::NEVER_WRITE_ROOT_ONLY).map { |d| ApparmorProbe.probe_file(d) }
      @probe = ApparmorProbe.cli(write: paths + ApparmorProbe::NEVER_WRITE_ROOT_ONLY_FILES)
    end

    after(:all) { ApparmorProbe.remove_probe_dirs(@root_created) }

    it { expect(@probe['label']).to eq 'deskpro-php-cli (enforce)' }

    ApparmorProbe::CLI_EXEC_ALLOWED.each do |prog|
      it("can run #{prog}") { expect(@probe['exec'][prog]).to be true }
    end
    ApparmorProbe::CLI_EXEC_DENIED.each do |prog|
      it("cannot run #{prog}") { expect(@probe['exec'][prog]).to be false }
    end

    (ApparmorProbe::WRITABLE + ApparmorProbe::CLI_ONLY_WRITABLE).each do |dir|
      it("can write #{dir}") { expect(@probe['write'][ApparmorProbe.probe_file(dir)]).to be true }
    end
    (ApparmorProbe::NEVER_WRITE + ApparmorProbe::NEVER_WRITE_ROOT_ONLY).each do |dir|
      it("cannot write #{dir}") { expect(@probe['write'][ApparmorProbe.probe_file(dir)]).to be false }
    end
    ApparmorProbe::NEVER_WRITE_ROOT_ONLY_FILES.each do |file|
      it("cannot write #{file}") { expect(@probe['write'][file]).to be false }
    end
  end

  # a shell started by PHP is held to PHP's exec allowlist: the shell itself
  # runs, but the program it tries to start is refused
  describe command(%q{php -r 'echo shell_exec("echo shell-ok; /usr/bin/id 2>&1; echo rc=$?");'}) do
    its(:stdout) { should start_with "shell-ok\n" }
    its(:stdout) { should match %r{/usr/bin/id: Permission denied} }
    its(:stdout) { should include 'rc=126' }
    its(:stdout) { should_not match /uid=/ }
  end
end
