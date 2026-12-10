require_relative '../../spec_helper'

describe 'osl-docker::default' do
  ALL_PLATFORMS.each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      cached(:chef_run) do
        ChefSpec::SoloRunner.new(p).converge(described_recipe)
      end

      include_context 'common_stubs'

      let(:accept_ra) { "1\n" }

      before do
        allow(File).to receive(:exist?).and_call_original
        allow(File).to receive(:exist?).with('/proc/sys/net/ipv6/conf/eth0/accept_ra').and_return(true)
        allow(File).to receive(:read).and_call_original
        allow(File).to receive(:read).with('/proc/sys/net/ipv6/conf/eth0/accept_ra').and_return(accept_ra)
      end

      it 'converges successfully' do
        expect { chef_run }.to_not raise_error
      end

      it { is_expected.to create_if_missing_file('/etc/sysctl.conf') }
      it { is_expected.to apply_sysctl('net/ipv6/conf/eth0/accept_ra').with(value: '2') }

      context 'accept_ra already 2' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end

        let(:accept_ra) { "2\n" }

        it { is_expected.to apply_sysctl('net/ipv6/conf/eth0/accept_ra').with(value: '2') }
      end

      context 'NetworkManager handles RAs' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end

        let(:accept_ra) { "0\n" }

        it { is_expected.to_not apply_sysctl('net/ipv6/conf/eth0/accept_ra') }
      end

      context 'ipv6_accept_ra disabled' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['ipv6_accept_ra'] = false
          end.converge(described_recipe)
        end

        it { is_expected.to_not apply_sysctl('net/ipv6/conf/eth0/accept_ra') }
        it { is_expected.to remove_sysctl('net/ipv6/conf/eth0/accept_ra') }
      end

      context 'no default interface' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.automatic['network']['default_interface'] = nil
          end.converge(described_recipe)
        end

        it { is_expected.to_not apply_sysctl('net/ipv6/conf/eth0/accept_ra') }
      end

      it { expect(chef_run).to accept_osl_firewall_docker('osl-docker') }

      it do
        expect(chef_run).to accept_osl_firewall_port('docker_exporter').with(
          service_name: 'prometheus',
          ports: %w(9323)
        )
      end

      it { is_expected.to_not create_yum_repository 'docker' }
      it { expect(chef_run).to create_directory('/etc/docker') }

      it do
        expect(chef_run).to create_template('/etc/docker/daemon.json').with(
          variables: {
            config: {
              'metrics-addr' => '0.0.0.0:9323',
              'experimental' => true,
              'ip6tables' => true,
              'dns' => %w(140.211.166.130 140.211.166.131 216.165.191.54),
              'log-opts' => {
                'max-size' => '100m',
                'max-file' => '10',
              },
              'registry-mirrors' => %w(https://registry.osuosl.org),
            },
          }
        )
      end
      it { expect(chef_run.template('/etc/docker/daemon.json')).to notify('ruby_block[daemon_json_plan]').to(:run).immediately }
      it { expect(chef_run.ruby_block('daemon_json_plan')).to notify('systemd_unit[docker.service]').to(:reload).immediately }
      it { expect(chef_run.ruby_block('daemon_json_plan')).to notify('ruby_block[daemon_json_restart]').to(:run).immediately }
      it { expect(chef_run.ruby_block('daemon_json_restart')).to notify('docker_service[default]').to(:restart) }
      it { expect(chef_run).to_not render_file('/etc/docker/daemon.json').with_content(/authorization-plugins/) }

      # Debian's package starts dockerd on install, so the config must be in place first
      it 'writes daemon.json before docker_service installs Docker' do
        names = chef_run.resource_collection.all_resources.map(&:to_s)
        expect(names.index('template[/etc/docker/daemon.json]')).to be < names.index('docker_service[default]')
      end

      it { expect(chef_run).to_not create_directory('/etc/docker/ssl') }
      it { expect(chef_run).to_not create_certificate_manage('server-fauxhai-local') }
      it { expect(chef_run).to_not create_certificate_manage('client-fauxhai-local') }
      it { expect(chef_run).to_not add_osl_shell_environment('DOCKER_TLS_VERIFY') }
      it { expect(chef_run).to_not add_osl_shell_environment('DOCKER_CERT_PATH') }
      it { expect(chef_run).to_not add_osl_shell_environment('DOCKER_HOST') }
      it { expect(chef_run).to remove_osl_shell_environment('DOCKER_HOST') }

      it do
        expect(chef_run).to create_docker_service('default').with(
          setup_docker_repo: true,
          package_name: 'docker-ce',
          service_manager: 'auto',
          host: %w(unix:///var/run/docker.sock),
          misc_opts: '--live-restore'
        )
      end

      context 'riscv64' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.automatic['kernel']['machine'] = 'riscv64'
          end.converge(described_recipe)
        end
        case p
        when ALL_DEBIAN *
          dockerd_path =
            if p[:platform] == 'debian'
              '/usr/sbin/dockerd'
            else
              '/usr/bin/dockerd'
            end

          it do
            expect(chef_run).to create_docker_service('default').with(
              setup_docker_repo: false,
              package_name: 'docker.io',
              service_manager: 'none',
              host: %w(unix:///var/run/docker.sock),
              misc_opts: '--live-restore'
            )
          end
          it do
            expect(chef_run).to create_osl_systemd_unit_drop_in('misc-opts').with(
              unit_name: 'docker.service',
              content: <<~EOC
                [Service]
                ExecStart=
                ExecStart=#{dockerd_path} -H fd:// --containerd=/run/containerd/containerd.sock --live-restore
              EOC
            )
          end
          it do
            expect(chef_run).to create_osl_systemd_unit_drop_in('ldap').with(
              unit_name: 'docker.service',
              content: <<~EOC
                [Unit]
                After=
                After=network-online.target docker.socket firewalld.service containerd.service sssd.service
                After=iptables.service ip6tables.service
              EOC
            )
          end
          it do
            is_expected.to run_execute('remove_docker_transient_input_reject').with(
              command: 'iptables -D INPUT -j REJECT --reject-with icmp-host-prohibited'
            )
          end
        end
      end

      context 'ppc64le' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.automatic['kernel']['machine'] = 'ppc64le'
          end.converge(described_recipe)
        end

        case p
        when ALMA_8
          it { is_expected.to delete_osl_systemd_unit_drop_in 'misc-opts' }
          it do
            expect(chef_run).to create_docker_service('default').with(
              setup_docker_repo: false,
              package_name: 'docker-ce',
              service_manager: 'none',
              host: %w(unix:///var/run/docker.sock),
              misc_opts: '--live-restore'
            )
          end

          it do
            is_expected.to create_yum_repository('docker').with(
              baseurl: 'https://ftp.osuosl.org/pub/osl/repos/yum/$releasever/docker-stable/$basearch',
              gpgkey: 'https://ftp.osuosl.org/pub/osl/repos/yum/RPM-GPG-KEY-osuosl',
              description: 'Docker Stable repository',
              gpgcheck: true,
              enabled: true
            )
          end
        when ALMA_9, ALMA_10
          it { is_expected.to delete_osl_systemd_unit_drop_in 'misc-opts' }
          it do
            expect(chef_run).to create_docker_service('default').with(
              setup_docker_repo: false,
              package_name: 'docker-ce',
              service_manager: 'none',
              host: %w(unix:///var/run/docker.sock),
              misc_opts: '--live-restore'
            )
          end

          it do
            is_expected.to create_yum_repository('docker').with(
              baseurl: 'https://ftp.osuosl.org/pub/osl/repos/yum/$releasever/docker-stable/$basearch',
              gpgkey: 'https://ftp.osuosl.org/pub/osl/repos/yum/RPM-GPG-KEY-osuosl-2024',
              description: 'Docker Stable repository',
              gpgcheck: true,
              enabled: true
            )
          end
        else
          it { is_expected.to_not create_yum_repository 'docker' }
        end
      end

      context 's390x' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.automatic['kernel']['machine'] = 's390x'
          end.converge(described_recipe)
        end

        case p
        when *ALL_RHEL
          it do
            expect(chef_run).to create_docker_service('default').with(
              setup_docker_repo: false,
              package_name: 'docker-ce',
              service_manager: 'auto',
              host: %w(unix:///var/run/docker.sock),
              misc_opts: '--live-restore'
            )
          end

          it do
            is_expected.to create_yum_repository('docker').with(
              baseurl: 'https://download.docker.com/linux/rhel/$releasever/$basearch/stable',
              gpgkey: 'https://download.docker.com/linux/rhel/gpg',
              description: 'Docker Stable repository',
              gpgcheck: true,
              enabled: true
            )
          end

          it { is_expected.to remove_package 'buildah, podman' }
        else
          it { is_expected.to_not create_yum_repository 'docker' }
          it { is_expected.to_not remove_package 'buildah, podman' }

          it do
            expect(chef_run).to create_docker_service('default').with(
              setup_docker_repo: true,
              package_name: 'docker-ce',
              service_manager: 'auto'
            )
          end
        end
      end

      it do
        expect(chef_run).to create_cron('docker_prune_volumes').with(
          minute: '15',
          command: '/usr/bin/docker volume prune -f  > /dev/null'
        )
      end
      it do
        expect(chef_run).to create_cron('docker_prune_containers').with(
          minute: '20',
          command: '/usr/bin/docker container prune -f --filter until=4h > /dev/null'
        )
      end
      it do
        expect(chef_run).to create_cron('docker_prune_images').with(
          minute: '45',
          hour: '2',
          weekday: '0',
          command: '/usr/bin/docker system prune -a -f  > /dev/null'
        )
      end

      context 'with an age limit on the image prune' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['prune']['until'] = '168h'
            node.normal['osl-docker']['prune']['volume_filter'] = %w(label!=preserve=true)
          end.converge(described_recipe)
        end

        it do
          expect(chef_run).to create_cron('docker_prune_images').with(
            command: '/usr/bin/docker system prune -a -f --filter label!=preserve=true --filter until=168h > /dev/null'
          )
        end

        # docker volume prune rejects an until filter
        it do
          expect(chef_run).to create_cron('docker_prune_volumes').with(
            command: '/usr/bin/docker volume prune -f --filter label!=preserve=true > /dev/null'
          )
        end
      end

      case p
      when *ALL_RHEL
        it do
          expect(chef_run).to include_recipe('osl-selinux')
        end
      end

      context 'DOCKER_HOST set' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['host'] = 'tcp://127.0.0.1:2375'
          end.converge(described_recipe)
        end

        it do
          expect(chef_run).to add_osl_shell_environment('DOCKER_HOST').with(
            value: 'tcp://127.0.0.1:2375'
          )
        end
      end

      context 'Enable TLS' do
        before do
          allow(File).to receive(:exist?).and_call_original
          allow(File).to receive(:exist?).with('/etc/docker/ssl/key.pem').and_return(true)
        end

        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['tls'] = true
          end.converge(described_recipe)
        end

        it do
          expect(chef_run).to create_directory('/etc/docker/ssl').with(
            owner: 'root',
            group: 'docker',
            mode: '0750',
            recursive: true
          )
        end
        it { expect(chef_run.directory('/etc/docker/ssl')).to notify('docker_service[default]').to(:restart) }

        it do
          expect(chef_run).to create_certificate_manage('server-fauxhai-local').with(
            data_bag: 'docker',
            cert_path: '/etc/docker/ssl',
            chain_file: 'ca.pem',
            cert_file: 'server.pem',
            key_file: 'server-key.pem',
            owner: 'root',
            group: 'docker',
            create_subfolders: false
          )
        end
        it { expect(chef_run.certificate_manage('server-fauxhai-local')).to notify('docker_service[default]').to(:restart) }

        it do
          expect(chef_run).to create_certificate_manage('client-fauxhai-local').with(
            data_bag: 'docker',
            cert_path: '/etc/docker/ssl',
            chain_file: 'ca.pem',
            cert_file: 'cert.pem',
            key_file: 'key.pem',
            owner: 'root',
            group: 'docker',
            create_subfolders: false
          )
        end
        it { expect(chef_run.certificate_manage('client-fauxhai-local')).to notify('docker_service[default]').to(:restart) }

        it do
          expect(chef_run).to add_osl_shell_environment('DOCKER_HOST').with(
            value: 'tcp://127.0.0.1:2376'
          )
        end

        it do
          expect(chef_run).to add_osl_shell_environment('DOCKER_TLS_VERIFY').with(
            value: '1'
          )
        end

        it do
          expect(chef_run).to add_osl_shell_environment('DOCKER_CERT_PATH').with(
            value: '/etc/docker/ssl'
          )
        end

        it do
          expect(chef_run).to create_docker_service('default').with(
            tls_verify: true,
            tls_ca_cert: '/etc/docker/ssl/ca.pem',
            tls_server_cert: '/etc/docker/ssl/server.pem',
            tls_server_key: '/etc/docker/ssl/server-key.pem',
            tls_client_cert: '/etc/docker/ssl/cert.pem',
            tls_client_key: '/etc/docker/ssl/key.pem'
          )
        end

        it do
          expect(chef_run).to create_osl_systemd_unit_drop_in('iptables-fix').with(
            unit_name: 'docker.service',
            content: {
              'Unit' => {
                'PartOf' => 'iptables.service ip6tables.service',
              },
            }
          )
        end
      end
    end
  end
end

describe 'osl-docker::default on the nftables firewall backend' do
  [ALMA_9, DEBIAN_12].each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      cached(:chef_run) do
        ChefSpec::SoloRunner.new(p) do |node|
          node.normal['osl-firewall']['backend'] = 'nftables'
        end.converge('osl-docker::default')
      end

      include_context 'common_stubs'

      before do
        allow(File).to receive(:exist?).and_call_original
        allow(File).to receive(:exist?).with('/proc/sys/net/ipv6/conf/eth0/accept_ra').and_return(false)
      end

      it { is_expected.to delete_osl_systemd_unit_drop_in('iptables-fix') }
      it do
        is_expected.to create_osl_systemd_unit_drop_in('ldap').with(
          content: <<~EOC
            [Unit]
            After=
            After=network-online.target docker.socket firewalld.service containerd.service sssd.service
            After=osl-firewall.service
          EOC
        )
      end
      it do
        expect(chef_run.template('/etc/docker/daemon.json').variables[:config]).to include('ip-forward-no-drop' => true)
      end
    end
  end

  context 'debian 12 riscv64, which gets the distro docker.io' do
    cached(:chef_run) do
      ChefSpec::SoloRunner.new(DEBIAN_12) do |node|
        node.normal['osl-firewall']['backend'] = 'nftables'
        node.automatic['kernel']['machine'] = 'riscv64'
      end.converge('osl-docker::default')
    end

    include_context 'common_stubs'

    it { is_expected.to create_docker_service('default').with(package_name: 'docker.io') }
    it { expect(chef_run.template('/etc/docker/daemon.json').variables[:config]).to_not include('ip-forward-no-drop') }
    it { is_expected.to delete_osl_systemd_unit_drop_in('iptables-fix') }
  end

  context 'on the iptables backend' do
    cached(:chef_run) { ChefSpec::SoloRunner.new(ALMA_9).converge('osl-docker::default') }

    include_context 'common_stubs'

    it { is_expected.to create_osl_systemd_unit_drop_in('iptables-fix') }
    it { expect(chef_run.template('/etc/docker/daemon.json').variables[:config]).to_not include('ip-forward-no-drop') }
  end
end
