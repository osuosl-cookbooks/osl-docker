require_relative '../../spec_helper'

describe 'osl-docker::default' do
  cached(:chef_run) do
    ChefSpec::SoloRunner.new(ALMA_9).converge(described_recipe)
  end

  include_context 'common_stubs'

  let(:path) { '/etc/docker/daemon.json' }
  let(:plan_block) { chef_run.ruby_block('daemon_json_plan').block }

  before do
    allow(File).to receive(:read).with(path).and_return('{"authorization-plugins":["osl-authz"]}')
    allow(UNIXSocket).to receive(:open).and_call_original
    chef_run.node.run_state['osl_docker_daemon_json'] = '{}'
  end

  context 'the plugin answers' do
    before do
      plugin = double('plugin socket', write: nil, read: 'HTTP/1.0 200 OK {"Implements": ["authz"]}')
      allow(UNIXSocket).to receive(:open).with('/run/osl-docker-authz/authz.sock').and_yield(plugin)
    end

    it 'plans a reload and keeps the key' do
      expect(File).to_not receive(:write)
      plan_block.call
      expect(chef_run.node.run_state['osl_docker_daemon_plan']).to eq(restart: false, reload: true, authz: true)
    end
  end

  context 'no plan was made' do
    it 'reloads and restarts nothing' do
      chef_run.node.run_state.delete('osl_docker_daemon_plan')
      expect(chef_run.systemd_unit('docker.service').only_if.first.continue?).to be_falsey
      expect(chef_run.ruby_block('daemon_json_restart').only_if.first.continue?).to be_falsey
    end
  end

  context 'a reload and a restart are planned' do
    it 'runs both' do
      chef_run.node.run_state['osl_docker_daemon_plan'] = { reload: true, restart: true }
      expect(chef_run.systemd_unit('docker.service').only_if.first.continue?).to be true
      expect(chef_run.ruby_block('daemon_json_restart').only_if.first.continue?).to be true
    end
  end

  context 'userns-remap changes along with another key' do
    let(:restart) { chef_run.ruby_block('daemon_json_restart').only_if.first }
    let(:plan) { { restart: true, reload: false, authz: false, userns: true } }

    it 'leaves the restart to the recipe that manages userns-remap' do
      chef_run.node.run_state['osl_docker_daemon_plan'] = plan
      chef_run.node.run_state['osl_docker_userns_managed'] = true
      expect(restart.continue?).to be_falsey
      chef_run.node.run_state.delete('osl_docker_userns_managed')
    end

    it 'restarts where nothing else would' do
      chef_run.node.run_state['osl_docker_daemon_plan'] = plan
      expect(restart.continue?).to be true
    end
  end

  context 'the gate turns off while the plugin does not answer' do
    before do
      chef_run.node.run_state['osl_docker_daemon_json'] = '{"authorization-plugins":["osl-authz"]}'
      allow(File).to receive(:read).with(path).and_return('{}')
      allow(UNIXSocket).to receive(:open).with('/run/osl-docker-authz/authz.sock').and_raise(Errno::ENOENT)
    end

    it 'plans the reload that drops the key and does not fail' do
      expect(File).to_not receive(:write)
      expect { plan_block.call }.to_not raise_error
      expect(chef_run.node.run_state['osl_docker_daemon_plan']).to eq(restart: false, reload: true, authz: true)
    end
  end

  context 'the plugin does not answer' do
    before do
      allow(UNIXSocket).to receive(:open).with('/run/osl-docker-authz/authz.sock').and_raise(Errno::ENOENT)
    end

    it 'removes the key and fails the run' do
      expect(File).to receive(:write).with(path, "{}\n")
      expect { plan_block.call }.to raise_error(/does not answer/)
    end
  end
end
