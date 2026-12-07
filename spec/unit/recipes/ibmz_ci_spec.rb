require_relative '../../spec_helper'

describe 'osl-docker::ibmz_ci' do
  ALL_RHEL.each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      cached(:chef_run) do
        ChefSpec::SoloRunner.new(p).converge(described_recipe)
      end

      include_context 'common_stubs'

      before do
        stub_command('docker volume inspect ccache').and_return(false)
      end

      it 'converges successfully' do
        expect { chef_run }.to_not raise_error
      end
      it do
        expect(chef_run).to create_docker_service('default').with(
          host: ['unix:///var/run/docker.sock']
        )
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
      context 'ccache volume already exists' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        before do
          stub_command('docker volume inspect ccache').and_return(true)
        end
        it do
          expect(chef_run).to_not run_execute('docker volume create --label preserve=true ccache')
        end
      end
    end
  end
end
