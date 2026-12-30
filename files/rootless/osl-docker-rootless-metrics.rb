#!/opt/cinc/embedded/bin/ruby
# frozen_string_literal: true
# Managed by Chef! Changes will be overwritten.

# Publish whether the rootless dockerd answers to the node_exporter textfile collector.

require 'optparse'
require 'socket'
require 'timeout'

module OslDockerRootlessMetrics
  OUT = '/var/lib/node_exporter/osl_docker_rootless.prom'
  TIMEOUT = 5

  # The socket belongs to the account that runs CI jobs, so read a bounded answer and nothing more
  def self.up?(socket)
    Timeout.timeout(TIMEOUT) do
      UNIXSocket.open(socket) do |s|
        s.write("GET /_ping HTTP/1.0\r\nHost: docker\r\n\r\n")
        s.read(512).to_s.match?(%r{\AHTTP/1\.[01] 200 })
      end
    end
  rescue SystemCallError, Timeout::Error, IOError
    false
  end

  def self.render(up, now)
    <<~PROM
      # HELP osl_docker_rootless_up The rootless dockerd answers /_ping
      # TYPE osl_docker_rootless_up gauge
      osl_docker_rootless_up #{up ? 1 : 0}
      # HELP osl_docker_rootless_probe_timestamp_seconds Unix time of the last probe run
      # TYPE osl_docker_rootless_probe_timestamp_seconds gauge
      osl_docker_rootless_probe_timestamp_seconds #{now}
    PROM
  end

  def self.write(path, content)
    tmp = File.join(File.dirname(path), ".#{File.basename(path)}.#{Process.pid}")
    File.write(tmp, content)
    File.chmod(0o644, tmp)
    File.rename(tmp, path)
  ensure
    File.unlink(tmp) if tmp && File.exist?(tmp)
  end
end

if $PROGRAM_NAME == __FILE__
  options = { out: OslDockerRootlessMetrics::OUT }
  OptionParser.new do |o|
    o.banner = 'usage: osl-docker-rootless-metrics --socket=PATH [--out=PATH]'
    o.on('--socket=PATH') { |v| options[:socket] = v }
    o.on('--out=PATH') { |v| options[:out] = v }
  end.parse!(ARGV)
  abort 'osl-docker-rootless-metrics: --socket is required' unless options[:socket]

  up = OslDockerRootlessMetrics.up?(options[:socket])
  OslDockerRootlessMetrics.write(options[:out], OslDockerRootlessMetrics.render(up, Time.now.to_i))
end
