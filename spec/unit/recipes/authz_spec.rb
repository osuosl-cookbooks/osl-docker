require_relative '../../spec_helper'

describe 'osl-docker::authz' do
  [ALMA_9, ALMA_10].each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      cached(:chef_run) do
        ChefSpec::SoloRunner.new(p) do |node|
          node.normal['osl-docker']['authz']['enabled'] = true
        end.converge(described_recipe)
      end

      include_context 'common_stubs'

      before do
        stubs_for_resource('execute[rpm --import https://ftp.osuosl.org/pub/osl/repos/yum/RPM-GPG-KEY-osuosl-2024]') do |r|
          allow(r).to receive_shell_out('rpm', '-q', 'gpg-pubkey-7a5492aa', exitstatus: 1)
        end
      end

      it 'converges successfully' do
        expect { chef_run }.to_not raise_error
      end
      it { is_expected.to include_recipe('yum-osuosl') }
      it do
        is_expected.to run_execute('rpm --import https://ftp.osuosl.org/pub/osl/repos/yum/RPM-GPG-KEY-osuosl-2024')
      end
      it { is_expected.to_not create_yum_repository('osl-docker-authz-staging') }
      it { is_expected.to upgrade_package('osl-docker-authz') }
      it { is_expected.to enable_systemd_unit('osl-docker-authz.socket') }
      it { is_expected.to start_systemd_unit('osl-docker-authz.socket') }
      it do
        is_expected.to create_cookbook_file('/usr/local/sbin/osl-docker-authz-metrics.rb').with(
          source: 'authz/osl-docker-authz-metrics.rb',
          mode: '0750'
        )
      end
      it { is_expected.to create_systemd_unit('osl-docker-authz-metrics.service') }
      it do
        is_expected.to create_systemd_unit('osl-docker-authz-metrics.timer').with(
          content: /OnCalendar=minutely/
        )
      end
      it { is_expected.to enable_systemd_unit('osl-docker-authz-metrics.timer') }
      it { is_expected.to start_systemd_unit('osl-docker-authz-metrics.timer') }
      it do
        is_expected.to create_osl_systemd_unit_drop_in('osl-authz').with(
          unit_name: 'docker.service',
          content: "[Unit]\nWants=osl-docker-authz.socket\nAfter=osl-docker-authz.socket\n"
        )
      end
      it { expect(chef_run.node['osl-docker']['daemon']['authorization-plugins']).to eq %w(osl-authz) }

      context 'rpm key already imported' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['authz']['enabled'] = true
          end.converge(described_recipe)
        end
        before do
          stubs_for_resource('execute[rpm --import https://ftp.osuosl.org/pub/osl/repos/yum/RPM-GPG-KEY-osuosl-2024]') do |r|
            allow(r).to receive_shell_out('rpm', '-q', 'gpg-pubkey-7a5492aa', exitstatus: 0)
          end
        end
        it do
          is_expected.to_not run_execute('rpm --import https://ftp.osuosl.org/pub/osl/repos/yum/RPM-GPG-KEY-osuosl-2024')
        end
      end

      context 'kitchen staging repo' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['authz']['enabled'] = true
            node.normal['osl-docker']['authz']['repo_baseurl'] = 'https://example.com/testing/$basearch'
          end.converge(described_recipe)
        end
        it do
          is_expected.to create_yum_repository('osl-docker-authz-staging').with(
            baseurl: 'https://example.com/testing/$basearch',
            gpgcheck: true
          )
        end
      end

      context 'gate off' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end
        it { is_expected.to delete_osl_systemd_unit_drop_in('osl-authz').with(unit_name: 'docker.service') }
        it { is_expected.to_not upgrade_package('osl-docker-authz') }
        it { is_expected.to stop_systemd_unit('osl-docker-authz-metrics.timer') }
        it { is_expected.to disable_systemd_unit('osl-docker-authz-metrics.timer') }
        it { is_expected.to delete_systemd_unit('osl-docker-authz-metrics.timer') }
        it { is_expected.to delete_systemd_unit('osl-docker-authz-metrics.service') }
        it { is_expected.to delete_file('/usr/local/sbin/osl-docker-authz-metrics.rb') }
        it { is_expected.to delete_file('/var/lib/node_exporter/osl_docker_authz.prom') }
        it { is_expected.to_not create_cookbook_file('/usr/local/sbin/osl-docker-authz-metrics.rb') }
        it { expect(chef_run.node['osl-docker']['daemon']).to_not have_key('authorization-plugins') }
      end
    end
  end
end
