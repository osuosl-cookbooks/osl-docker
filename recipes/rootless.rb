#
# Cookbook:: osl-docker
# Recipe:: rootless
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

# A second, rootless dockerd for an account that runs third-party code (Strimzi CI), outside the authz
# plugin. strimzi owns its home, so root writes nothing there: a symlink would steer the write.
rootless = node['osl-docker']['rootless']
user_name = rootless['user']
uid = rootless['uid']
view_gid = rootless['hidepid_gid']
socket = "/run/user/#{uid}/docker.sock"
config = "/etc/docker-rootless/#{user_name}.json"
keys = "/etc/ssh/authorized_keys.d/#{user_name}"
unit = 'docker-rootless.service'
unit_file = "/etc/systemd/user/#{unit}"
wants = "/etc/systemd/user/default.target.wants/#{unit}"
bus = "/run/user/#{uid}/bus"
# Chef's systemd_unit with a user inherits the caller's XDG_RUNTIME_DIR, which systemctl refuses
user_ctl = "systemctl --user -M #{user_name}@"
prune = '/usr/local/sbin/osl-docker-rootless-prune'
metrics = '/usr/local/sbin/osl-docker-rootless-metrics.rb'
prom = '/var/lib/node_exporter/osl_docker_rootless.prom'

# Running services keep their old groups until restarted
hidepid_units = %w(polkit.service nrpe.service node_exporter.service)

if rootless['enabled']
  package %w(docker-ce-rootless-extras slirp4netns)

  # Neither account may see the other's command lines. nrpe, polkit and node_exporter's process collector still
  # have to see processes, and logind needs the group too (systemd does not support hidepid without it).
  group 'procview' do
    gid view_gid
    system true
    members lazy { rootless['hidepid_users'].select { |u| osl_docker_user?(u) } }
    append true
    notifies :run, 'execute[restart hidepid group services]', :immediately
  end

  execute 'restart hidepid group services' do
    command lazy { "systemctl try-restart #{osl_docker_units(hidepid_units).join(' ')}" }
    only_if { osl_docker_units(hidepid_units).any? }
    action :nothing
  end

  osl_systemd_unit_drop_in 'procview' do
    unit_name 'systemd-logind.service'
    content({ 'Service' => { 'SupplementaryGroups' => 'procview' } })
    notifies :restart, 'service[systemd-logind]', :immediately
  end

  service 'systemd-logind' do
    action :nothing
  end

  # base::hidepid only takes effect at the next boot, so remount as well
  mount '/proc' do
    device 'proc'
    fstype 'proc'
    options "defaults,hidepid=2,gid=#{view_gid}"
    pass 0
    action :enable
  end

  execute 'remount /proc with hidepid' do
    command "mount -o remount,hidepid=2,gid=#{view_gid} /proc"
    not_if { osl_docker_proc_hidden?(view_gid) }
  end

  user user_name do
    uid uid
    shell '/bin/bash'
    manage_home true
  end

  # Turning the gate off expires the account
  execute "chage -E -1 #{user_name}" do
    only_if { osl_docker_account_expired?(user_name) }
  end

  # With subordinate ids the Jenkins user's jobs could start their own daemon outside the authz plugin
  %w(/etc/subuid /etc/subgid).each do |f|
    file f do
      content lazy { osl_docker_without_subids(f, 'alfred') }
      only_if { osl_docker_subids?(f, 'alfred') }
    end
  end

  # sshd reads the key from a root-owned file, so jobs cannot add keys of their own
  node.default['openssh']['server']['match']["User #{user_name}"] = { 'authorized_keys_file' => keys }

  directory '/etc/ssh/authorized_keys.d' do
    mode '0755'
  end

  file keys do
    content "# Managed by Chef! Changes will be overwritten.\n#{rootless['public_key']}\n"
  end

  # runc has the user manager read /proc entries it does not own when it starts a container
  osl_systemd_unit_drop_in 'delegate' do
    unit_name "user@#{uid}.service"
    content({ 'Service' => { 'Delegate' => 'cpu cpuset io memory pids', 'SupplementaryGroups' => 'procview' } })
    notifies :run, 'execute[restart rootless user manager]', :immediately
  end

  execute 'restart rootless user manager' do
    command "systemctl try-restart user@#{uid}.service"
    action :nothing
  end

  # Covers the Jenkins agent, the daemon and every container it runs
  osl_systemd_unit_drop_in 'limits' do
    unit_name "user-#{uid}.slice"
    content({ 'Slice' => { 'CPUQuota' => rootless['cpu_quota'], 'MemoryMax' => rootless['memory_max'] } })
  end

  directory '/etc/docker-rootless' do
    mode '0755'
  end

  file config do
    content "#{JSON.pretty_generate(osl_docker_rootless_config(node['osl-docker']['daemon']))}\n"
    notifies :run, 'execute[restart rootless docker]'
  end

  execute "loginctl enable-linger #{user_name}" do
    creates "/var/lib/systemd/linger/#{user_name}"
  end

  # Lingering starts it at boot; start it here when a job has stopped it
  service "user@#{uid}.service" do
    action :start
    timeout 60
    ignore_failure true
  end

  ruby_block 'wait for the rootless user manager' do
    block { osl_docker_wait_for_socket(bus) }
    not_if { ::File.socket?(bus) }
  end

  execute 'reload rootless user units' do
    command "#{user_ctl} daemon-reload"
    timeout 60
    ignore_failure true
    action :nothing
  end

  file unit_file do
    content <<~EOU
      # Managed by Chef! Changes will be overwritten.
      [Unit]
      Description=Rootless Docker daemon for #{user_name}
      ConditionUser=#{user_name}
      StartLimitIntervalSec=60
      StartLimitBurst=3

      [Service]
      Environment=PATH=/usr/bin:/usr/sbin:/bin:/sbin
      Environment=DOCKERD_ROOTLESS_ROOTLESSKIT_NET=slirp4netns
      ExecStart=/usr/bin/dockerd-rootless.sh --config-file=#{config}
      ExecReload=/bin/kill -s HUP $MAINPID
      TimeoutSec=0
      RestartSec=2
      Restart=always
      LimitNOFILE=infinity
      LimitNPROC=infinity
      LimitCORE=infinity
      TasksMax=infinity
      Delegate=yes
      Type=notify
      NotifyAccess=all
      KillMode=mixed

      [Install]
      WantedBy=default.target
    EOU
    notifies :run, 'execute[reload rootless user units]', :immediately
    notifies :run, 'execute[restart rootless docker]'
  end

  # Enabled by hand in /etc, as `systemctl --user enable` would write under the account's home
  directory ::File.dirname(wants) do
    mode '0755'
  end

  link wants do
    to unit_file
  end

  execute 'start rootless docker' do
    command "#{user_ctl} start #{unit}"
    timeout 120
    ignore_failure true
    not_if { osl_docker_user_unit_active?(user_name, unit) }
  end

  execute 'restart rootless docker' do
    command "#{user_ctl} try-restart #{unit}"
    timeout 120
    ignore_failure true
    action :nothing
  end

  cookbook_file prune do
    source 'rootless/osl-docker-rootless-prune'
    mode '0755'
  end

  # The jobs turn Ryuk off, so nothing else removes what they leave behind
  docker_host = "DOCKER_HOST=unix://#{socket}"
  cron 'docker_rootless_prune' do
    user user_name
    minute '25'
    command "#{docker_host} #{prune} > /dev/null"
  end

  cron 'docker_rootless_prune_images' do
    user user_name
    minute '45'
    hour '3'
    weekday '0'
    command "#{docker_host} /usr/bin/docker image prune -a -f --filter until=720h > /dev/null"
  end

  # osl-prometheus owns /var/lib/node_exporter; the script exits 1 on a missing directory
  cookbook_file metrics do
    source 'rootless/osl-docker-rootless-metrics.rb'
    mode '0750'
  end

  systemd_unit 'osl-docker-rootless-metrics.service' do
    content <<~EOU
      # Managed by Chef! Changes will be overwritten.
      [Unit]
      Description=Export the rootless Docker daemon state to the node_exporter textfile collector

      [Service]
      Type=oneshot
      ExecStart=#{metrics} --socket=#{socket}
    EOU
    action :create
  end

  systemd_unit 'osl-docker-rootless-metrics.timer' do
    content <<~EOU
      # Managed by Chef! Changes will be overwritten.
      [Unit]
      Description=Probe the rootless Docker daemon every minute

      [Timer]
      OnCalendar=minutely
      AccuracySec=5s

      [Install]
      WantedBy=timers.target
    EOU
    action [:create, :enable, :start]
  end
# Gate off, only where it was on: keeps the user, its data and the packages, and alfred stays without ids
elsif osl_docker_user?(user_name)
  # Without the Match block its own keys would work again, so expire the account first
  execute "chage -E 0 #{user_name}" do
    not_if { osl_docker_account_expired?(user_name) }
  end

  execute "crontab -r -u #{user_name}" do
    only_if { ::File.exist?("/var/spool/cron/#{user_name}") }
  end

  execute "loginctl disable-linger #{user_name}" do
    only_if { ::File.exist?("/var/lib/systemd/linger/#{user_name}") }
  end

  execute "loginctl terminate-user #{user_name}" do
    only_if { osl_docker_logged_in?(user_name) }
  end

  execute "pkill -KILL -u #{user_name}" do
    returns [0, 1]
    only_if { osl_docker_processes?(user_name) }
  end

  execute 'remount /proc without hidepid' do
    command 'mount -o remount,hidepid=0,gid=0 /proc'
    only_if { osl_docker_proc_hidden?(view_gid) }
  end

  mount '/proc' do
    device 'proc'
    fstype 'proc'
    action :disable
  end

  link wants do
    action :delete
  end

  file unit_file do
    action :delete
  end

  osl_systemd_unit_drop_in 'procview' do
    unit_name 'systemd-logind.service'
    action :delete
  end

  osl_systemd_unit_drop_in 'delegate' do
    unit_name "user@#{uid}.service"
    action :delete
  end

  osl_systemd_unit_drop_in 'limits' do
    unit_name "user-#{uid}.slice"
    action :delete
  end

  # Leave no stale series behind: a frozen timestamp would fire the stale alert for ever
  systemd_unit 'osl-docker-rootless-metrics.timer' do
    action [:stop, :disable, :delete]
  end

  systemd_unit 'osl-docker-rootless-metrics.service' do
    action :delete
  end

  [keys, config, prune, metrics, prom].each do |f|
    file f do
      action :delete
    end
  end
end
