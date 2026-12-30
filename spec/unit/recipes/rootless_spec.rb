require_relative '../../spec_helper'

describe 'osl-docker::rootless' do
  ALL_RHEL.each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      context 'gate off on a host that never had it' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end

        before do
          allow(Etc).to receive(:getpwnam).and_call_original
          allow(Etc).to receive(:getpwnam).with('strimzi').and_raise(ArgumentError)
        end

        it { expect(chef_run.resource_collection.all_resources).to be_empty }
      end

      context 'gate on' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['rootless']['enabled'] = true
            node.normal['osl-docker']['rootless']['public_key'] = 'ssh-ed25519 AAAAtest jenkins'
          end.converge(described_recipe)
        end

        before do
          allow(Etc).to receive(:getpwnam).and_call_original
          %w(nrpe polkitd prometheus).each { |u| allow(Etc).to receive(:getpwnam).with(u).and_return(double('passwd')) }
          allow(Etc).to receive(:getpwnam).with('nagios').and_raise(ArgumentError)
          allow(File).to receive(:exist?).and_call_original
          allow(File).to receive(:foreach).and_call_original
          allow(File).to receive(:socket?).and_call_original
          %w(/etc/subuid /etc/subgid).each do |f|
            allow(File).to receive(:exist?).with(f).and_return(true)
            allow(File).to receive(:foreach).with(f)
                                            .and_return(["alfred:100000:65536\n", "strimzi:165536:65536\n"].each)
          end
          allow(File).to receive(:exist?).with('/usr/lib/systemd/system/polkit.service').and_return(true)
          allow(File).to receive(:exist?).with('/usr/lib/systemd/system/nrpe.service').and_return(false)
          allow(File).to receive(:exist?).with('/etc/systemd/system/polkit.service').and_return(false)
          allow(File).to receive(:exist?).with('/etc/systemd/system/nrpe.service').and_return(false)
          allow(File).to receive(:exist?).with('/etc/systemd/system/node_exporter.service').and_return(true)
          allow(File).to receive(:foreach).with('/proc/mounts')
                                          .and_return(["proc /proc proc rw,relatime 0 0\n"].each)
          allow(File).to receive(:foreach).with('/etc/shadow')
                                          .and_return(["strimzi:!!:20000:0:99999:7:::\n"].each)
          allow(File).to receive(:socket?).with('/run/user/10010/bus').and_return(false)
          allow_any_instance_of(Chef::Resource::Execute).to receive(:shell_out)
            .with('systemctl', '--user', '-M', 'strimzi@', 'is-active', '--quiet', 'docker-rootless.service')
            .and_return(double(exitstatus: 3))
        end

        it { expect(chef_run).to install_package('docker-ce-rootless-extras, slirp4netns') }
        it do
          expect(chef_run).to create_group('procview').with(gid: 10011, members: %w(nrpe polkitd prometheus), append: true)
        end
        it do
          expect(chef_run).to create_osl_systemd_unit_drop_in('procview')
            .with(unit_name: 'systemd-logind.service', content: { 'Service' => { 'SupplementaryGroups' => 'procview' } })
        end
        it { expect(chef_run).to enable_mount('/proc').with(options: %w(defaults hidepid=2 gid=10011)) }
        it { expect(chef_run).to run_execute('mount -o remount,hidepid=2,gid=10011 /proc') }
        it { expect(chef_run).to create_user('strimzi').with(uid: 10010, shell: '/bin/bash') }
        it do
          %w(/etc/subuid /etc/subgid).each do |f|
            expect(chef_run).to create_file(f).with_content("strimzi:165536:65536\n")
          end
        end
        it do
          expect(chef_run.node['openssh']['server']['match']['User strimzi'])
            .to eq('authorized_keys_file' => '/etc/ssh/authorized_keys.d/strimzi')
        end
        it do
          expect(chef_run).to create_file('/etc/ssh/authorized_keys.d/strimzi')
            .with_content("# Managed by Chef! Changes will be overwritten.\nssh-ed25519 AAAAtest jenkins\n")
        end
        it do
          expect(chef_run).to create_osl_systemd_unit_drop_in('delegate')
            .with(
              unit_name: 'user@10010.service',
              content: {
                'Service' => { 'Delegate' => 'cpu cpuset io memory pids', 'SupplementaryGroups' => 'procview' },
              }
            )
          expect(chef_run.osl_systemd_unit_drop_in('delegate'))
            .to notify('execute[restart rootless user manager]').to(:run).immediately
        end
        it do
          expect(chef_run).to create_osl_systemd_unit_drop_in('limits').with(
            unit_name: 'user-10010.slice',
            content: { 'Slice' => { 'CPUQuota' => '200%', 'MemoryMax' => '16G' } }
          )
        end
        it 'publishes ports on loopback only, with the main daemon mirror' do
          config = JSON.parse(chef_run.file('/etc/docker-rootless/strimzi.json').content)
          expect(config['ip']).to eq '127.0.0.1'
          expect(config.dig('default-network-opts', 'bridge', 'com.docker.network.bridge.host_binding_ipv4'))
            .to eq '127.0.0.1'
          expect(config['registry-mirrors']).to eq %w(https://registry.osuosl.org)
          expect(config.keys).to_not include('metrics-addr', 'authorization-plugins')
        end
        it do
          expect(chef_run.file('/etc/docker-rootless/strimzi.json'))
            .to notify('execute[restart rootless docker]').to(:run).delayed
        end
        it { expect(chef_run).to run_execute('loginctl enable-linger strimzi') }
        it { expect(chef_run).to_not run_execute('chage -E -1 strimzi') }
        it { expect(chef_run).to start_service('user@10010.service').with(timeout: 60, ignore_failure: true) }
        it { expect(chef_run).to run_ruby_block('wait for the rootless user manager') }
        it do
          expect(chef_run).to create_file('/etc/systemd/user/docker-rootless.service')
            .with_content(%r{^ExecStart=/usr/bin/dockerd-rootless.sh --config-file=/etc/docker-rootless/strimzi.json$})
          unit = chef_run.file('/etc/systemd/user/docker-rootless.service')
          expect(unit).to notify('execute[reload rootless user units]').to(:run).immediately
          expect(unit).to notify('execute[restart rootless docker]').to(:run).delayed
        end
        it { expect(chef_run).to create_directory('/etc/systemd/user/default.target.wants') }
        it do
          expect(chef_run).to create_link('/etc/systemd/user/default.target.wants/docker-rootless.service')
            .with(to: '/etc/systemd/user/docker-rootless.service')
        end
        it do
          expect(chef_run).to run_execute('start rootless docker').with(
            command: 'systemctl --user -M strimzi@ start docker-rootless.service',
            timeout: 120,
            ignore_failure: true
          )
        end
        it do
          expect(chef_run).to create_cron('docker_rootless_prune').with(
            user: 'strimzi',
            command: 'DOCKER_HOST=unix:///run/user/10010/docker.sock ' \
                     '/usr/local/sbin/osl-docker-rootless-prune > /dev/null'
          )
        end
        it { expect(chef_run).to create_cron('docker_rootless_prune_images').with(user: 'strimzi') }
        it { expect(chef_run).to create_cookbook_file('/usr/local/sbin/osl-docker-rootless-metrics.rb') }
        it { expect(chef_run).to start_systemd_unit('osl-docker-rootless-metrics.timer') }
      end

      context 'gate on with the daemon already running' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['rootless']['enabled'] = true
          end.converge(described_recipe)
        end

        before do
          allow(Etc).to receive(:getpwnam).and_call_original
          allow(File).to receive(:foreach).and_call_original
          allow(File).to receive(:foreach).with('/etc/shadow')
                                          .and_return(["strimzi:!!:20000:0:99999:7::0:\n"].each)
          allow_any_instance_of(Chef::Resource::Execute).to receive(:shell_out)
            .with('systemctl', '--user', '-M', 'strimzi@', 'is-active', '--quiet', 'docker-rootless.service')
            .and_return(double(exitstatus: 0))
        end

        it { expect(chef_run).to run_execute('chage -E -1 strimzi') }

        it { expect(chef_run).to_not run_execute('start rootless docker') }
      end

      context 'gate off where it was on' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end

        before do
          allow(Etc).to receive(:getpwnam).and_call_original
          allow(Etc).to receive(:getpwnam).with('strimzi').and_return(double('passwd'))
          allow(File).to receive(:exist?).and_call_original
          allow(File).to receive(:foreach).and_call_original
          allow(File).to receive(:socket?).and_call_original
          allow(File).to receive(:exist?).with('/var/spool/cron/strimzi').and_return(true)
          allow(File).to receive(:exist?).with('/var/lib/systemd/linger/strimzi').and_return(true)
          allow(File).to receive(:foreach).with('/etc/shadow')
                                          .and_return(["strimzi:!!:20000:0:99999:7:::\n"].each)
          allow_any_instance_of(Chef::Resource::Execute).to receive(:shell_out)
            .with('loginctl', 'show-user', 'strimzi').and_return(double(exitstatus: 0))
          allow_any_instance_of(Chef::Resource::Execute).to receive(:shell_out)
            .with('pgrep', '-u', 'strimzi').and_return(double(exitstatus: 0))
          allow(File).to receive(:foreach).with('/proc/mounts')
                                          .and_return(["proc /proc proc rw,gid=10011,hidepid=invisible 0 0\n"].each)
        end

        it { expect(chef_run).to run_execute('mount -o remount,hidepid=0,gid=0 /proc') }
        it { expect(chef_run).to disable_mount('/proc') }
        it { expect(chef_run).to run_execute('chage -E 0 strimzi') }
        it { expect(chef_run).to run_execute('crontab -r -u strimzi') }
        it { expect(chef_run).to run_execute('loginctl terminate-user strimzi') }
        it { expect(chef_run).to run_execute('pkill -KILL -u strimzi') }
        it { expect(chef_run).to delete_link('/etc/systemd/user/default.target.wants/docker-rootless.service') }
        it { expect(chef_run).to delete_file('/etc/systemd/user/docker-rootless.service') }
        it { expect(chef_run).to run_execute('loginctl disable-linger strimzi') }
        it do
          %w(procview delegate limits).each do |d|
            expect(chef_run).to delete_osl_systemd_unit_drop_in(d)
          end
        end
        it { expect(chef_run).to delete_file('/etc/ssh/authorized_keys.d/strimzi') }
        it { expect(chef_run).to delete_file('/var/lib/node_exporter/osl_docker_rootless.prom') }
        it { expect(chef_run).to_not create_user('strimzi') }
        it { expect(chef_run).to_not remove_user('strimzi') }
      end
    end
  end
end
