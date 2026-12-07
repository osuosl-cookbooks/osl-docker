control 'powerci' do
  describe port(2375) do
    it { should be_listening }
  end

  # test/integration/nodes holds the one powerci_jenkins node chef-zero finds
  describe command('iptables -S docker') do
    its('exit_status') { should eq 0 }
    its('stdout') { should match(%r{-A docker -s 192\.0\.2\.10(/32)? .*--dport 2375 -j ACCEPT}) }
    its('stdout') { should_not match(/--dport 2375 -j osl_only/) }
  end

  describe file('/etc/osl-docker/api-expected') do
    its('content') { should match(/^192\.0\.2\.10$/) }
  end

  describe crontab do
    its('commands') { should include '/usr/bin/docker volume prune -f --filter label!=preserve=true > /dev/null' }
    its('commands') { should include '/usr/bin/docker container prune -f --filter until=4h > /dev/null' }
    its('commands') { should include '/usr/bin/docker system prune -a -f --filter label!=preserve=true > /dev/null' }
  end

  describe command('docker volume inspect ccache') do
    its('exit_status') { should eq 0 }
    its('stdout') { should match(%r{"Mountpoint": "/var/lib/docker/volumes/ccache/_data"}) }
    its('stdout') { should match(/"Name": "ccache"/) }
    its('stdout') { should match(/"Labels": {\n.*"preserve": "true"/) }
  end
end
