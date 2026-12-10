require 'tmpdir'
require 'socket'
require_relative '../../files/authz/osl-docker-authz-metrics'

describe OslDockerAuthzMetrics::Probe do
  # Answers every connection on a unix socket with a canned HTTP reply
  def serve(path, reply)
    server = UNIXServer.new(path)
    thread = Thread.new do
      loop do
        client = server.accept
        client.readpartial(4096)
        client.write(reply)
        client.close
      end
    rescue IOError, SystemCallError
      nil
    end
    [server, thread]
  end

  def with_sockets(plugin: nil, docker: nil)
    Dir.mktmpdir('authz-metrics-spec') do |dir|
      servers = []
      paths = { plugin: File.join(dir, 'plugin.sock'), docker: File.join(dir, 'docker.sock') }
      { plugin: plugin, docker: docker }.each do |k, reply|
        servers << serve(paths[k], reply) if reply
      end
      yield dir, described_class.new(plugin_socket: paths[:plugin], docker_socket: paths[:docker])
      servers.each { |s, t| s.close && t.kill }
    end
  end

  let(:activate) { "HTTP/1.0 200 OK\r\n\r\n{\"Implements\":[\"authz\"]}" }
  let(:denied) { "HTTP/1.0 403 Forbidden\r\n\r\n{\"message\":\"authorization denied by plugin osl-authz\"}" }
  let(:allowed) { "HTTP/1.0 404 Not Found\r\n\r\n{\"message\":\"No such image\"}" }

  it 'reports a healthy plugin that dockerd enforces' do
    with_sockets(plugin: activate, docker: denied) do |_, probe|
      expect(probe.run.results).to eq(plugin_up: 1, enforcing: 1)
    end
  end

  it 'reports dockerd allowing the privileged create' do
    with_sockets(plugin: activate, docker: allowed) do |_, probe|
      expect(probe.run.results).to eq(plugin_up: 1, enforcing: 0)
    end
  end

  it 'reports a plugin that answers without authz' do
    with_sockets(plugin: "HTTP/1.0 200 OK\r\n\r\n{}", docker: denied) do |_, probe|
      expect(probe.run.results).to eq(plugin_up: 0, enforcing: 1)
    end
  end

  it 'reports dead sockets as down, not as an error' do
    with_sockets do |_, probe|
      expect(probe.run.results).to eq(plugin_up: 0, enforcing: 0)
    end
  end

  it 'renders every metric with its HELP and TYPE and the timestamp' do
    with_sockets(plugin: activate, docker: denied) do |_, probe|
      out = probe.run.render(1_700_000_000)
      %w(osl_docker_authz_plugin_up osl_docker_authz_enforcing osl_docker_authz_probe_timestamp_seconds).each do |m|
        expect(out).to match(/^# HELP #{m} /)
        expect(out).to match(/^# TYPE #{m} gauge$/)
      end
      expect(out).to include("osl_docker_authz_enforcing 1\n", "osl_docker_authz_probe_timestamp_seconds 1700000000\n")
    end
  end

  it 'writes the file atomically and leaves no temp file' do
    with_sockets(plugin: activate, docker: denied) do |dir, probe|
      out = File.join(dir, 'authz.prom')
      probe.run.write(out, 1_700_000_000)
      expect(File.read(out)).to include('osl_docker_authz_plugin_up 1')
      expect(File.stat(out).mode & 0o777).to eq 0o644
      expect(Dir.children(dir).grep(/\.authz\.prom\./)).to be_empty
    end
  end

  it 'refuses a missing output directory' do
    with_sockets do |dir, probe|
      expect { probe.run.write(File.join(dir, 'nope', 'authz.prom'), 0) }
        .to raise_error(OslDockerAuthzMetrics::Error, /missing directory/)
    end
  end

  it 'sends the same probe body as the recipe helper' do
    helper = File.read(File.expand_path('../../libraries/helpers.rb', __dir__))
    expect(helper).to include(OslDockerAuthzMetrics::PROBE_BODY)
  end
end
