require 'spec_helper'
require_relative '../apparmor/apparmor_helper'

# Confined by deskpro-container (like spec/scenarios/apparmor), but started
# with PHP_FPM_APPARMOR_HATS=FALSE and a custom DESKPRO_BLOBS_PATH. Run by the
# apparmor job in .github/workflows/pr_tests.yml.
describe "AppArmor with PHP_FPM_APPARMOR_HATS=FALSE" do
  before(:all) do
    system('/usr/local/bin/is-ready --check-tasks --wait --timeout 60 -v') or raise "is-ready failed"
  end

  describe file('/etc/php/8.3/fpm/pool.d/01-deskpro.conf') do
    its(:content) { should_not include 'apparmor_hat' }
  end

  describe "the boot log" do
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] Confined by deskpro-container' }
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] PHP-FPM per-pool profiles disabled (PHP_FPM_APPARMOR_HATS=false)' }
    it('warns that the attachments path is not writable') do
      expect(ApparmorProbe.boot_log).to include 'DESKPRO_BLOBS_PATH=/srv/deskpro/custom-attachments is not under /srv/deskpro/INSTANCE_DATA/attachments'
    end
  end

  # every worker stays in the master's profile, which may only run pdftotext
  ApparmorProbe::POOL_URLS.each_key do |pool|
    describe "php-fpm #{pool} worker" do
      before(:all) { @probe = ApparmorProbe.web(pool) }

      it { expect(@probe['pool']).to eq pool }
      it { expect(@probe['label']).to eq 'deskpro-php-fpm (enforce)' }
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
