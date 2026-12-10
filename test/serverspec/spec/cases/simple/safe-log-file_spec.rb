require 'spec_helper'

describe "safe-log-file never writes through links planted by the log directory owner" do
  before(:all) do
    system('/usr/local/bin/is-ready --check-tasks --wait --timeout 60 -v') or raise "is-ready failed"
    system(<<~SH) or raise "setup failed"
      set -e
      echo ROOT-ONLY > /etc/safe-log-canary && chmod 600 /etc/safe-log-canary
      sudo -u dp_app ln -s /etc/safe-log-canary /var/log/php/planted.log
      sudo -u dp_app ln -s /etc/safe-log-canary /var/log/php/rotated.log.1
      sudo -u dp_app sh -c 'echo app-line > /var/log/php/rotated.log'
      /usr/local/sbin/safe-log-file init /var/log/php/planted.log marker dp_app:adm
      /usr/local/sbin/safe-log-file rotate /var/log/php/rotated.log marker
    SH
  end

  after(:all) do
    system('rm -f /etc/safe-log-canary /var/log/php/planted.log /var/log/php/rotated.log /var/log/php/rotated.log.1')
  end

  describe file('/etc/safe-log-canary') do
    it { should be_owned_by 'root' }
    it { should be_mode 600 }
    its(:content) { should eq "ROOT-ONLY\n" }
  end

  describe file('/var/log/php/planted.log') do
    it { should be_file }
    it { should_not be_symlink }
    it { should be_owned_by 'dp_app' }
    its(:content) { should eq "marker\n" }
  end

  describe file('/var/log/php/rotated.log.1') do
    it { should be_file }
    it { should_not be_symlink }
    its(:content) { should eq "app-line\n" }
  end

  describe file('/var/log/php/rotated.log') do
    its(:content) { should eq "marker\n" }
  end

  describe command('/usr/local/sbin/safe-log-file rotate /var/log/php/planted-dir.log marker') do
    before(:all) { system('sudo -u dp_app ln -s /etc/safe-log-canary /var/log/php/planted-dir.log') }
    after(:all) { system('rm -f /var/log/php/planted-dir.log') }
    its(:exit_status) { should eq 1 }
  end
end
