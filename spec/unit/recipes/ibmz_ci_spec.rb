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

      it 'converges successfully' do
        expect { chef_run }.to_not raise_error
      end
      it do
        expect(chef_run).to create_docker_service('default').with(
          host: ['unix:///var/run/docker.sock']
        )
      end
      it { expect(chef_run).to include_recipe('osl-docker::authz') }
      it { expect(chef_run.ruby_block('docker_authz_reload')).to notify('systemd_unit[docker.service]').to(:reload).immediately }
      it { expect(chef_run).to_not run_ruby_block('docker_authz_enforced') }
      it 'checks enforcement after docker_service and before anything else can start jobs' do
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
    end
  end
end
