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

  ApparmorProbe.locked_pools.each do |pool|
    it("disables exec in #{pool}") { expect(ApparmorProbe.disabled_functions(pool)).to include('exec', 'proc_open') }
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

  # Only checked while confined by deskpro-container, so unconfined a custom
  # path is not warned about
  describe command(%q{bash -c 'boot_log_message() { echo "$1 $2"; }; export DESKPRO_BLOBS_PATH=/srv/deskpro/custom-attachments; . /usr/local/sbin/entrypoint.d/16-apparmor.sh'}) do
    its(:stdout) { should_not include 'DESKPRO_BLOBS_PATH' }
  end

  # The attachments path check itself, lifted out of 16-apparmor.sh
  {
    nil => false,
    '/srv/deskpro/INSTANCE_DATA/attachments' => false,
    '/srv/deskpro/INSTANCE_DATA/attachments/' => false,
    '/srv/deskpro/INSTANCE_DATA/attachments/blobs' => false,
    '/srv/deskpro/INSTANCE_DATA/attachments-old' => true,
    '/srv/deskpro/INSTANCE_DATA' => true,
    '/srv/deskpro/custom-attachments' => true,
  }.each do |path, warns|
    env = path ? "export DESKPRO_BLOBS_PATH=#{path}" : 'unset DESKPRO_BLOBS_PATH'
    describe command(%Q|bash -c 'boot_log_message() { echo "$1 $2"; }; #{env}; . <(sed -n "/^apparmor_check_blobs_path()/,/^}/p" /usr/local/sbin/entrypoint.d/16-apparmor.sh); apparmor_check_blobs_path'|) do
      its(:exit_status) { should eq 0 }
      if warns
        its(:stdout) { should include "WARNING [apparmor] DESKPRO_BLOBS_PATH=#{path.chomp('/')} is not under /srv/deskpro/INSTANCE_DATA/attachments" }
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
      @created = ApparmorProbe.make_probe_dirs(web_dirs + ApparmorProbe::NEVER_WRITE_ROOT_ONLY)
      @web = ApparmorProbe.web('dp_default', write: web_dirs.map { |d| ApparmorProbe.probe_file(d) })
      cli_paths = (web_dirs + ApparmorProbe::NEVER_WRITE_ROOT_ONLY).map { |d| ApparmorProbe.probe_file(d) }
      @cli = ApparmorProbe.cli(write: cli_paths + ApparmorProbe::NEVER_WRITE_ROOT_ONLY_FILES)
    end

    after(:all) do
      ApparmorProbe.remove_probe_dirs(@created)
    end

    it { expect(@web['pool']).to eq 'dp_default' }
    it { expect(@web['label']).not_to start_with 'deskpro-' }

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
