#!/opt/cinc/embedded/bin/ruby
# frozen_string_literal: true
# Managed by Chef! Changes will be overwritten.

# Publish the authz plugin and dockerd enforcement state to the node_exporter textfile collector.

require 'optparse'
require 'socket'
require 'timeout'

module OslDockerAuthzMetrics
  class Error < StandardError; end

  OUT = '/var/lib/node_exporter/osl_docker_authz.prom'
  PLUGIN_SOCKET = '/run/osl-docker-authz/authz.sock'
  DOCKER_SOCKET = '/var/run/docker.sock'
  TIMEOUT = 5
  # A 403 on this create proves the plugin loaded (docker info cannot); libraries/helpers.rb sends the same body
  PROBE_BODY = '{"Image":"osl-authz-probe","User":"10000","HostConfig":{"Privileged":true}}'

  class Probe
    attr_reader :results

    def initialize(plugin_socket: PLUGIN_SOCKET, docker_socket: DOCKER_SOCKET)
      @plugin_socket = plugin_socket
      @docker_socket = docker_socket
      @results = {}
    end

    def run
      @results[:plugin_up] = plugin_up? ? 1 : 0
      @results[:enforcing] = enforcing? ? 1 : 0
      self
    end

    def plugin_up?
      http(@plugin_socket, '/Plugin.Activate').include?('"authz"')
    end

    def enforcing?
      http(@docker_socket, '/containers/create', PROBE_BODY).match?(%r{\AHTTP/1\.[01] 403 })
    end

    def render(now)
      out = +''
      out << "# HELP osl_docker_authz_plugin_up The authz plugin socket answers /Plugin.Activate\n"
      out << "# TYPE osl_docker_authz_plugin_up gauge\n"
      out << format("osl_docker_authz_plugin_up %d\n", @results.fetch(:plugin_up))
      out << "# HELP osl_docker_authz_enforcing dockerd refused a privileged create\n"
      out << "# TYPE osl_docker_authz_enforcing gauge\n"
      out << format("osl_docker_authz_enforcing %d\n", @results.fetch(:enforcing))
      out << "# HELP osl_docker_authz_probe_timestamp_seconds Unix time of the last probe run\n"
      out << "# TYPE osl_docker_authz_probe_timestamp_seconds gauge\n"
      out << format("osl_docker_authz_probe_timestamp_seconds %d\n", now)
      out
    end

    def write(path, now)
      dir = File.dirname(path)
      raise Error, "missing directory #{dir}" unless File.directory?(dir)

      tmp = File.join(dir, ".#{File.basename(path)}.#{Process.pid}")
      File.write(tmp, render(now))
      File.chmod(0o644, tmp)
      File.rename(tmp, path)
    ensure
      begin
        File.unlink(tmp) if tmp && File.exist?(tmp)
      rescue SystemCallError
        nil
      end
    end

    private

    # An unreachable socket or a timeout reads as not up
    def http(socket, path, body = nil)
      Timeout.timeout(TIMEOUT) do
        UNIXSocket.open(socket) do |s|
          s.write("POST #{path} HTTP/1.0\r\nHost: docker\r\nContent-Type: application/json\r\n" \
                  "Content-Length: #{body.to_s.bytesize}\r\n\r\n#{body}")
          s.read
        end
      end
    rescue SystemCallError, Timeout::Error, IOError
      ''
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { out: OslDockerAuthzMetrics::OUT, plugin_socket: OslDockerAuthzMetrics::PLUGIN_SOCKET,
              docker_socket: OslDockerAuthzMetrics::DOCKER_SOCKET }
  OptionParser.new do |o|
    o.banner = 'usage: osl-docker-authz-metrics [--out PATH] [--plugin-socket PATH] [--docker-socket PATH] [--stdout]'
    o.on('--out=PATH') { |v| options[:out] = v }
    o.on('--plugin-socket=PATH') { |v| options[:plugin_socket] = v }
    o.on('--docker-socket=PATH') { |v| options[:docker_socket] = v }
    o.on('--stdout', 'print the metrics instead of writing them') { options[:stdout] = true }
  end.parse!(ARGV)

  begin
    probe = OslDockerAuthzMetrics::Probe.new(plugin_socket: options[:plugin_socket],
                                             docker_socket: options[:docker_socket]).run
    now = Time.now.to_i
    options[:stdout] ? puts(probe.render(now)) : probe.write(options[:out], now)
  rescue OslDockerAuthzMetrics::Error => e
    warn "osl-docker-authz-metrics: #{e.message}"
    exit 1
  end
end
