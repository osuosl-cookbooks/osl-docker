require 'etc'
require 'json'
require 'socket'
require 'timeout'

module OslDocker
  module Cookbook
    module Helpers
      # True when the user resolves through NSS (local files or sssd), as `getent passwd` does
      def osl_docker_user?(name)
        !Etc.getpwnam(name).nil?
      rescue ArgumentError
        false
      end

      # A missing docker binary counts as no volume, as the old sh guard did
      def osl_docker_volume?(name)
        shell_out('docker', 'volume', 'inspect', name).exitstatus == 0
      rescue Errno::ENOENT
        false
      end

      def osl_docker_package_name
        if !osl_docker_setup_repo? && debian?
          'docker.io'
        else
          'docker-ce'
        end
      end

      def osl_docker_service_manager
        # s390x only needs its repo managed by us; the service stays cookbook-managed
        if osl_docker_setup_repo? || osl_docker_s390x_rhel?
          'auto'
        else
          'none'
        end
      end

      def osl_docker_setup_repo?
        # have the docker resource setup the docker repos?
        if %w(riscv64 ppc64le).include?(node['kernel']['machine']) || osl_docker_s390x_rhel?
          false
        else
          node['osl-docker']['setup_repo']
        end
      end

      # The docker cookbook maps AlmaLinux to the upstream "centos" repo, which
      # carries no s390x packages; only the "rhel" repo does. Manage the repo
      # ourselves on those nodes until this is fixed upstream.
      def osl_docker_s390x_rhel?
        node['kernel']['machine'] == 's390x' && rhel?
      end

      def osl_docker_repo_baseurl
        if osl_docker_s390x_rhel?
          'https://download.docker.com/linux/rhel/$releasever/$basearch/stable'
        else
          'https://ftp.osuosl.org/pub/osl/repos/yum/$releasever/docker-stable/$basearch'
        end
      end

      def osl_docker_repo_gpgkey
        if osl_docker_s390x_rhel?
          'https://download.docker.com/linux/rhel/gpg'
        else
          osl_gpg_key
        end
      end

      def osl_dockercompose_running?
        compose_cmd = "docker compose -p #{new_resource.name} #{new_resource.config_files.map { |f| "-f #{f}" }.join(' ')}"

        # Check if all containers in the compose project are running
        cmd = shell_out("#{compose_cmd} ps -a --format json", cwd: new_resource.directory)

        if cmd.exitstatus != 0
          # If the command fails, the project likely doesn't exist yet
          Chef::Log.debug("docker compose ps failed for #{new_resource.name}, assuming not running")
          return false
        end

        # Parse JSON output - each line is a separate JSON object
        containers = cmd.stdout.split(/\r?\n/).map(&:chomp).reject(&:empty?).map do |line|
          JSON.parse(line)
        end

        # If no containers are defined or found, consider it as not running
        return false if containers.empty?

        # `ps` cannot report a container that no longer exists, so a service whose
        # container was removed outright looks identical to a project that never
        # defined it. That is not hypothetical: the docker_prune_containers cron
        # reaps any container that has been stopped for 4h, so a service that
        # crashes overnight silently disappears here. Ask the compose file what is
        # supposed to be running instead of trusting what happens to be left.
        config = shell_out("#{compose_cmd} config --format json", cwd: new_resource.directory)

        if config.exitstatus != 0
          Chef::Log.debug("docker compose config failed for #{new_resource.name}, assuming not running")
          return false
        end

        # One-shot services (restart "no", e.g. a migration gate) are expected to
        # exit, and their stopped containers get pruned; `up --wait` already
        # enforces their success through depends_on conditions. Only services
        # meant to stay up count toward the running check.
        defined_services = JSON.parse(config.stdout)['services'].to_h.reject { |_, svc| svc['restart'] == 'no' }.keys
        return false if defined_services.empty?

        # Group by service so that a scaled service still counts as down when only
        # some of its replicas are up. Containers belonging to a service the file
        # no longer defines are ignored: `up` does not reap orphans, so failing on
        # them would re-run the compose command on every converge forever.
        containers_by_service = containers.group_by { |container| container['Service'] }

        defined_services.all? do |service|
          instances = containers_by_service[service].to_a
          instances.any? && instances.all? { |container| container['State'] == 'running' }
        end
      end

      # Pulls the stack's images, then asks compose itself, with a dry run, whether `up` would recreate
      # anything. Compose's own decision can't disagree with the recreate, whatever image store the host
      # uses (on containerd, a multi-platform tag's id is its index, not what the container runs).
      # Pull failures and a failed dry run only warn.
      def osl_dockercompose_stale?
        compose_cmd = "docker compose -p #{new_resource.name} #{new_resource.config_files.map { |f| "-f #{f}" }.join(' ')}"
        dir = new_resource.directory

        # --ignore-pull-failures exits 0 when an image fails; the failure shows only as an
        # " Image <ref> Error ..." line on stderr, among the Pulling/Pulled progress lines
        pull = shell_out("#{compose_cmd} pull --quiet --ignore-buildable --ignore-pull-failures", cwd: dir)
        failed = pull.stderr.to_s.lines.grep(/^\s*Image \S+ Error/).map(&:strip)
        unless pull.exitstatus == 0 && failed.empty?
          Chef::Log.warn("osl_dockercompose[#{new_resource.name}]: pulling images failed, " \
                         "keeping what runs until the next converge: #{failed.empty? ? pull.stderr.to_s.strip : failed.join('; ')}")
        end

        # Only Recreate counts: a stopped or exited service (a one-shot migrate) shows as Starting
        dry = shell_out("#{compose_cmd} --dry-run up -d --pull never --no-build", cwd: dir)
        unless dry.exitstatus == 0
          Chef::Log.warn("osl_dockercompose[#{new_resource.name}]: the dry run failed, leaving the stack as it is: " \
                         "#{dry.stderr.to_s.strip}")
          return false
        end

        recreate = "#{dry.stdout}#{dry.stderr}".lines.grep(/\bContainer \S+ Recreate\b/).map(&:strip).uniq
        Chef::Log.info("osl_dockercompose[#{new_resource.name}]: #{recreate.join('; ')}") unless recreate.empty?
        recreate.any?
      end

      # True when the kernel handles RAs on iface. NetworkManager and networkd set accept_ra=0 when they run RA.
      def osl_docker_kernel_ra?(iface)
        path = "/proc/sys/net/ipv6/conf/#{iface}/accept_ra"
        ::File.exist?(path) && ::File.read(path).strip != '0'
      end

      # What a daemon.json rewrite needs from dockerd. Only the authorization-plugins key can be loaded by a
      # SIGHUP, so any other change keeps the restart. A missing or unparsable old file restarts, as before.
      def osl_docker_daemon_json_plan(before, after)
        return { restart: true, reload: false, authz: false } if before.nil?
        key = 'authorization-plugins'
        old = JSON.parse(before)
        new = JSON.parse(after)
        authz = old[key] != new[key]
        other = old.reject { |k, _| k == key } != new.reject { |k, _| k == key }
        plan = { restart: other, reload: authz && !other, authz: authz }
        plan[:userns] = true if old['userns-remap'] != new['userns-remap']
        plan
      rescue JSON::ParserError
        { restart: true, reload: false, authz: false }
      end

      def osl_docker_authz_key?(json)
        JSON.parse(json).key?('authorization-plugins')
      rescue JSON::ParserError
        false
      end

      # dockerd calls Fatal when a configured plugin does not answer, so ask the way it does before it is told to
      def osl_docker_authz_probe(sock = '/run/osl-docker-authz/authz.sock')
        Timeout.timeout(5) do
          UNIXSocket.open(sock) do |s|
            s.write("POST /Plugin.Activate HTTP/1.0\r\nHost: plugin\r\nContent-Length: 0\r\n\r\n")
            s.read.include?('"authz"')
          end
        end
      rescue SystemCallError, Timeout::Error, IOError
        false
      end

      # A later dockerd restart must not read a plugin that is not answering
      def osl_docker_strip_authz_key(path)
        config = JSON.parse(::File.read(path))
        config.delete('authorization-plugins')
        ::File.write(path, JSON.pretty_generate(config) + "\n")
      end

      # A refused privileged create proves the plugin loaded; `docker info` shows only the startup config, not a SIGHUP.
      # The probe image does not exist, so an allowed create is a 404 and nothing is made.
      def osl_docker_authz_enforcing?(wait = 0)
        deadline = Time.now + wait
        loop do
          return true if osl_docker_authz_denies_privileged?
          return false if Time.now >= deadline
          sleep 1
        end
      end

      def osl_docker_authz_denies_privileged?
        body = '{"Image":"osl-authz-probe","User":"10000","HostConfig":{"Privileged":true}}'
        Timeout.timeout(5) do
          UNIXSocket.open('/var/run/docker.sock') do |s|
            s.write("POST /containers/create HTTP/1.0\r\nHost: docker\r\nContent-Type: application/json\r\n" \
                    "Content-Length: #{body.bytesize}\r\n\r\n#{body}")
            s.read.match?(%r{\AHTTP/1\.[01] 403 })
          end
        end
      rescue SystemCallError, Timeout::Error, IOError
        false
      end

      def osl_docker_active?
        shell_out('systemctl', 'is-active', '--quiet', 'docker').exitstatus == 0
      rescue Errno::ENOENT
        false
      end

      # The OSL repo signing key (RPM-GPG-KEY-osuosl-2024) as rpm names it once imported
      def osl_docker_authz_gpg_pubkey
        'gpg-pubkey-7a5492aa'
      end

      def osl_docker_authz_key_imported?
        shell_out('rpm', '-q', osl_docker_authz_gpg_pubkey).exitstatus == 0
      rescue Errno::ENOENT
        false
      end

      def osl_dockerd_path
        if platform?('debian')
          '/usr/sbin/dockerd'
        else
          '/usr/bin/dockerd'
        end
      end

      def ghcr_io_credentials
        data_bag_item('docker', 'ghcr-io')
      rescue Net::HTTPClientException => e
        if e.response.code == '404'
          Chef::Log.warn("Could not find databag 'docker:ghcr-io'; falling back to default attributes.")
          node['docker']['ghcr_io']
        else
          Chef::Log.fatal("Unable to load databag 'docker:ghcr-io'; exiting. Please fix the databag and try again.")
          raise
        end
      end

      # Units that load the host firewall, for docker.service's boot ordering
      def osl_docker_firewall_units
        osl_firewall_nftables? ? 'osl-firewall.service' : 'iptables.service ip6tables.service'
      end

      # Without our iptables DOCKER-USER accept, Docker's FORWARD drop would block
      # other routed traffic; distro docker.io may predate the opt-out
      def osl_docker_ip_forward_no_drop?
        osl_firewall_nftables? && osl_docker_package_name == 'docker-ce'
      end

      def osl_docker_subids?(path, user)
        ::File.exist?(path) && ::File.foreach(path).any? { |line| line.start_with?("#{user}:") }
      end

      def osl_docker_without_subids(path, user)
        ::File.foreach(path).reject { |line| line.start_with?("#{user}:") }.join
      end

      def osl_docker_userns_namespace
        remap = node['osl-docker']['userns_remap']
        remap['enabled'] ? "moby-#{remap['base']}.#{remap['base']}" : 'moby'
      end

      def osl_docker_userns_root
        remap = node['osl-docker']['userns_remap']
        root = node['osl-docker']['daemon']['data-root'] || '/var/lib/docker'
        remap['enabled'] ? "#{root}/#{remap['base']}.#{remap['base']}" : root
      end

      def osl_docker_userns_command
        remap = node['osl-docker']['userns_remap']
        "/usr/local/sbin/osl-docker-userns-subids --remap-user=#{remap['user']} " \
          "--passthrough-user=alfred --base=#{remap['base']}"
      end

      def osl_docker_userns_ordered?
        shell_out("#{osl_docker_userns_command} --check").exitstatus == 0
      rescue Errno::ENOENT
        false
      end

      # moby namespaces other than `wanted` with a task. Containers in them would survive a remap change unremapped
      # under live-restore, and `docker ps` would no longer list them.
      def osl_docker_busy_namespaces(wanted)
        list = shell_out('ctr', 'namespaces', 'ls', '-q')
        return osl_docker_shim_namespaces(wanted) unless list.exitstatus == 0
        others = list.stdout.split.grep(/\Amoby/) - [wanted]
        others.reject { |ns| shell_out!('ctr', '-n', ns, 'tasks', 'ls', '-q').stdout.strip.empty? }
      rescue Errno::ENOENT
        []
      end

      # With containerd stopped only its shims show what still runs; rootless daemons' shims are not root's
      def osl_docker_shim_namespaces(wanted)
        shims = shell_out('pgrep', '-u', '0', '-af', 'containerd-shim').stdout
        shims.scan(/ -namespace (moby\S*)/).flatten.uniq - [wanted]
      end

      def osl_docker_assert_drained(hint = nil)
        busy = osl_docker_busy_namespaces(osl_docker_userns_namespace)
        return if busy.empty?
        raise "containers are running in containerd namespace #{busy.join(', ')}, so userns-remap cannot change; " \
              "stop them first#{hint}"
      end

      # False when dockerd does not answer
      def osl_docker_userns_mismatch?
        info = shell_out('docker', 'info', '-f', '{{.DockerRootDir}}')
        info.exitstatus == 0 && info.stdout.strip != osl_docker_userns_root
      rescue Errno::ENOENT
        false
      end

      # Kernels since 5.8 print hidepid=2 as hidepid=invisible
      def osl_docker_proc_hidden?(gid)
        ::File.foreach('/proc/mounts').any? do |line|
          _, target, _, options = line.split
          next false unless target == '/proc'
          options = options.split(',')
          (options & %w(hidepid=2 hidepid=invisible)).any? && options.include?("gid=#{gid}")
        end
      end

      def osl_docker_units(units)
        units.select { |u| %w(/etc /usr/lib).any? { |d| ::File.exist?("#{d}/systemd/system/#{u}") } }
      end

      def osl_docker_user_unit_active?(user, unit)
        shell_out('systemctl', '--user', '-M', "#{user}@", 'is-active', '--quiet', unit).exitstatus == 0
      end

      # True when chage has set the expiry day, field 8 of shadow, to 0
      def osl_docker_account_expired?(user)
        ::File.foreach('/etc/shadow').any? do |line|
          fields = line.chomp.split(':', -1)
          fields.first == user && fields[7] == '0'
        end
      end

      def osl_docker_logged_in?(user)
        shell_out('loginctl', 'show-user', user).exitstatus == 0
      end

      def osl_docker_processes?(user)
        shell_out('pgrep', '-u', user).exitstatus == 0
      end

      def osl_docker_wait_for_socket(path, timeout = 30)
        timeout.times do
          return if ::File.socket?(path)
          sleep 1
        end
        raise "#{path} did not appear within #{timeout}s"
      end

      # The mirror, DNS and log limits of the main daemon; published ports stay on loopback on every network
      def osl_docker_rootless_config(daemon)
        config = daemon.to_hash.slice('dns', 'log-opts', 'registry-mirrors')
        config['ip'] = '127.0.0.1'
        config['default-network-opts'] = {
          'bridge' => { 'com.docker.network.bridge.host_binding_ipv4' => '127.0.0.1' },
        }
        config
      end
    end
  end
end

Chef::DSL::Recipe.include ::OslDocker::Cookbook::Helpers
Chef::Resource.include ::OslDocker::Cookbook::Helpers
