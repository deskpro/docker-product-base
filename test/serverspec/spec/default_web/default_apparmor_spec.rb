require 'spec_helper'
require_relative '../scenarios/apparmor/apparmor_helper'

# With no deskpro-container AppArmor profile applied (the default), the
# per-pool apparmor_hat must stay off: php-fpm refuses to start a pool whose
# hat it can't switch into. Enforcement itself is covered by
# spec/scenarios/apparmor*, which need a host with the profiles loaded.
describe "AppArmor defaults when the container is not confined by deskpro-container" do
  web_dirs = ApparmorProbe::WRITABLE + ApparmorProbe::CLI_ONLY_WRITABLE + ApparmorProbe::NEVER_WRITE
  programs = ApparmorProbe::CLI_EXEC_ALLOWED + ApparmorProbe::CLI_EXEC_DENIED

  before(:all) do
    system('/usr/local/bin/is-ready --check-tasks --wait --timeout 60 -v') or raise "is-ready failed"
  end

  describe file('/usr/local/share/deskpro/deskpro.apparmor') do
    it { should exist }
    it { should be_mode 644 }
    its(:content) { should include 'profile deskpro-container ' }
    its(:content) { should include 'profile deskpro-php-fpm ' }
    its(:content) { should include 'profile deskpro-php-cli ' }
  end

  describe file('/etc/php/8.3/fpm/pool.d/01-deskpro.conf') do
    its(:content) { should_not include 'apparmor_hat' }
  end

  # 16-apparmor.sh resolves PHP_FPM_APPARMOR_HATS. Unconfined, "auto" and
  # anything unknown resolve to false.
  {
    'true' => 'true', 'TRUE' => 'true', '1' => 'true',
    'false' => 'false', 'False' => 'false', '0' => 'false',
    'auto' => 'false', '' => 'false', 'bogus' => 'false',
  }.each do |value, expected|
    describe command(%Q{bash -c 'boot_log_message() { echo "$1 $2"; }; export PHP_FPM_APPARMOR_HATS="#{value}"; . /usr/local/sbin/entrypoint.d/16-apparmor.sh; echo "result=$PHP_FPM_APPARMOR_HATS"'}) do
      its(:stdout) { should include "result=#{expected}\n" }
      if value == 'bogus'
        its(:stdout) { should include 'WARNING [apparmor] Unknown PHP_FPM_APPARMOR_HATS=bogus' }
      else
        its(:stdout) { should_not include 'WARNING' }
      end
    end
  end

  # Sanity check of the probe and its fixtures. Unconfined, every program
  # exists and runs, and every probe directory is writable by the dp_app
  # workers (and by root's CLI). So under AppArmor a false can only mean
  # AppArmor refused it.
  describe "the probes, unconfined" do
    before(:all) do
      system('mkdir -p /srv/deskpro/apparmor-probe && chmod 1777 /srv/deskpro/apparmor-probe') or raise "mkdir failed"
      @created = ApparmorProbe.make_probe_dirs(web_dirs + ApparmorProbe::NEVER_WRITE_ROOT_ONLY)
      @web = ApparmorProbe.web('dp_default', write: web_dirs.map { |d| ApparmorProbe.probe_file(d) })
      cli_paths = (web_dirs + ApparmorProbe::NEVER_WRITE_ROOT_ONLY).map { |d| ApparmorProbe.probe_file(d) }
      @cli = ApparmorProbe.cli(write: cli_paths + ApparmorProbe::NEVER_WRITE_ROOT_ONLY_FILES)
    end

    after(:all) do
      system('rm -rf /srv/deskpro/apparmor-probe')
      ApparmorProbe.remove_probe_dirs(@created)
    end

    it { expect(@web['pool']).to eq 'dp_default' }
    it { expect(@web['label']).not_to start_with 'deskpro-' }
    it { expect(@web['write_denied_dir']).to be true }

    programs.each do |prog|
      it("dp_default can run #{prog}") { expect(@web['exec'][prog]).to be true }
      it("php CLI can run #{prog}") { expect(@cli['exec'][prog]).to be true }
    end

    web_dirs.each do |dir|
      it("dp_default can write #{dir}") { expect(@web['write'][ApparmorProbe.probe_file(dir)]).to be true }
    end
    (web_dirs + ApparmorProbe::NEVER_WRITE_ROOT_ONLY).each do |dir|
      it("php CLI can write #{dir}") { expect(@cli['write'][ApparmorProbe.probe_file(dir)]).to be true }
    end
    ApparmorProbe::NEVER_WRITE_ROOT_ONLY_FILES.each do |file|
      it("php CLI can open #{file} for writing") { expect(@cli['write'][file]).to be true }
    end

    # every pool is reachable through its URL
    ApparmorProbe::POOL_URLS.each_key do |pool|
      it("routes the probe to #{pool}") { expect(ApparmorProbe.web(pool)['pool']).to eq pool }
    end
  end
end
