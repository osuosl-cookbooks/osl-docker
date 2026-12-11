#
# Cookbook:: osl-docker
# Recipe:: authz
#
# Copyright:: 2026, Oregon State University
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

# Include before osl-docker::default: the plugin socket must answer before default.rb writes daemon.json
if node['osl-docker']['authz']['enabled']
  if run_context.loaded_recipe?('osl-docker::default')
    raise 'osl-docker::authz must be included before osl-docker::default, or daemon.json has no authorization-plugins'
  end

  include_recipe 'yum-osuosl'

  # dnf stops at an unimported key; nothing from the osuosl repo has been installed on these guests yet. The
  # key id is the 2024 key's, which EL9 and EL10 use.
  execute "rpm --import #{default_gpgkey}" do
    not_if { osl_docker_authz_key_imported? }
    only_if { node['platform_version'].to_i >= 9 }
  end

  # Optional staging repo for a build not yet published; no suite sets it now
  yum_repository 'osl-docker-authz-staging' do
    description 'osl-docker-authz staging'
    baseurl node['osl-docker']['authz']['repo_baseurl']
    gpgkey default_gpgkey
    gpgcheck true
    only_if { node['osl-docker']['authz']['repo_baseurl'] }
  end

  # The RPM restarts only the plugin service on an upgrade, never the socket or dockerd
  package 'osl-docker-authz' do
    action :upgrade
  end

  systemd_unit 'osl-docker-authz.socket' do
    action [:enable, :start]
  end

  systemd_unit 'osl-docker-authz.service' do
    action :nothing
  end

  # The shipped unit has no root flag; another root is a drop-in that resets ExecStart
  workspace_root = node['osl-docker']['authz']['workspace_root']
  osl_systemd_unit_drop_in 'workspace-root' do
    unit_name 'osl-docker-authz.service'
    content <<~EOC
      [Service]
      ExecStart=
      ExecStart=/usr/sbin/osl-docker-authz -workspace-root #{workspace_root}
    EOC
    action workspace_root == '/home/alfred/jenkins/workspace' ? :delete : :create
    notifies :restart, 'systemd_unit[osl-docker-authz.service]'
  end

  # Sorts after the 'ldap' drop-in, which resets After=. Wants= and not Requires=, so restarting the socket
  # never restarts dockerd.
  osl_systemd_unit_drop_in 'osl-authz' do
    unit_name 'docker.service'
    content <<~EOC
      [Unit]
      Wants=osl-docker-authz.socket
      After=osl-docker-authz.socket
    EOC
  end

  # osl-prometheus owns /var/lib/node_exporter; the script exits 1 on a missing directory
  cookbook_file '/usr/local/sbin/osl-docker-authz-metrics.rb' do
    source 'authz/osl-docker-authz-metrics.rb'
    mode '0750'
  end

  systemd_unit 'osl-docker-authz-metrics.service' do
    content <<~EOU
      # Managed by Chef! Changes will be overwritten.
      [Unit]
      Description=Export the Docker authz plugin state to the node_exporter textfile collector

      [Service]
      Type=oneshot
      ExecStart=/usr/local/sbin/osl-docker-authz-metrics.rb
    EOU
    action :create
  end

  systemd_unit 'osl-docker-authz-metrics.timer' do
    content <<~EOU
      # Managed by Chef! Changes will be overwritten.
      [Unit]
      Description=Probe the Docker authz plugin every minute

      [Timer]
      OnCalendar=minutely
      AccuracySec=5s

      [Install]
      WantedBy=timers.target
    EOU
    action [:create, :enable, :start]
  end

  node.default['osl-docker']['daemon']['authorization-plugins'] = %w(osl-authz)
else
  # Gate off: default.rb drops the key from daemon.json and reloads dockerd, then the package may go
  osl_systemd_unit_drop_in 'workspace-root' do
    unit_name 'osl-docker-authz.service'
    action :delete
  end

  osl_systemd_unit_drop_in 'osl-authz' do
    unit_name 'docker.service'
    action :delete
  end

  # Leave no stale series behind: a frozen timestamp would fire the stale alert for ever
  systemd_unit 'osl-docker-authz-metrics.timer' do
    action [:stop, :disable, :delete]
  end

  systemd_unit 'osl-docker-authz-metrics.service' do
    action :delete
  end

  %w(/usr/local/sbin/osl-docker-authz-metrics.rb /var/lib/node_exporter/osl_docker_authz.prom).each do |f|
    file f do
      action :delete
    end
  end
end
