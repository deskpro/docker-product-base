require 'spec_helper'
require_relative '../apparmor/apparmor_helper'

# Confined by deskpro-container, started with PHP_FPM_APPARMOR_HATS=bogus and
# PHP_FPM_DP_DEFAULT_OVERRIDES="apparmor_hat = locked_pool". dp_default does not
# disable exec() & co, so its probe shows what locked_pool itself allows to
# run: nothing. Run by the apparmor job in .github/workflows/pr_tests.yml.
describe "AppArmor locked_pool, and an unknown PHP_FPM_APPARMOR_HATS value" do
  before(:all) do
    system('/usr/local/bin/is-ready --check-tasks --wait --timeout 60 -v') or raise "is-ready failed"
  end

  describe "the boot log" do
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] Unknown PHP_FPM_APPARMOR_HATS=bogus (expected auto, true or false) - treating as auto' }
    it { expect(ApparmorProbe.boot_log).to include '[apparmor] PHP-FPM pools will switch into their per-pool profiles (PHP_FPM_APPARMOR_HATS=bogus)' }
  end

  describe "php-fpm dp_internal worker (hats still on)" do
    before(:all) { @probe = ApparmorProbe.web('dp_internal') }

    it { expect(@probe['label']).to eq 'deskpro-php-fpm//app_pool (enforce)' }
  end

  describe "php-fpm dp_default worker moved into locked_pool" do
    before(:all) { @probe = ApparmorProbe.web('dp_default') }

    it { expect(@probe['label']).to eq 'deskpro-php-fpm//locked_pool (enforce)' }
    (ApparmorProbe::CLI_EXEC_ALLOWED + ApparmorProbe::CLI_EXEC_DENIED).each do |prog|
      it("cannot run #{prog}") { expect(@probe['exec'][prog]).to be false }
    end
  end
end
