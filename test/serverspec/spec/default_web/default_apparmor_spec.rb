require 'spec_helper'
require 'json'

# With no deskpro-container AppArmor profile applied (the default), the
# per-pool apparmor_hat must stay off: php-fpm refuses to start a pool whose
# hat it can't switch into. Enforcement itself is covered by
# spec/scenarios/apparmor, which needs a host with the profiles loaded.
describe "AppArmor defaults when the container is not confined by deskpro-container" do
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

  # sanity check of the probe itself: unconfined, everything is allowed
  # (apart from the shell-less pools, where exec() & co are disabled)
  describe "the web probe on dp_default" do
    before(:all) do
      system('mkdir -p /srv/deskpro/apparmor-probe && chmod 1777 /srv/deskpro/apparmor-probe') or raise "mkdir failed"
      @probe = JSON.parse(`curl -sf --max-time 10 http://127.0.0.1/apparmor-probe`)
    end

    after(:all) do
      system('rm -rf /srv/deskpro/apparmor-probe')
    end

    it { expect(@probe['pool']).to eq 'dp_default' }
    it { expect(@probe['label']).not_to start_with 'deskpro-' }
    it { expect(@probe['exec_shell']).to be true }
    it { expect(@probe['exec_pdftotext']).to be true }
    it { expect(@probe['exec_not_allowlisted']).to be true }
    it { expect(@probe['write_tmp']).to be true }
    it { expect(@probe['write_denied_dir']).to be true }
  end
end
