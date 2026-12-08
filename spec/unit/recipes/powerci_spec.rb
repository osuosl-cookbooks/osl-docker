require_relative '../../spec_helper'

describe 'osl-docker::powerci' do
  ALL_RHEL.each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      cached(:chef_run) do
        ChefSpec::SoloRunner.new(p.dup.merge(step_into: %w(osl-docker::default))).converge(described_recipe)
      end

      include_context 'common_stubs'

      before do
        stubs_for_resource('execute[docker volume create --label preserve=true ccache]') do |r|
          allow(r).to receive_shell_out('docker', 'volume', 'inspect', 'ccache', exitstatus: 1)
        end
        stub_search('node', 'roles:powerci_jenkins').and_return([{ ipaddress: '192.168.0.10' }])
      end

      it 'converges successfully' do
        expect { chef_run }.to_not raise_error
      end

      it do
        expect(chef_run).to accept_osl_firewall_docker('osl-docker').with(
          allowed_ipv4: %w(192.168.0.10),
          allowed_ipv6: [],
          osl_only: false
        )
      end

      it { expect(chef_run).to create_directory('/etc/osl-docker') }

      it do
        expect(chef_run).to create_file('/etc/osl-docker/api-expected').with(
          content: "# Managed by Chef! Changes will be overwritten.\n192.168.0.10\n"
        )
      end

      context 'no controller node found' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        before do
          stub_search('node', 'roles:powerci_jenkins').and_return([])
        end

        it do
          expect(chef_run).to accept_osl_firewall_docker('osl-docker').with(allowed_ipv4: [], osl_only: false)
        end

        it do
          expect(chef_run).to create_file('/etc/osl-docker/api-expected').with(
            content: "# Managed by Chef! Changes will be overwritten.\n"
          )
        end
      end

      it do
        expect(chef_run).to create_docker_service('default')
        expect(chef_run).to start_docker_service('default').with(
          host: ['unix:///var/run/docker.sock', 'tcp://0.0.0.0:2375']
        )
      end

      it do
        expect(chef_run).to create_cron('docker_prune_volumes').with(
          command: '/usr/bin/docker volume prune -f --filter label!=preserve=true > /dev/null'
        )
      end

      it do
        expect(chef_run).to create_cron('docker_prune_containers').with(
          command: '/usr/bin/docker container prune -f --filter until=4h > /dev/null'
        )
      end

      it do
        expect(chef_run).to create_cron('docker_prune_images').with(
          command: '/usr/bin/docker system prune -a -f --filter label!=preserve=true > /dev/null'
        )
      end

      it { expect(chef_run).to run_execute('docker volume create --label preserve=true ccache') }

      context 'ccache volume already exists' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        before do
          stubs_for_resource('execute[docker volume create --label preserve=true ccache]') do |r|
            allow(r).to receive_shell_out('docker', 'volume', 'inspect', 'ccache', exitstatus: 0)
          end
        end

        it { expect(chef_run).to_not run_execute('docker volume create --label preserve=true ccache') }
      end
    end
  end
end
