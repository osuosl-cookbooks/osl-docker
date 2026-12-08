control 'ibmz-ci' do
  describe port(2375) do
    it { should_not be_listening }
  end

  describe command('iptables -S docker') do
    its('exit_status') { should eq 0 }
    its('stdout') { should_not match(/--dport 237[56]/) }
  end

  describe user('alfred') do
    it { should exist }
    its('groups') { should include 'docker' }
  end

  # alfred has no sudo, only the docker group
  describe command('su -s /bin/sh -c "docker run --rm hello-world" alfred') do
    its('exit_status') { should eq 0 }
  end

  describe command('sudo -l -U alfred') do
    its('stdout') { should match(/not allowed to run sudo/) }
  end

  describe file('/etc/profile.d/DOCKER_HOST.sh') do
    it { should_not exist }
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
