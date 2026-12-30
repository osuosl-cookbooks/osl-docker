# The first converge runs with userns-remap off and every later one with it on, as an existing host does. The
# record shows the refusal would see a container running under the old mapping.
seen = '/var/lib/docker_test_userns_upgrade_seen'
record = '/var/lib/docker_test_userns_busy'

if ::File.exist?(seen)
  node.default['osl-docker']['userns_remap']['enabled'] = true

  ruby_block 'record a container running under the old mapping' do
    block do
      shell_out!('docker', 'run', '-d', '--name', 'userns_probe', '-u', '10000:10000', 'alpine', 'sleep', '600')
      begin
        osl_docker_assert_drained
        ::File.write(record, "not refused\n")
      rescue RuntimeError => e
        ::File.write(record, "#{e.message}\n")
      ensure
        shell_out!('docker', 'rm', '-f', 'userns_probe')
      end
    end
    not_if { ::File.exist?(record) }
  end
end

file seen
