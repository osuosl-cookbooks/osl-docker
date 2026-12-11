# The first converge runs with the plugin and every later one with the gate off, to prove the rollback path.
# The record holds dockerd's start as the gate flips: a reload must leave it alone.
seen = '/var/lib/docker_test_authz_seen'
record = '/var/lib/docker_test_dockerd_start'

if ::File.exist?(seen)
  node.override['osl-docker']['authz']['enabled'] = false
  unless ::File.exist?(record)
    start = Mixlib::ShellOut.new('systemctl', 'show', 'docker', '-p', 'MainPID', '-p', 'ActiveEnterTimestamp').run_command
    ::File.write(record, start.stdout)
  end
end

file seen
