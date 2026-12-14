# The first converge runs with the gate off, so dockerd is up with no plugin; every later one turns it on.
# The record holds dockerd's start as the gate flips: a reload must leave it alone.
seen = '/var/lib/docker_test_authz_reload_seen'
record = '/var/lib/docker_test_reload_start'

if ::File.exist?(seen)
  unless ::File.exist?(record)
    start = Mixlib::ShellOut.new('systemctl', 'show', 'docker', '-p', 'MainPID', '-p', 'ActiveEnterTimestamp').run_command
    ::File.write(record, start.stdout)
  end
else
  node.override['osl-docker']['authz']['enabled'] = false
end

file seen
