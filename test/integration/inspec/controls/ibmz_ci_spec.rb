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

  # alfred has no sudo, only the docker group; the authorization plugin refuses a root container
  describe command('su -s /bin/sh -c "docker run --rm -u 10000:10000 hello-world" alfred') do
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

control 'ibmz-ci-authz' do
  describe package('osl-docker-authz') do
    it { should be_installed }
  end

  describe systemd_service('osl-docker-authz.socket') do
    it { should be_enabled }
    it { should be_running }
  end

  # dockerd reads the plugin from this spec file
  describe file('/etc/docker/plugins/osl-authz.spec') do
    its('content') { should eq "unix:///run/osl-docker-authz/authz.sock\n" }
  end

  describe file('/run/osl-docker-authz/authz.sock') do
    it { should be_socket }
    its('mode') { should cmp '0600' }
    its('owner') { should eq 'root' }
  end

  describe json('/etc/docker/daemon.json') do
    its('authorization-plugins') { should eq %w(osl-authz) }
  end

  describe file('/etc/systemd/system/docker.service.d/osl-authz.conf') do
    its('content') { should match(/Wants=osl-docker-authz.socket/) }
    its('content') { should match(/After=osl-docker-authz.socket/) }
  end

  describe command('docker info --format "{{.Plugins.Authorization}}"') do
    its('stdout') { should match(/osl-authz/) }
  end

  describe systemd_service('osl-docker-authz-metrics.timer') do
    it { should be_enabled }
    it { should be_running }
  end

  # Run the exporter once now rather than wait for the timer's first minute
  describe command('systemctl start osl-docker-authz-metrics.service && cat /var/lib/node_exporter/osl_docker_authz.prom') do
    its('exit_status') { should eq 0 }
    its('stdout') { should match(/^osl_docker_authz_plugin_up 1$/) }
    its('stdout') { should match(/^osl_docker_authz_enforcing 1$/) }
    its('stdout') { should match(/^osl_docker_authz_probe_timestamp_seconds \d+$/) }
  end

  # kitchen runs `sudo -E <cmd>`, so compound commands need sh -c to run as root
  # The service restarts on an upgrade, never the socket: restarting it leaves the socket inode alone
  describe command(%q(sh -c 'i=$(stat -c %i /run/osl-docker-authz/authz.sock); systemctl restart osl-docker-authz.service; [ "$i" = "$(stat -c %i /run/osl-docker-authz/authz.sock)" ]')) do
    its('exit_status') { should eq 0 }
  end

  # What the plugin refuses, as alfred and straight on the API under a versioned path
  {
    '--privileged' => 'docker run --rm --privileged -u 10000:10000 hello-world',
    'root user' => 'docker run --rm -u root hello-world',
    'no user' => 'docker run --rm hello-world',
    'host pid' => 'docker run --rm --pid=host -u 10000:10000 hello-world',
    'host mount' => 'docker run --rm -v /:/host -u 10000:10000 hello-world',
    'capability' => 'docker run --rm --cap-add SYS_ADMIN -u 10000:10000 hello-world',
  }.each_value do |cmd|
    describe command("su -s /bin/sh -c '#{cmd}' alfred 2>&1") do
      its('exit_status') { should_not eq 0 }
      its('stdout') { should match(/authorization denied by plugin osl-authz/) }
    end
  end

  describe command(%q(curl -s -o /dev/null -w '%{http_code}' --unix-socket /var/run/docker.sock -X POST -H 'Content-Type: application/json' -d '{"Image":"hello-world","User":"10000","HostConfig":{"Privileged":true}}' http://localhost/v1.45/containers/create)) do
    its('stdout') { should eq '403' }
  end

  # The Jenkins shape: the workspace bind mounts and the ccache volume
  describe command(%q(sh -c 'mkdir -p /home/alfred/jenkins/workspace/job@tmp && chown alfred /home/alfred/jenkins/workspace/job@tmp && su -s /bin/sh -c "docker run --rm -u 10000:10000 -v /home/alfred/jenkins/workspace/job@tmp:/w:rw,z -v ccache:/ccache hello-world" alfred')) do
    its('exit_status') { should eq 0 }
  end

  # -if: without it ausearch reads stdin, which blocks on InSpec's ssh session; the kernel cuts comm to 15 characters
  describe command('ausearch -m avc -ts boot -if /var/log/audit/audit.log 2>&1 | grep -c osl-docker-auth') do
    its('stdout.to_i') { should eq 0 }
  end
end

control 'ibmz-ci-noauthz' do
  describe json('/etc/docker/daemon.json') do
    its('authorization-plugins') { should be_nil }
  end

  describe file('/etc/systemd/system/docker.service.d/osl-authz.conf') do
    it { should_not exist }
  end

  %w(/etc/systemd/system/osl-docker-authz-metrics.timer /etc/systemd/system/osl-docker-authz-metrics.service
     /usr/local/sbin/osl-docker-authz-metrics.rb /var/lib/node_exporter/osl_docker_authz.prom).each do |f|
    describe file(f) do
      it { should_not exist }
    end
  end

  # The gate flipped between two converges: dockerd was reloaded, not restarted
  describe command('systemctl show docker -p MainPID -p ActiveEnterTimestamp') do
    its('stdout') { should eq file('/var/lib/docker_test_dockerd_start').content }
  end

  describe command('su -s /bin/sh -c "docker run --rm --privileged hello-world" alfred') do
    its('exit_status') { should eq 0 }
  end
end

control 'ibmz-ci-reload' do
  describe json('/etc/docker/daemon.json') do
    its('authorization-plugins') { should eq %w(osl-authz) }
  end

  # The gate turned on between two converges: dockerd was reloaded, not restarted
  describe command('systemctl show docker -p MainPID -p ActiveEnterTimestamp') do
    its('stdout') { should eq file('/var/lib/docker_test_reload_start').content }
  end

  # docker info shows only the startup config after a reload, so prove it by the refusals
  describe command("su -s /bin/sh -c 'docker run --rm --privileged -u 10000:10000 hello-world' alfred 2>&1") do
    its('exit_status') { should_not eq 0 }
    its('stdout') { should match(/authorization denied by plugin osl-authz/) }
  end

  describe command(%q(curl -s -o /dev/null -w '%{http_code}' --unix-socket /var/run/docker.sock -X POST -H 'Content-Type: application/json' -d '{"Image":"hello-world","User":"10000","HostConfig":{"Privileged":true}}' http://localhost/v1.45/containers/create)) do
    its('stdout') { should eq '403' }
  end

  describe command("su -s /bin/sh -c 'docker run --rm -u 10000:10000 hello-world' alfred 2>&1") do
    its('exit_status') { should eq 0 }
  end
end
