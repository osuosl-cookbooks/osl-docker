require 'tmpdir'
require 'socket'
require_relative '../../files/rootless/osl-docker-rootless-metrics'

describe OslDockerRootlessMetrics do
  # Answers one connection on a unix socket with a canned HTTP reply
  def with_socket(reply)
    Dir.mktmpdir('rootless-metrics-spec') do |dir|
      path = File.join(dir, 'docker.sock')
      server = UNIXServer.new(path)
      thread = Thread.new do
        client = server.accept
        client.readpartial(4096)
        client.write(reply)
        client.close
      end
      yield dir, path
      thread.kill
      server.close
    end
  end

  it 'reports a daemon that answers ping' do
    with_socket("HTTP/1.0 200 OK\r\n\r\nOK") { |_, path| expect(described_class.up?(path)).to be true }
  end

  it 'reports an error reply as down' do
    with_socket("HTTP/1.0 500 Internal Server Error\r\n\r\n") do |_, path|
      expect(described_class.up?(path)).to be false
    end
  end

  it 'reports a missing socket as down' do
    expect(described_class.up?('/nonexistent/docker.sock')).to be false
  end

  it 'renders both metrics with HELP and TYPE' do
    out = described_class.render(true, 1_700_000_000)
    %w(osl_docker_rootless_up osl_docker_rootless_probe_timestamp_seconds).each do |m|
      expect(out).to match(/^# HELP #{m} /)
      expect(out).to match(/^# TYPE #{m} gauge$/)
    end
    expect(out).to include("osl_docker_rootless_up 1\n", "timestamp_seconds 1700000000\n")
  end

  it 'writes the file world readable and leaves no temp file' do
    Dir.mktmpdir('rootless-metrics-spec') do |dir|
      out = File.join(dir, 'rootless.prom')
      described_class.write(out, described_class.render(false, 1))
      expect(File.read(out)).to include('osl_docker_rootless_up 0')
      expect(File.stat(out).mode & 0o777).to eq 0o644
      expect(Dir.children(dir)).to eq ['rootless.prom']
    end
  end
end
