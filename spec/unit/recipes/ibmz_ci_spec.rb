require_relative '../../spec_helper'

describe 'osl-docker::ibmz_ci' do
  ALL_RHEL.each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      cached(:chef_run) do
        ChefSpec::SoloRunner.new(p).converge(described_recipe)
      end

      include_context 'common_stubs'

      before do
        allow(Etc).to receive(:getpwnam).and_call_original
        allow(Etc).to receive(:getpwnam).with('alfred').and_return(double('passwd'))
        stubs_for_resource('execute[docker volume create --label preserve=true ccache]') do |r|
          allow(r).to receive_shell_out('docker', 'volume', 'inspect', 'ccache', exitstatus: 1)
        end
        %w(ruby_block[docker_authz_reload] ruby_block[docker_authz_enforced]).each do |r_name|
          stubs_for_resource(r_name) do |r|
            allow(r).to receive_shell_out('systemctl', 'is-active', '--quiet', 'docker', exitstatus: 3)
          end
        end
        stubs_for_resource('execute[rpm --import https://ftp.osuosl.org/pub/osl/repos/yum/RPM-GPG-KEY-osuosl-2024]') do |r|
          allow(r).to receive_shell_out('rpm', '-q', 'gpg-pubkey-7a5492aa', exitstatus: 1)
        end if p[:version].to_i >= 9
      end

      before do
        stubs_for_resource('ruby_block[docker_userns_drain_check]') do |r|
          allow(r).to receive_shell_out('ctr', 'namespaces', 'ls', '-q', stdout: '')
        end
        %w(ruby_block[docker_userns_restart] ruby_block[docker_userns_enforced]).each do |r_name|
          stubs_for_resource(r_name) do |r|
            allow(r).to receive_shell_out('docker', 'info', '-f', '{{.DockerRootDir}}', stdout: "/var/lib/docker\n")
          end
        end
      end

      it 'converges successfully' do
        expect { chef_run }.to_not raise_error
      end
      it do
        expect(chef_run).to create_docker_service('default').with(
          host: ['unix:///var/run/docker.sock']
        )
      end
      it { expect(chef_run).to include_recipe('osl-docker::authz') }
      it { expect(chef_run).to include_recipe('osl-docker::userns_remap') }
      it { expect(chef_run).to_not run_ruby_block('docker_userns_restart') }
      it { expect(chef_run).to_not run_ruby_block('docker_userns_enforced') }
      it { expect(chef_run).to_not run_execute('order docker userns ids after rootless') }
      it { expect(chef_run).to include_recipe('osl-docker::rootless') }
      it { expect(chef_run).to_not create_user('strimzi') }
      it { expect(chef_run).to_not enable_mount('/proc') }
      it { expect(chef_run.ruby_block('docker_authz_reload')).to_not notify('systemd_unit[docker.service]') }
      it { expect(chef_run).to_not run_ruby_block('docker_authz_enforced') }
      it 'orders the reload backstop and the enforcement check after docker_service' do
        names = chef_run.resource_collection.all_resources.map(&:to_s)
        expect(names.index('docker_service[default]')).to be < names.index('ruby_block[docker_authz_reload]')
        expect(names.index('ruby_block[docker_authz_reload]')).to be < names.index('ruby_block[docker_authz_enforced]')
      end
      it { expect(chef_run).to upgrade_package('osl-docker-authz') }
      it { expect(chef_run).to render_file('/etc/docker/daemon.json').with_content(/"authorization-plugins": \[\s*"osl-authz"\s*\]/) }
      it 'starts the plugin socket before it writes daemon.json' do
        names = chef_run.resource_collection.all_resources.map(&:to_s)
        expect(names.index('systemd_unit[osl-docker-authz.socket]')).to be < names.index('template[/etc/docker/daemon.json]')
      end
      it do
        expect(chef_run).to accept_osl_firewall_docker('osl-docker').with(
          allowed_ipv4: [],
          allowed_ipv6: [],
          osl_only: false
        )
      end
      it { expect(chef_run).to remove_osl_shell_environment('DOCKER_HOST') }
      it do
        expect(chef_run).to create_cron('docker_prune_volumes')
          .with(
            command: '/usr/bin/docker volume prune -f --filter label!=preserve=true > /dev/null'
          )
      end
      it do
        expect(chef_run).to create_cron('docker_prune_containers')
          .with(
            command: '/usr/bin/docker container prune -f --filter until=4h > /dev/null'
          )
      end
      it do
        expect(chef_run).to create_cron('docker_prune_images')
          .with(
            command: '/usr/bin/docker system prune -a -f --filter label!=preserve=true > /dev/null'
          )
      end
      it do
        expect(chef_run).to run_execute('docker volume create --label preserve=true ccache')
      end
      it do
        expect(chef_run).to create_group('docker').with(members: %w(alfred), append: true)
      end
      context 'userns-remap turned on, on a running dockerd' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['userns_remap']['enabled'] = true
            node.run_state['osl_docker_daemon_plan'] = { restart: true, reload: false, authz: false, userns: true }
          end.converge(described_recipe)
        end

        command = '/usr/local/sbin/osl-docker-userns-subids --remap-user=dockremap --passthrough-user=alfred ' \
                  '--base=1000000'

        before do
          ['execute[order docker userns ids]', 'execute[order docker userns ids after rootless]'].each do |r_name|
            stubs_for_resource(r_name) do |r|
              allow(r).to receive_shell_out("#{command} --check", exitstatus: 1)
            end
          end
          stubs_for_resource('ruby_block[docker_userns_enforced]') do |r|
            allow(r).to receive_shell_out('docker', 'info', '-f', '{{.DockerRootDir}}',
                                          stdout: "/var/lib/docker/1000000.1000000\n")
          end
        end

        it do
          expect(chef_run.ruby_block('docker_userns_restart')).to \
            notify('docker_service[default]').to(:restart).immediately
        end
        it { expect(chef_run).to run_ruby_block('docker_userns_restart') }
        it { expect(chef_run).to_not run_ruby_block('docker_userns_enforced') }
        it { expect(chef_run).to run_execute('order docker userns ids after rootless') }
        it 'clears the restart flag so the authz checks run in this converge' do
          block = chef_run.ruby_block('docker_userns_restart').block
          # A ruby_block's block shells out from the recipe, not the resource
          allow(block.binding.receiver).to receive(:shell_out).with('ctr', 'namespaces', 'ls', '-q')
                                                              .and_return(double(stdout: '', exitstatus: 0))
          block.call
          expect(chef_run.node.run_state['osl_docker_daemon_plan'][:restart]).to be false
        end
        it 'restarts before the authz checks and the ccache volume' do
          names = chef_run.resource_collection.all_resources.map(&:to_s)
          expect(names.index('docker_service[default]')).to be < names.index('ruby_block[docker_userns_restart]')
          expect(names.index('ruby_block[docker_userns_enforced]')).to \
            be < names.index('ruby_block[docker_authz_reload]')
          expect(names.index('ruby_block[docker_userns_enforced]')).to \
            be < names.index('execute[docker volume create --label preserve=true ccache]')
        end
        context 'a container starts before the restart' do
          # Its own run: the example above clears the flag on the shared node
          cached(:chef_run) do
            ChefSpec::SoloRunner.new(p) do |node|
              node.normal['osl-docker']['userns_remap']['enabled'] = true
              node.run_state['osl_docker_daemon_plan'] = { restart: true, reload: false, authz: false, userns: true }
            end.converge(described_recipe)
          end

          it 'fails and leaves the restart queued' do
            block = chef_run.ruby_block('docker_userns_restart').block
            recipe = block.binding.receiver
            allow(recipe).to receive(:shell_out).with('ctr', 'namespaces', 'ls', '-q')
                                                .and_return(double(stdout: "moby\n", exitstatus: 0))
            allow(recipe).to receive(:shell_out!).with('ctr', '-n', 'moby', 'tasks', 'ls', '-q')
                                                 .and_return(double(stdout: "abc123\n", exitstatus: 0))
            expect { block.call }.to raise_error(RuntimeError, /daemon.json already holds the change/)
            expect(chef_run.node.run_state['osl_docker_daemon_plan'][:restart]).to be true
          end
        end
      end
      context 'the daemon does not run as configured' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        before do
          %w(ruby_block[docker_userns_restart] ruby_block[docker_userns_enforced]).each do |r_name|
            stubs_for_resource(r_name) do |r|
              allow(r).to receive_shell_out('docker', 'info', '-f', '{{.DockerRootDir}}',
                                            stdout: "/var/lib/docker/1000000.1000000\n")
            end
          end
        end
        it { expect(chef_run).to run_ruby_block('docker_userns_restart') }
        it { expect(chef_run).to run_ruby_block('docker_userns_enforced') }
      end
      context 'alfred does not exist' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        before do
          allow(Etc).to receive(:getpwnam).with('alfred').and_raise(ArgumentError)
        end
        it { expect(chef_run).to_not create_group('docker') }
      end
      context 'ccache volume already exists' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        before do
          stubs_for_resource('execute[docker volume create --label preserve=true ccache]') do |r|
            allow(r).to receive_shell_out('docker', 'volume', 'inspect', 'ccache', exitstatus: 0)
          end
        end
        it do
          expect(chef_run).to_not run_execute('docker volume create --label preserve=true ccache')
        end
      end
      context 'dockerd is active but allows a privileged create' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        before do
          # osl_docker_authz_enforcing? waits 10 s; a fake clock that sleep advances keeps the spec fast
          now = Time.now
          allow(Time).to receive(:now) { now }
          allow_any_instance_of(Chef::Resource::RubyBlock).to receive(:sleep) { |_, secs| now += secs }
          %w(ruby_block[docker_authz_reload] ruby_block[docker_authz_enforced]).each do |r_name|
            stubs_for_resource(r_name) do |r|
              allow(r).to receive_shell_out('systemctl', 'is-active', '--quiet', 'docker', exitstatus: 0)
            end
          end
          plugin = double('plugin socket', write: nil, read: 'HTTP/1.0 200 OK {"Implements": ["authz"]}')
          allow(UNIXSocket).to receive(:open).and_call_original
          allow(UNIXSocket).to receive(:open).with('/run/osl-docker-authz/authz.sock').and_yield(plugin)
          allow(UNIXSocket).to receive(:open).with('/var/run/docker.sock').and_raise(Errno::ENOENT)
        end
        it { expect(chef_run).to run_ruby_block('docker_authz_reload') }
        it { expect(chef_run).to run_ruby_block('docker_authz_enforced') }
        context 'the plugin does not answer' do
          cached(:chef_run) do
            ChefSpec::SoloRunner.new(p).converge(described_recipe)
          end
          before do
            allow(UNIXSocket).to receive(:open).with('/run/osl-docker-authz/authz.sock').and_raise(Errno::ENOENT)
          end
          it { expect(chef_run).to_not run_ruby_block('docker_authz_reload') }
          it { expect(chef_run).to run_ruby_block('docker_authz_enforced') }
        end
        context 'a restart is already queued' do
          cached(:chef_run) do
            ChefSpec::SoloRunner.new(p) do |node|
              node.run_state['osl_docker_daemon_plan'] = { restart: true, reload: false, authz: true }
            end.converge(described_recipe)
          end
          it { expect(chef_run).to_not run_ruby_block('docker_authz_reload') }
          it { expect(chef_run).to_not run_ruby_block('docker_authz_enforced') }
        end
      end
    end
  end
end
