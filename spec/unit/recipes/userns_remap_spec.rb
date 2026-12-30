require_relative '../../spec_helper'

describe 'osl-docker::userns_remap' do
  script = '/usr/local/sbin/osl-docker-userns-subids'
  command = "#{script} --remap-user=dockremap --passthrough-user=alfred --base=1000000"

  ALL_RHEL.each do |p|
    context "#{p[:platform]} #{p[:version]}" do
      include_context 'common_stubs'

      let(:namespaces) { "moby\n" }
      let(:tasks) { '' }

      before do
        stubs_for_resource('ruby_block[docker_userns_drain_check]') do |r|
          allow(r).to receive_shell_out('ctr', 'namespaces', 'ls', '-q', stdout: namespaces)
          allow(r).to receive_shell_out('ctr', '-n', 'moby', 'tasks', 'ls', '-q', stdout: tasks)
        end
        stubs_for_resource('execute[order docker userns ids]') do |r|
          allow(r).to receive_shell_out("#{command} --check", exitstatus: 1)
        end
      end

      context 'gate off' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end

        it 'converges successfully' do
          expect { chef_run }.to_not raise_error
        end
        it { expect(chef_run).to delete_osl_systemd_unit_drop_in('userns').with(unit_name: 'docker.service') }
        it { expect(chef_run).to delete_file(script) }
        it { expect(chef_run).to_not create_user('dockremap') }
        it { expect(chef_run).to_not run_ruby_block('docker_userns_drain_check') }
        it { expect(chef_run.node['osl-docker']['daemon']['userns-remap']).to be_nil }
      end

      context 'gate on' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['userns_remap']['enabled'] = true
          end.converge(described_recipe)
        end

        it { expect(chef_run).to create_user('dockremap').with(system: true, shell: '/sbin/nologin') }
        it { expect(chef_run).to create_cookbook_file(script).with(mode: '0755') }
        it { expect(chef_run).to run_execute('order docker userns ids').with(command: command) }
        it do
          expect(chef_run).to create_osl_systemd_unit_drop_in('userns').with(
            unit_name: 'docker.service',
            content: "[Service]\nExecStartPre=#{command}\n"
          )
        end
        it { expect(chef_run.node['osl-docker']['daemon']['userns-remap']).to eq 'dockremap' }
        it { expect(chef_run.node.run_state['osl_docker_userns_managed']).to be true }
      end

      context 'gate on with containers running under the old mapping' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p) do |node|
            node.normal['osl-docker']['userns_remap']['enabled'] = true
          end.converge(described_recipe)
        end

        let(:tasks) { "abc123\n" }

        it { expect(chef_run).to run_ruby_block('docker_userns_drain_check') }

        it 'fails the converge and names the namespace' do
          block = chef_run.ruby_block('docker_userns_drain_check').block
          # A ruby_block's block shells out from the recipe, not the resource
          recipe = block.binding.receiver
          allow(recipe).to receive(:shell_out).with('ctr', 'namespaces', 'ls', '-q')
                                              .and_return(double(stdout: namespaces, exitstatus: 0))
          allow(recipe).to receive(:shell_out!).and_return(double(stdout: tasks, exitstatus: 0))
          expect { block.call }.to raise_error(RuntimeError, /containerd namespace moby, so userns-remap/)
        end
      end

      context 'gate off with containers running under the remap' do
        cached(:chef_run) do
          ChefSpec::SoloRunner.new(p).converge(described_recipe)
        end

        let(:namespaces) { "moby\nmoby-1000000.1000000\n" }

        before do
          stubs_for_resource('ruby_block[docker_userns_drain_check]') do |r|
            allow(r).to receive_shell_out('ctr', 'namespaces', 'ls', '-q', stdout: namespaces)
            allow(r).to receive_shell_out('ctr', '-n', 'moby-1000000.1000000', 'tasks', 'ls', '-q', stdout: "abc123\n")
          end
        end

        it { expect(chef_run).to run_ruby_block('docker_userns_drain_check') }

        it 'fails the converge and names the namespace' do
          block = chef_run.ruby_block('docker_userns_drain_check').block
          recipe = block.binding.receiver
          allow(recipe).to receive(:shell_out).with('ctr', 'namespaces', 'ls', '-q')
                                              .and_return(double(stdout: namespaces, exitstatus: 0))
          allow(recipe).to receive(:shell_out!).with('ctr', '-n', 'moby-1000000.1000000', 'tasks', 'ls', '-q')
                                               .and_return(double(stdout: "abc123\n", exitstatus: 0))
          expect { block.call }.to raise_error(RuntimeError, /namespace moby-1000000\.1000000, so userns-remap/)
        end
      end
    end
  end

  context 'included after default' do
    cached(:chef_run) do
      ChefSpec::SoloRunner.new(ALMA_9).converge('osl-docker::default', described_recipe)
    end

    include_context 'common_stubs'

    it { expect { chef_run }.to raise_error(RuntimeError, /must be included before/) }
  end
end
