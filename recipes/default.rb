#
# Cookbook:: osl-docker
# Recipe:: default
#
# Copyright:: 2017-2026, Oregon State University
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
include_recipe 'osl-selinux' if platform_family?('rhel')

osl_firewall_docker 'osl-docker'

osl_firewall_port 'docker_exporter' do
  service_name 'prometheus'
  ports %w(9323)
end

node.default['osl-docker']['service']['misc_opts'] = '--live-restore'
node.default['osl-docker']['service']['host'] = ['unix:///var/run/docker.sock']
node.default['osl-docker']['service']['host'] << node['osl-docker']['host'] unless node['osl-docker']['host'].nil?

yum_repository 'docker' do
  baseurl osl_docker_repo_baseurl
  gpgkey osl_docker_repo_gpgkey
  description 'Docker Stable repository'
  gpgcheck true
  enabled true
  only_if { %w(ppc64le s390x).include?(node['kernel']['machine']) && rhel? }
end

# The docker cookbook removes these alongside its repo setup since they conflict
# with docker-ce's dependencies; keep doing that where we manage the repo instead
package %w(buildah podman) do
  action :remove
  only_if { osl_docker_s390x_rhel? }
end

default_iface = node['network']['default_interface']

# Cinc 19.3's sysctl resource runs `sysctl -p`, which fails on Debian 13 without this file (base does the same).
file '/etc/sysctl.conf' do
  action :create_if_missing
end

# dockerd turns on IPv6 forwarding, and a forwarding kernel ignores RAs unless accept_ra is 2. The slash form
# keeps dotted (VLAN) interface names intact.
sysctl "net/ipv6/conf/#{default_iface}/accept_ra" do
  if node['osl-docker']['ipv6_accept_ra']
    value 2
    only_if { osl_docker_kernel_ra?(default_iface) }
  else
    action :remove
  end
end if default_iface

directory '/etc/docker'

# Docker sets FORWARD to drop when it enables forwarding itself, as on every
# nftables host at boot; keep other routed traffic (libvirt guests) flowing
node.default['osl-docker']['daemon']['ip-forward-no-drop'] = true if osl_docker_ip_forward_no_drop?

# What daemon.json held before this run, so the change can be told apart from a key dockerd can reload
node.run_state['osl_docker_daemon_json'] = ::File.exist?('/etc/docker/daemon.json') ? ::File.read('/etc/docker/daemon.json') : nil

# Before docker_service: Debian's package starts dockerd on install, and that
# start must already read this config (ip-forward-no-drop above all)
template '/etc/docker/daemon.json' do
  variables(
    config: node['osl-docker']['daemon']
  )
  not_if { node['osl-docker']['client_only'] }
  notifies :run, 'ruby_block[daemon_json_plan]', :immediately
end

# Only authorization-plugins changed: SIGHUP loads it, and a restart would stop dockerd under live CI jobs. A plugin
# that does not answer makes dockerd exit on that SIGHUP, so the key is removed again and the run fails.
ruby_block 'daemon_json_plan' do
  action :nothing
  block do
    path = '/etc/docker/daemon.json'
    plan = osl_docker_daemon_json_plan(node.run_state['osl_docker_daemon_json'], ::File.read(path))
    node.run_state['osl_docker_daemon_plan'] = plan
    if plan[:authz] && osl_docker_authz_key?(::File.read(path)) && !osl_docker_authz_probe
      osl_docker_strip_authz_key(path)
      raise 'osl-docker-authz does not answer on /run/osl-docker-authz/authz.sock; authorization-plugins removed from daemon.json'
    end
  end
  notifies :reload, 'systemd_unit[docker.service]', :immediately
  notifies :run, 'ruby_block[daemon_json_restart]', :immediately
end

systemd_unit 'docker.service' do
  action :nothing
  only_if { node.run_state.dig('osl_docker_daemon_plan', :reload) }
end

# Where osl-docker::userns_remap is in the run, its caller restarts dockerd right after docker_service
ruby_block 'daemon_json_restart' do
  action :nothing
  block {}
  only_if do
    node.run_state.dig('osl_docker_daemon_plan', :restart) &&
      !(node.run_state['osl_docker_userns_managed'] && node.run_state.dig('osl_docker_daemon_plan', :userns))
  end
  notifies :restart, 'docker_service[default]'
end

docker_service 'default' do
  node['osl-docker']['service'].each do |key, value|
    send(key.to_sym, value)
  end
  setup_docker_repo osl_docker_setup_repo?
  package_name osl_docker_package_name
  service_manager osl_docker_service_manager
  if node['osl-docker']['tls'] && ::File.exist?('/etc/docker/ssl/key.pem')
    tls_verify true
    tls_ca_cert '/etc/docker/ssl/ca.pem'
    tls_server_cert '/etc/docker/ssl/server.pem'
    tls_server_key '/etc/docker/ssl/server-key.pem'
    tls_client_cert '/etc/docker/ssl/cert.pem'
    tls_client_key '/etc/docker/ssl/key.pem'
  end
  if node['osl-docker']['client_only']
    action [:create, :stop]
  elsif !node['osl-docker']['tls'] || ::File.exist?('/etc/docker/ssl/key.pem')
    action [:create, :start]
  else
    action [:create]
  end
end

directory '/etc/docker/ssl' do
  owner 'root'
  group 'docker'
  mode '0750'
  recursive true
  only_if { node['osl-docker']['tls'] }
  notifies :restart, 'docker_service[default]'
end

certificate_manage "server-#{node['fqdn'].tr('.', '-')}" do
  data_bag node['osl-docker']['data_bag']
  cert_path '/etc/docker/ssl'
  chain_file 'ca.pem'
  cert_file 'server.pem'
  key_file 'server-key.pem'
  owner 'root'
  group 'docker'
  create_subfolders false
  only_if { node['osl-docker']['tls'] }
  notifies :restart, 'docker_service[default]'
end

certificate_manage "client-#{node['fqdn'].tr('.', '-')}" do
  data_bag node['osl-docker']['data_bag']
  cert_path '/etc/docker/ssl'
  chain_file 'ca.pem'
  cert_file 'cert.pem'
  key_file 'key.pem'
  owner 'root'
  group 'docker'
  create_subfolders false
  only_if { node['osl-docker']['tls'] }
  notifies :restart, 'docker_service[default]'
end

if node['osl-docker']['host'] # use if instead of not_if to fix nil value validation
  osl_shell_environment 'DOCKER_HOST' do
    value node['osl-docker']['host']
  end
else
  osl_shell_environment 'DOCKER_HOST' do
    action :remove
  end
end

osl_shell_environment 'DOCKER_TLS_VERIFY' do
  value '1'
  only_if { node['osl-docker']['tls'] }
  notifies :restart, 'docker_service[default]'
end

osl_shell_environment 'DOCKER_CERT_PATH' do
  value '/etc/docker/ssl'
  only_if { node['osl-docker']['tls'] }
  notifies :restart, 'docker_service[default]'
end

volume_filter = []
unless node['osl-docker']['prune']['volume_filter'].empty?
  node['osl-docker']['prune']['volume_filter'].each do |f|
    volume_filter << "--filter #{f}"
  end
end

cron 'docker_prune_volumes' do
  minute '15'
  command "/usr/bin/docker volume prune -f #{volume_filter.join(' ')} > /dev/null"
  not_if { node['osl-docker']['client_only'] }
end

cron 'docker_prune_containers' do
  minute '20'
  command '/usr/bin/docker container prune -f --filter until=4h > /dev/null'
  not_if { node['osl-docker']['client_only'] }
end

image_filter = volume_filter.dup
image_filter << "--filter until=#{node['osl-docker']['prune']['until']}" if node['osl-docker']['prune']['until']

cron 'docker_prune_images' do
  minute '45'
  hour '2'
  weekday '0'
  command "/usr/bin/docker system prune -a -f #{image_filter.join(' ')} > /dev/null"
  not_if { node['osl-docker']['client_only'] }
end

# An iptables restart flushes Docker's rules, so restart Docker with it; nftables
# reloads never touch them. After= lives in 'ldap', which resets After=
osl_systemd_unit_drop_in 'iptables-fix' do
  unit_name 'docker.service'
  content({
            'Unit' => {
              'PartOf' => 'iptables.service ip6tables.service',
            },
          })
  action osl_firewall_nftables? ? :delete : :create
end

if osl_docker_package_name == 'docker.io'
  osl_systemd_unit_drop_in 'misc-opts' do
    unit_name 'docker.service'
    content <<~EOC
      [Service]
      ExecStart=
      ExecStart=#{osl_dockerd_path} -H fd:// --containerd=/run/containerd/containerd.sock #{node['osl-docker']['service']['misc_opts']}
    EOC
  end
else
  osl_systemd_unit_drop_in 'misc-opts' do
    unit_name 'docker.service'
    action :delete
  end
end

# Starting mid-restore half-restores the default bridge under --live-restore, and new
# containers then fail with "network <id> does not exist" (moby/moby#52642)
osl_systemd_unit_drop_in 'ldap' do
  unit_name 'docker.service'
  content <<~EOC
    [Unit]
    After=
    After=network-online.target docker.socket firewalld.service containerd.service sssd.service
    After=#{osl_docker_firewall_units}
  EOC
end

# This rule prevents docker apps from accessing anything on the host and gets fixed on the iptables restart. However
# that doesn't happen until the end. So let's remove it by hand here.
rule_to_remove = '-j REJECT --reject-with icmp-host-prohibited'

execute 'remove_docker_transient_input_reject' do
  command "iptables -D INPUT #{rule_to_remove}"
  only_if "iptables -C INPUT #{rule_to_remove} 2>/dev/null"
end
