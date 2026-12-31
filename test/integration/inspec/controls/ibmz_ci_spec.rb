userns = input('userns')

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
    root = userns ? '/var/lib/docker/1000000.1000000' : '/var/lib/docker'
    its('stdout') { should match(%r{"Mountpoint": "#{root}/volumes/ccache/_data"}) }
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

  describe command(%q(curl -s -o /dev/null -w '%{http_code}' --unix-socket /var/run/docker.sock -X POST -H 'Content-Type: application/json' -d '{"Image":"hello-world","User":"10000:10000","HostConfig":{"Privileged":true}}' http://localhost/v1.45/containers/create)) do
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

  describe command(%q(curl -s -o /dev/null -w '%{http_code}' --unix-socket /var/run/docker.sock -X POST -H 'Content-Type: application/json' -d '{"Image":"hello-world","User":"10000:10000","HostConfig":{"Privileged":true}}' http://localhost/v1.45/containers/create)) do
    its('stdout') { should eq '403' }
  end

  describe command("su -s /bin/sh -c 'docker run --rm -u 10000:10000 hello-world' alfred 2>&1") do
    its('exit_status') { should eq 0 }
  end
end

control 'ibmz-ci-rootless' do
  sock = 'unix:///run/user/10010/docker.sock'
  # kitchen puts sudo in front of the string, so no shell chains: env -C leaves the unreadable login directory
  docker = "runuser -u strimzi -- env -C / -u XDG_RUNTIME_DIR DOCKER_HOST=#{sock} docker"
  as = ->(user, cmd) { command("runuser -u #{user} -- env -C / -u XDG_RUNTIME_DIR #{cmd}") }

  describe user('strimzi') do
    its('uid') { should eq 10010 }
    its('groups') { should eq %w(strimzi) }
  end

  describe file('/etc/subuid') do
    its('content') { should match(/^strimzi:/) }
    its('content') { should_not match(/^alfred:/) }
  end

  describe file('/etc/subgid') do
    its('content') { should match(/^strimzi:/) }
    its('content') { should_not match(/^alfred:/) }
  end

  # alfred's jobs cannot start a daemon of their own; strimzi can
  describe as.call('alfred', 'rootlesskit true') do
    its('exit_status') { should_not eq 0 }
    its('stderr') { should match(/subuid|subgid|newuidmap/i) }
  end

  describe as.call('strimzi', 'rootlesskit true') do
    its('exit_status') { should eq 0 }
  end

  describe command('systemctl show user@10010.service -p DelegateControllers') do
    %w(cpu cpuset io memory pids).each { |c| its('stdout') { should match(/\b#{c}\b/) } }
  end

  describe command('systemctl show user@10010.service -p SupplementaryGroups') do
    its('stdout') { should match(/procview/) }
  end

  describe command('systemctl --user -M strimzi@ is-enabled docker-rootless.service') do
    its('stdout') { should eq "enabled\n" }
  end

  describe command('systemctl show user-10010.slice -p CPUQuotaPerSecUSec -p MemoryMax') do
    its('stdout') { should match(/^CPUQuotaPerSecUSec=2s$/) }
    its('stdout') { should match(/^MemoryMax=17179869184$/) }
  end

  describe command("#{docker} info -f '{{.SecurityOptions}}'") do
    its('stdout') { should match(/rootless/) }
  end

  describe command("#{docker} run --rm --memory 128m alpine cat /sys/fs/cgroup/memory.max") do
    its('stdout') { should eq "134217728\n" }
  end

  # A published port on a user-defined network, as docker compose makes, stays on loopback
  script = [
    'docker rm -f inspec_port >/dev/null 2>&1',
    'docker network create inspec_net >/dev/null 2>&1',
    'docker run -d --name inspec_port --network inspec_net -p 8088:80 alpine sleep 60 >/dev/null',
    'sleep 2',
    'ss -Hltn',
    'docker rm -f inspec_port >/dev/null',
    'docker network rm inspec_net >/dev/null',
  ].join('; ')

  describe as.call('strimzi', "DOCKER_HOST=#{sock} sh -c '#{script}'") do
    its('stdout') { should match(/127\.0\.0\.1:8088/) }
    its('stdout') { should_not match(/(0\.0\.0\.0|\*|\[::\]):8088/) }
  end

  describe as.call('alfred', 'curl -s --max-time 5 --unix-socket /run/user/10010/docker.sock http://d/_ping') do
    its('exit_status') { should_not eq 0 }
  end

  describe as.call('alfred', 'ls /home/strimzi') do
    its('exit_status') { should_not eq 0 }
  end

  describe as.call('strimzi', 'ls /home/alfred') do
    its('exit_status') { should_not eq 0 }
  end

  describe file('/proc/mounts') do
    its('content') { should match(%r{^proc /proc proc \S*gid=10011,hidepid=(2|invisible)}) }
  end

  describe as.call('alfred', 'ps -eo user=') do
    its('stdout') { should match(/^alfred/) }
    its('stdout') { should_not match(/strimzi|root/) }
  end

  describe as.call('strimzi', 'ps -eo user=') do
    its('stdout') { should match(/^strimzi/) }
    its('stdout') { should_not match(/alfred|root/) }
  end

  describe as.call('nrpe', 'ps -eo user=') do
    its('stdout') { should match(/^root/) }
    its('stdout') { should match(/^strimzi/) }
  end

  describe as.call('prometheus', 'ps -eo user=') do
    its('stdout') { should match(/^root/) }
  end

  # polkitd has to read the caller's /proc entry; 127 is pkcheck failing to ask it
  describe as.call('alfred', "sh -c 'pkcheck --action-id org.freedesktop.systemd1.manage-units --process $$'") do
    its('exit_status') { should be_between(0, 3) }
  end

  describe command('ssh -i /root/rootless_test -o BatchMode=yes -o StrictHostKeyChecking=no ' \
                   '-o UserKnownHostsFile=/dev/null strimzi@127.0.0.1 "id -un; cat /proc/self/cgroup"') do
    its('stdout') { should match(/^strimzi$/) }
    its('stdout') { should match(/user-10010\.slice/) }
  end

  describe command('crontab -l -u strimzi') do
    its('stdout') { should match(%r{DOCKER_HOST=#{sock} /usr/local/sbin/osl-docker-rootless-prune}) }
    its('stdout') { should match(/image prune -a -f --filter until=720h/) }
  end

  describe as.call('strimzi', "DOCKER_HOST=#{sock} /usr/local/sbin/osl-docker-rootless-prune") do
    its('exit_status') { should eq 0 }
  end

  describe command('env systemctl start osl-docker-rootless-metrics.service') do
    its('exit_status') { should eq 0 }
  end

  describe file('/var/lib/node_exporter/osl_docker_rootless.prom') do
    its('content') { should match(/^osl_docker_rootless_up 1$/) }
  end

  # The userns refusal counts only root's shims when containerd is stopped, so a rootless container's must not be one
  describe command("#{docker} run -d --name inspec_shim alpine sleep 60") do
    its('exit_status') { should eq 0 }
  end

  describe command('pgrep -u strimzi -af containerd-shim') do
    its('stdout') { should match(/ -namespace moby/) }
  end

  describe command('pgrep -u 0 -af containerd-shim') do
    its('stdout') { should_not match(/ -namespace moby/) }
  end

  describe command("#{docker} rm -f inspec_shim") do
    its('exit_status') { should eq 0 }
  end
end

control 'ibmz-ci-rootless-off' do
  describe file('/proc/mounts') do
    its('content') { should_not match(/hidepid=(2|invisible)/) }
  end

  describe file('/etc/fstab') do
    its('content') { should_not match(/hidepid/) }
  end

  describe user('strimzi') do
    it { should exist }
  end

  %w(
    /etc/systemd/user/docker-rootless.service
    /etc/systemd/user/default.target.wants/docker-rootless.service
    /etc/docker-rootless/strimzi.json
    /etc/ssh/authorized_keys.d/strimzi
    /etc/systemd/system/user@10010.service.d/delegate.conf
    /etc/systemd/system/user-10010.slice.d/limits.conf
    /etc/systemd/system/systemd-logind.service.d/procview.conf
    /var/lib/systemd/linger/strimzi
    /usr/local/sbin/osl-docker-rootless-prune
    /usr/local/sbin/osl-docker-rootless-metrics.rb
    /var/lib/node_exporter/osl_docker_rootless.prom
  ).each do |f|
    describe file(f) do
      it { should_not exist }
    end
  end

  describe file('/etc/systemd/user/default.target.wants/docker-rootless.service') do
    it { should_not be_symlink }
  end

  describe processes('dockerd') do
    its('users') { should_not include 'strimzi' }
  end

  describe command('crontab -l -u strimzi') do
    its('stdout') { should_not match(/docker/) }
  end

  # Expired, so no key of the account's own gets it back in, and nothing of it is left running
  describe command('chage -l strimzi') do
    its('stdout') { should match(/^Account expires\s*: Jan 01, 1970$/) }
  end

  describe command('pgrep -u strimzi') do
    its('exit_status') { should eq 1 }
  end

  # A job could have left its own key behind: put one there and prove the account still cannot log in
  describe command("sh -c 'install -d -m 700 -o strimzi -g strimzi /home/strimzi/.ssh && " \
                   'install -m 600 -o strimzi -g strimzi /root/rootless_test.pub /home/strimzi/.ssh/authorized_keys && ' \
                   "restorecon -R /home/strimzi/.ssh'") do
    its('exit_status') { should eq 0 }
  end

  describe command('ssh -i /root/rootless_test -o BatchMode=yes -o StrictHostKeyChecking=no ' \
                   '-o UserKnownHostsFile=/dev/null strimzi@127.0.0.1 id') do
    its('exit_status') { should_not eq 0 }
  end

  describe command('journalctl -u sshd --no-pager') do
    its('stdout') { should match(/account strimzi has expired/) }
  end

  describe file('/etc/ssh/sshd_config') do
    its('content') { should_not match(/Match User strimzi/) }
  end

  describe file('/etc/subuid') do
    its('content') { should_not match(/^alfred:/) }
  end
end

control 'ibmz-ci-userns' do
  describe json('/etc/docker/daemon.json') do
    its('userns-remap') { should eq 'dockremap' }
  end

  describe command('docker info -f "{{.DockerRootDir}}"') do
    its('stdout') { should eq "/var/lib/docker/1000000.1000000\n" }
  end

  # Container root is an unused host id, and alfred keeps its own
  uid_map = /\A\s*0\s+1000000\s+10000\s+10000\s+10000\s+1\s+10001\s+1010001\s+55535\s*\z/
  run = 'docker run --rm -u 10000:10000 alpine cat /proc/self/uid_map'

  describe command("su -s /bin/sh -c '#{run}' alfred") do
    its('stdout') { should match(uid_map) }
  end

  # The Jenkins shape: what a job writes in the workspace, alfred can read and delete
  job = '/home/alfred/jenkins/workspace/userns'
  write = "docker run --rm -u 10000:10000 -v #{job}:#{job}:rw,z alpine sh -c \"echo hello > #{job}/f\""

  describe command("install -d -o alfred -g alfred #{job}") do
    its('exit_status') { should eq 0 }
  end

  describe command("su -s /bin/sh -c '#{write}' alfred") do
    its('exit_status') { should eq 0 }
  end

  describe file("#{job}/f") do
    its('uid') { should eq 10000 }
  end

  describe command("su -s /bin/sh -c 'cat #{job}/f && rm #{job}/f' alfred") do
    its('stdout') { should eq "hello\n" }
  end

  # An empty volume takes the image directory's owner and mode, so a job can write it under remap
  ccache = 'docker run --rm -u 10000:10000 -v ccache:/var/tmp alpine touch /var/tmp/f'

  describe command("su -s /bin/sh -c '#{ccache}' alfred") do
    its('exit_status') { should eq 0 }
  end

  # A job can still use setuid: su waits for a password with effective uid 0 inside the container
  setuid = "docker run --rm -u 10000:10000 almalinux:9 sh -c '(sleep 4 | su root -c id >/dev/null 2>&1) & " \
           "sleep 2; grep -h ^Uid /proc/[0-9]*/status'"

  describe command("su -s /bin/sh -c \"#{setuid}\" alfred") do
    its('stdout') { should match(/^Uid:\s+10000\s+0\s+0\s+0$/) }
  end

  # useradd re-sorts the id files; dockerd puts its own lines back before it starts
  describe command("sh -c 'userdel -r userns_sort_probe 2>/dev/null; useradd userns_sort_probe'") do
    its('exit_status') { should eq 0 }
  end

  describe command('/usr/local/sbin/osl-docker-userns-subids --remap-user=dockremap --passthrough-user=alfred ' \
                   '--base=1000000 --check') do
    its('exit_status') { should eq 1 }
  end

  describe command('env systemctl restart docker') do
    its('exit_status') { should eq 0 }
  end

  %w(/etc/subuid /etc/subgid).each do |f|
    describe command("grep ^dockremap: #{f}") do
      its('stdout') { should eq "dockremap:1000000:10000\ndockremap:10000:1\ndockremap:1010001:55535\n" }
    end
  end

  describe command("su -s /bin/sh -c '#{run}' alfred") do
    its('stdout') { should match(uid_map) }
  end
end

control 'ibmz-ci-userns-upgrade' do
  # A container that ran before the change got the converge's refusal
  describe file('/var/lib/docker_test_userns_busy') do
    its('content') { should match(/containerd namespace moby, so userns-remap cannot change/) }
  end
end

control 'ibmz-ci-userns-off' do
  describe file('/var/lib/docker_test_userns_busy') do
    its('content') { should match(/containerd namespace moby-1000000\.1000000, so userns-remap cannot change/) }
  end

  describe json('/etc/docker/daemon.json') do
    its('userns-remap') { should be_nil }
  end

  describe command('docker info -f "{{.DockerRootDir}}"') do
    its('stdout') { should eq "/var/lib/docker\n" }
  end

  %w(/etc/systemd/system/docker.service.d/userns.conf /usr/local/sbin/osl-docker-userns-subids).each do |f|
    describe file(f) do
      it { should_not exist }
    end
  end
end
