require_relative '../../spec_helper'
require_relative '../../../libraries/helpers'

RSpec.describe OslDocker::Cookbook::Helpers do
  let(:new_resource) do
    double(
      'new_resource',
      name: 'test-compose',
      directory: '/var/lib/compose',
      config_files: ['docker-compose.yml']
    )
  end

  let(:dummy_class) do
    Class.new do
      include OslDocker::Cookbook::Helpers
      attr_accessor :new_resource

      def shell_out(*cmd, **options)
        # This will be stubbed in tests
      end
    end
  end

  subject do
    instance = dummy_class.new
    instance.new_resource = new_resource
    instance
  end

  describe '#osl_dockercompose_running?' do
    let(:shell_out_result) { double('shell_out_result', exitstatus: exitstatus, stdout: stdout) }
    let(:config_exitstatus) { 0 }
    let(:config_services) { %w(web db) }
    let(:config_restarts) { {} }
    let(:config_result) do
      services = config_services.to_h { |s| [s, config_restarts.key?(s) ? { 'restart' => config_restarts[s] } : {}] }
      double('config_result', exitstatus: config_exitstatus, stdout: JSON.generate('services' => services))
    end

    before do
      allow(subject).to receive(:shell_out).with(/ps -a --format json/, any_args).and_return(shell_out_result)
      allow(subject).to receive(:shell_out).with(/config --format json/, any_args).and_return(config_result)
    end

    context 'when all containers are running' do
      let(:exitstatus) { 0 }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
          {"Name":"test-compose-db-1","Service":"db","State":"running","Status":"Up 5 minutes"}
        JSON
      end

      it 'returns true' do
        expect(subject.osl_dockercompose_running?).to eq true
      end

      it 'calls docker compose ps with correct arguments' do
        subject.osl_dockercompose_running?
        expect(subject).to have_received(:shell_out).with(
          'docker compose -p test-compose -f docker-compose.yml ps -a --format json',
          cwd: '/var/lib/compose'
        )
      end

      it 'calls docker compose config with correct arguments' do
        subject.osl_dockercompose_running?
        expect(subject).to have_received(:shell_out).with(
          'docker compose -p test-compose -f docker-compose.yml config --format json',
          cwd: '/var/lib/compose'
        )
      end
    end

    context 'when some containers are stopped' do
      let(:exitstatus) { 0 }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
          {"Name":"test-compose-db-1","Service":"db","State":"exited","Status":"Exited (1) 2 minutes ago"}
        JSON
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when all containers are stopped' do
      let(:exitstatus) { 0 }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"exited","Status":"Exited (0) 10 minutes ago"}
          {"Name":"test-compose-db-1","Service":"db","State":"exited","Status":"Exited (1) 10 minutes ago"}
        JSON
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when a defined service has no container at all' do
      let(:exitstatus) { 0 }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
        JSON
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when a scaled service has a stopped replica' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(web) }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
          {"Name":"test-compose-web-2","Service":"web","State":"exited","Status":"Exited (1) 2 minutes ago"}
        JSON
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when a stopped container belongs to a service no longer defined' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(web) }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
          {"Name":"test-compose-orphan-1","Service":"orphan","State":"exited","Status":"Exited (0) 2 minutes ago"}
        JSON
      end

      it 'ignores the orphan and returns true' do
        expect(subject.osl_dockercompose_running?).to eq true
      end
    end

    context 'when a one-shot service has exited successfully' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(web migrate) }
      let(:config_restarts) { { 'migrate' => 'no' } }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
          {"Name":"test-compose-migrate-1","Service":"migrate","State":"exited","Status":"Exited (0) 5 minutes ago"}
        JSON
      end

      it 'ignores the one-shot and returns true' do
        expect(subject.osl_dockercompose_running?).to eq true
      end
    end

    context 'when a one-shot service container was pruned' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(web migrate) }
      let(:config_restarts) { { 'migrate' => 'no' } }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
        JSON
      end

      it 'ignores the missing one-shot and returns true' do
        expect(subject.osl_dockercompose_running?).to eq true
      end
    end

    context 'when a long-running service is stopped alongside a one-shot' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(web migrate) }
      let(:config_restarts) { { 'migrate' => 'no' } }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"exited","Status":"Exited (1) 2 minutes ago"}
          {"Name":"test-compose-migrate-1","Service":"migrate","State":"exited","Status":"Exited (0) 5 minutes ago"}
        JSON
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when a stopped service has a non-no restart policy' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(web) }
      let(:config_restarts) { { 'web' => 'unless-stopped' } }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"exited","Status":"Exited (1) 2 minutes ago"}
        JSON
      end

      it 'still counts the service and returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when every service is a one-shot' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(migrate) }
      let(:config_restarts) { { 'migrate' => 'no' } }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-migrate-1","Service":"migrate","State":"exited","Status":"Exited (0) 5 minutes ago"}
        JSON
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when docker compose config command fails' do
      let(:exitstatus) { 0 }
      let(:config_exitstatus) { 1 }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
        JSON
      end

      before do
        allow(Chef::Log).to receive(:debug)
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end

      it 'logs a debug message' do
        subject.osl_dockercompose_running?
        expect(Chef::Log).to have_received(:debug).with(
          'docker compose config failed for test-compose, assuming not running'
        )
      end
    end

    context 'when the compose file defines no services' do
      let(:exitstatus) { 0 }
      let(:config_services) { [] }
      let(:stdout) do
        <<~JSON
          {"Name":"test-compose-web-1","Service":"web","State":"running","Status":"Up 5 minutes"}
        JSON
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when no containers exist' do
      let(:exitstatus) { 0 }
      let(:stdout) { '' }

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end
    end

    context 'when docker compose ps command fails' do
      let(:exitstatus) { 1 }
      let(:stdout) { '' }

      before do
        allow(Chef::Log).to receive(:debug)
      end

      it 'returns false' do
        expect(subject.osl_dockercompose_running?).to eq false
      end

      it 'logs a debug message' do
        subject.osl_dockercompose_running?
        expect(Chef::Log).to have_received(:debug).with(
          'docker compose ps failed for test-compose, assuming not running'
        )
      end
    end

    context 'with multiple config files' do
      let(:new_resource) do
        double(
          'new_resource',
          name: 'multi-config',
          directory: '/opt/services',
          config_files: ['docker-compose.yml', 'docker-compose.override.yml']
        )
      end
      let(:exitstatus) { 0 }
      let(:config_services) { %w(service) }
      let(:stdout) do
        <<~JSON
          {"Name":"multi-config-service-1","Service":"service","State":"running","Status":"Up 1 hour"}
        JSON
      end

      it 'includes all config files in the command' do
        subject.osl_dockercompose_running?
        expect(subject).to have_received(:shell_out).with(
          'docker compose -p multi-config -f docker-compose.yml -f docker-compose.override.yml ps -a --format json',
          cwd: '/opt/services'
        )
      end

      it 'includes all config files in the config command' do
        subject.osl_dockercompose_running?
        expect(subject).to have_received(:shell_out).with(
          'docker compose -p multi-config -f docker-compose.yml -f docker-compose.override.yml config --format json',
          cwd: '/opt/services'
        )
      end
    end

    context 'with no config files specified' do
      let(:new_resource) do
        double(
          'new_resource',
          name: 'no-configs',
          directory: '/var/lib/compose',
          config_files: []
        )
      end
      let(:exitstatus) { 0 }
      let(:config_services) { %w(app) }
      let(:stdout) do
        <<~JSON
          {"Name":"no-configs-app-1","Service":"app","State":"running","Status":"Up 30 seconds"}
        JSON
      end

      it 'works without -f flags' do
        subject.osl_dockercompose_running?
        expect(subject).to have_received(:shell_out).with(
          'docker compose -p no-configs  ps -a --format json',
          cwd: '/var/lib/compose'
        )
      end
    end

    context 'when container has different states' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(web) }

      [
        { state: 'restarting', expected: false },
        { state: 'paused', expected: false },
        { state: 'dead', expected: false },
        { state: 'created', expected: false },
        { state: 'removing', expected: false },
      ].each do |test_case|
        context "when state is #{test_case[:state]}" do
          let(:stdout) do
            <<~JSON
              {"Name":"test-compose-web-1","Service":"web","State":"#{test_case[:state]}","Status":"..."}
            JSON
          end

          it "returns #{test_case[:expected]}" do
            expect(subject.osl_dockercompose_running?).to eq test_case[:expected]
          end
        end
      end
    end

    context 'with mixed line endings' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(one two) }
      let(:stdout) do
        "{\"Name\":\"test-1\",\"Service\":\"one\",\"State\":\"running\"}\r\n" \
          "{\"Name\":\"test-2\",\"Service\":\"two\",\"State\":\"running\"}\n"
      end

      it 'handles both CRLF and LF line endings' do
        expect(subject.osl_dockercompose_running?).to eq true
      end
    end

    context 'with empty lines in output' do
      let(:exitstatus) { 0 }
      let(:config_services) { %w(one two) }
      let(:stdout) do
        <<~JSON
          {"Name":"test-1","Service":"one","State":"running"}

          {"Name":"test-2","Service":"two","State":"running"}
        JSON
      end

      it 'ignores empty lines' do
        expect(subject.osl_dockercompose_running?).to eq true
      end
    end
  end

  describe '#osl_docker_kernel_ra?' do
    let(:path) { '/proc/sys/net/ipv6/conf/eth0/accept_ra' }

    before do
      allow(File).to receive(:exist?).with(path).and_return(exists)
      allow(File).to receive(:read).with(path).and_return(value)
    end

    context 'when the kernel handles RAs' do
      let(:exists) { true }
      let(:value) { "1\n" }

      it { expect(subject.osl_docker_kernel_ra?('eth0')).to eq true }
    end

    context 'when NetworkManager handles RAs' do
      let(:exists) { true }
      let(:value) { "0\n" }

      it { expect(subject.osl_docker_kernel_ra?('eth0')).to eq false }
    end

    context 'when RAs are already accepted while forwarding' do
      let(:exists) { true }
      let(:value) { "2\n" }

      it { expect(subject.osl_docker_kernel_ra?('eth0')).to eq true }
    end

    context 'when IPv6 is disabled on the interface' do
      let(:exists) { false }
      let(:value) { nil }

      it { expect(subject.osl_docker_kernel_ra?('eth0')).to eq false }
    end
  end

  describe '#osl_docker_user?' do
    it do
      allow(Etc).to receive(:getpwnam).with('alfred').and_return(double('passwd'))
      expect(subject.osl_docker_user?('alfred')).to eq true
    end

    it do
      allow(Etc).to receive(:getpwnam).with('alfred').and_raise(ArgumentError)
      expect(subject.osl_docker_user?('alfred')).to eq false
    end
  end

  describe '#osl_docker_volume?' do
    def stub_inspect(result)
      allow(subject).to receive(:shell_out).with('docker', 'volume', 'inspect', 'ccache').and_return(result)
    end

    it do
      stub_inspect(double('shell_out_result', exitstatus: 0))
      expect(subject.osl_docker_volume?('ccache')).to eq true
    end

    it do
      stub_inspect(double('shell_out_result', exitstatus: 1))
      expect(subject.osl_docker_volume?('ccache')).to eq false
    end

    it 'is false when docker is not installed' do
      allow(subject).to receive(:shell_out).and_raise(Errno::ENOENT)
      expect(subject.osl_docker_volume?('ccache')).to eq false
    end
  end

  describe 'firewall backend helpers' do
    context 'on iptables' do
      before { allow(subject).to receive(:osl_firewall_nftables?).and_return(false) }

      it { expect(subject.osl_docker_firewall_units).to eq 'iptables.service ip6tables.service' }
      it { expect(subject.osl_docker_ip_forward_no_drop?).to be false }
    end

    context 'on nftables' do
      before { allow(subject).to receive(:osl_firewall_nftables?).and_return(true) }

      it { expect(subject.osl_docker_firewall_units).to eq 'osl-firewall.service' }

      it 'opts out of the FORWARD drop with docker-ce' do
        allow(subject).to receive(:osl_docker_package_name).and_return('docker-ce')
        expect(subject.osl_docker_ip_forward_no_drop?).to be true
      end

      it 'leaves the distro docker.io alone' do
        allow(subject).to receive(:osl_docker_package_name).and_return('docker.io')
        expect(subject.osl_docker_ip_forward_no_drop?).to be false
      end
    end
  end

  describe '#osl_docker_busy_namespaces' do
    def result(stdout, exitstatus = 0)
      double(stdout: stdout, exitstatus: exitstatus)
    end

    context 'containerd answers' do
      before do
        allow(subject).to receive(:shell_out).with('ctr', 'namespaces', 'ls', '-q')
                                             .and_return(result("moby\nmoby-1000000.1000000\nplugins.moby\nk8s.io\n"))
        allow(subject).to receive(:shell_out!).with('ctr', '-n', 'moby', 'tasks', 'ls', '-q').and_return(result("abc\n"))
        allow(subject).to receive(:shell_out!).with('ctr', '-n', 'moby-1000000.1000000', 'tasks', 'ls', '-q')
                                              .and_return(result(''))
      end

      it { expect(subject.osl_docker_busy_namespaces('moby-1000000.1000000')).to eq ['moby'] }
      it { expect(subject.osl_docker_busy_namespaces('moby')).to eq [] }
    end

    context 'containerd is stopped' do
      let(:shims) do
        "10 /usr/bin/containerd-shim-runc-v2 -namespace moby -id a\n" \
          "11 /usr/bin/containerd-shim-runc-v2 -namespace moby-1000000.1000000 -id b\n"
      end

      before do
        allow(subject).to receive(:shell_out).with('ctr', 'namespaces', 'ls', '-q').and_return(result('', 1))
        # -u 0 leaves out the shims of rootless daemons
        allow(subject).to receive(:shell_out).with('pgrep', '-u', '0', '-af', 'containerd-shim')
                                             .and_return(result(shims))
      end

      it { expect(subject.osl_docker_busy_namespaces('moby')).to eq ['moby-1000000.1000000'] }
    end

    it 'finds nothing before containerd is installed' do
      allow(subject).to receive(:shell_out).and_raise(Errno::ENOENT)
      expect(subject.osl_docker_busy_namespaces('moby')).to eq []
    end
  end

  describe '#osl_docker_userns_mismatch?' do
    let(:remap) { { 'enabled' => true, 'base' => 1_000_000 } }

    before do
      allow(subject).to receive(:node).and_return('osl-docker' => { 'userns_remap' => remap, 'daemon' => {} })
    end

    {
      "/var/lib/docker/1000000.1000000\n" => false,
      "/var/lib/docker\n" => true,
    }.each do |root, mismatch|
      it do
        allow(subject).to receive(:shell_out).and_return(double(stdout: root, exitstatus: 0))
        expect(subject.osl_docker_userns_mismatch?).to be mismatch
      end
    end

    it 'is false when dockerd does not answer' do
      allow(subject).to receive(:shell_out).and_return(double(stdout: '', exitstatus: 1))
      expect(subject.osl_docker_userns_mismatch?).to be false
    end
  end

  describe '#osl_docker_daemon_json_plan' do
    let(:base) { { 'experimental' => true, 'dns' => %w(1.1.1.1) } }
    let(:authz) { base.merge('authorization-plugins' => %w(osl-authz)) }

    it 'restarts when the file did not exist' do
      expect(subject.osl_docker_daemon_json_plan(nil, JSON.generate(base))).to eq(restart: true, reload: false, authz: false)
    end

    it 'marks a userns-remap change, which needs a restart' do
      remapped = base.merge('userns-remap' => 'dockremap')
      expect(subject.osl_docker_daemon_json_plan(JSON.generate(base), JSON.generate(remapped))).to \
        eq(restart: true, reload: false, authz: false, userns: true)
    end

    it 'does nothing for an identical config' do
      expect(subject.osl_docker_daemon_json_plan(JSON.generate(base), JSON.pretty_generate(base))).to eq(restart: false, reload: false, authz: false)
    end

    it 'reloads when only the authorization plugin is added' do
      expect(subject.osl_docker_daemon_json_plan(JSON.generate(base), JSON.generate(authz))).to eq(restart: false, reload: true, authz: true)
    end

    it 'reloads when only the authorization plugin is removed' do
      expect(subject.osl_docker_daemon_json_plan(JSON.generate(authz), JSON.generate(base))).to eq(restart: false, reload: true, authz: true)
    end

    it 'restarts when another key changes alongside the plugin' do
      changed = authz.merge('dns' => %w(8.8.8.8))
      expect(subject.osl_docker_daemon_json_plan(JSON.generate(base), JSON.generate(changed))).to eq(restart: true, reload: false, authz: true)
    end

    it 'restarts when another key changes without the plugin' do
      changed = base.merge('experimental' => false)
      expect(subject.osl_docker_daemon_json_plan(JSON.generate(base), JSON.generate(changed))).to eq(restart: true, reload: false, authz: false)
    end

    it 'restarts when the old file does not parse' do
      expect(subject.osl_docker_daemon_json_plan('{oops', JSON.generate(base))).to eq(restart: true, reload: false, authz: false)
    end
  end

  describe '#osl_docker_authz_key?' do
    it { expect(subject.osl_docker_authz_key?('{"authorization-plugins":["osl-authz"]}')).to be true }
    it { expect(subject.osl_docker_authz_key?('{"experimental":true}')).to be false }
    it { expect(subject.osl_docker_authz_key?('{oops')).to be false }
  end

  describe '#osl_docker_authz_probe' do
    let(:dir) { Dir.mktmpdir }
    let(:sock) { File.join(dir, 'authz.sock') }
    after { FileUtils.rm_rf(dir) }

    def serve(reply)
      server = UNIXServer.new(sock)
      Thread.new do
        client = server.accept
        client.readpartial(1024)
        client.write(reply)
        client.close
        server.close
      end
    end

    it 'is true when the plugin implements authz' do
      serve("HTTP/1.0 200 OK\r\n\r\n{\"Implements\":[\"authz\"]}")
      expect(subject.osl_docker_authz_probe(sock)).to be true
    end

    it 'is false when the reply does not name authz' do
      serve("HTTP/1.0 200 OK\r\n\r\n{\"Implements\":[]}")
      expect(subject.osl_docker_authz_probe(sock)).to be false
    end

    it 'is false when nothing listens' do
      expect(subject.osl_docker_authz_probe(sock)).to be false
    end
  end

  describe '#osl_docker_strip_authz_key' do
    it 'removes the key and keeps the rest' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'daemon.json')
        File.write(path, JSON.generate('experimental' => true, 'authorization-plugins' => %w(osl-authz)))
        subject.osl_docker_strip_authz_key(path)
        expect(JSON.parse(File.read(path))).to eq('experimental' => true)
      end
    end
  end

  describe '#osl_docker_active?' do
    it 'is true when systemctl says docker is active' do
      allow(subject).to receive(:shell_out).with('systemctl', 'is-active', '--quiet', 'docker').and_return(double(exitstatus: 0))
      expect(subject.osl_docker_active?).to be true
    end

    it 'is false when docker is not active' do
      allow(subject).to receive(:shell_out).with('systemctl', 'is-active', '--quiet', 'docker').and_return(double(exitstatus: 3))
      expect(subject.osl_docker_active?).to be false
    end

    it 'is false without systemctl' do
      allow(subject).to receive(:shell_out).and_raise(Errno::ENOENT)
      expect(subject.osl_docker_active?).to be false
    end
  end

  describe '#osl_docker_authz_key_imported?' do
    it 'is true when rpm knows the key' do
      allow(subject).to receive(:shell_out).with('rpm', '-q', 'gpg-pubkey-7a5492aa').and_return(double(exitstatus: 0))
      expect(subject.osl_docker_authz_key_imported?).to be true
    end

    it 'is false when rpm does not' do
      allow(subject).to receive(:shell_out).with('rpm', '-q', 'gpg-pubkey-7a5492aa').and_return(double(exitstatus: 1))
      expect(subject.osl_docker_authz_key_imported?).to be false
    end
  end

  describe '#osl_docker_authz_denies_privileged?' do
    it 'is false when dockerd is not listening' do
      stub_const('UNIXSocket', Class.new { define_singleton_method(:open) { |*| raise Errno::ENOENT } })
      expect(subject.osl_docker_authz_denies_privileged?).to be false
    end

    {
      "HTTP/1.0 403 Forbidden\r\n\r\n{\"message\":\"authorization denied by plugin osl-authz\"}" => true,
      "HTTP/1.0 404 Not Found\r\n\r\n{\"message\":\"No such image\"}" => false,
      "HTTP/1.0 201 Created\r\n\r\n{}" => false,
    }.each do |reply, expected|
      it "is #{expected} for #{reply[/\d{3}/]}" do
        sock = double('sock', write: nil, read: reply)
        stub_const('UNIXSocket', Class.new { define_singleton_method(:open) { |*, &blk| blk.call(sock) } })
        expect(subject.osl_docker_authz_denies_privileged?).to be expected
      end
    end
  end

  describe '#osl_docker_authz_enforcing?' do
    it 'is true as soon as the probe is refused' do
      allow(subject).to receive(:osl_docker_authz_denies_privileged?).and_return(true)
      expect(subject.osl_docker_authz_enforcing?(5)).to be true
    end

    it 'does not wait when no wait is given' do
      allow(subject).to receive(:osl_docker_authz_denies_privileged?).and_return(false)
      expect(subject).to_not receive(:sleep)
      expect(subject.osl_docker_authz_enforcing?).to be false
    end

    it 'keeps polling until the deadline' do
      allow(subject).to receive(:osl_docker_authz_denies_privileged?).and_return(false, false, true)
      allow(subject).to receive(:sleep)
      expect(subject.osl_docker_authz_enforcing?(5)).to be true
    end
  end
end
