require 'spec_helper'
require_relative '../apparmor/apparmor_helper'

# Confined by deskpro-container (like spec/scenarios/apparmor), but started
# with PHP_FPM_APPARMOR_HATS=FALSE and a custom DESKPRO_BLOBS_PATH. Run by the
# apparmor job in .github/workflows/pr_tests.yml.
describe "AppArmor with PHP_FPM_APPARMOR_HATS=FALSE" do
  web_dirs = ApparmorProbe::WRITABLE + ApparmorProbe::CLI_ONLY_WRITABLE + ApparmorProbe::NEVER_WRITE

  before(:all) do
    system('/usr/local/bin/is-ready --check-tasks --wait --timeout 60 -v') or raise "is-ready failed"
    @created = ApparmorProbe.make_probe_dirs(web_dirs)
  end

  after(:all) { ApparmorProbe.remove_probe_dirs(@created) }

  describe file('/etc/php/8.3/fpm/pool.d/01-deskpro.conf') do
    its(:content) { should_not include 'apparmor_hat' }
  end

  # with no locked_pool hat, disable_functions is all that stops exec in these pools
  ApparmorProbe.locked_pools.each do |pool|
    it("still disables exec in #{pool}") { expect(ApparmorProbe.disabled_functions(pool)).to include('exec', 'proc_open') }
  end

  describe "the boot log" do
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] Confined by deskpro-container' }
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] PHP-FPM per-pool profiles disabled (PHP_FPM_APPARMOR_HATS=false)' }
    it('warns that the attachments path is not writable') do
      expect(ApparmorProbe.boot_log).to include 'DESKPRO_BLOBS_PATH=/srv/deskpro/custom-attachments is not under /srv/deskpro/INSTANCE_DATA/attachments'
    end
  end

  # every worker stays in the master's profile, which may only run pdftotext,
  # and whose own deny rules keep it out of the CLI-only caches
  ApparmorProbe::POOL_URLS.each_key do |pool|
    describe "php-fpm #{pool} worker" do
      before(:all) { @probe = ApparmorProbe.web(pool, write: web_dirs.map { |d| ApparmorProbe.probe_file(d) }) }

      it { expect(@probe['pool']).to eq pool }
      it { expect(@probe['label']).to eq 'deskpro-php-fpm (enforce)' }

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

  describe "php-fpm dp_default worker exec" do
    before(:all) { @probe = ApparmorProbe.web('dp_default') }

    it('can run pdftotext') { expect(@probe['exec']['pdftotext']).to be true }
    (ApparmorProbe::CLI_EXEC_ALLOWED + ApparmorProbe::CLI_EXEC_DENIED - ['pdftotext']).each do |prog|
      it("cannot run #{prog}") { expect(@probe['exec'][prog]).to be false }
    end
  end
end
