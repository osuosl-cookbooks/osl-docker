#
# Cookbook:: osl-docker
# Recipe:: ibmz_ci
#
# Copyright:: 2018-2026, Oregon State University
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
node.default['osl-docker']['prune']['volume_filter'] = %w(label!=preserve=true)

node.default['osl-docker']['authz']['enabled'] = true

include_recipe 'osl-docker::authz'
include_recipe 'osl-docker::userns_remap'
include_recipe 'osl-docker::default'

# A userns-remap change needs a restart before anything below talks to dockerd. Asking the running daemon also
# repairs a run that wrote daemon.json and then died.
ruby_block 'docker_userns_restart' do
  block do
    osl_docker_assert_drained('; daemon.json already holds the change, so any later dockerd restart applies it')
    node.run_state['osl_docker_daemon_plan'][:restart] = false if node.run_state['osl_docker_daemon_plan']
  end
  only_if { node.run_state.dig('osl_docker_daemon_plan', :userns) || osl_docker_userns_mismatch? }
  notifies :restart, 'docker_service[default]', :immediately
end

ruby_block 'docker_userns_enforced' do
  block { raise "dockerd does not run from #{osl_docker_userns_root}, so userns-remap is not as configured" }
  only_if { osl_docker_userns_mismatch? }
end

# The daemon only listens on the unix socket, so no source may reach 2375/2376
edit_resource!(:osl_firewall_docker, 'osl-docker') do
  allowed_ipv4 []
  allowed_ipv6 []
  osl_only false
end

# An unchanged template triggers no reload, so ask dockerd: reload once if it allows a privileged create, then
# fail if it still does. A queued restart loads the key itself, and a plugin that does not answer must not be reloaded.
ruby_block 'docker_authz_reload' do
  block { shell_out!('systemctl', 'reload', 'docker') }
  only_if do
    node['osl-docker']['authz']['enabled'] && !node.run_state.dig('osl_docker_daemon_plan', :restart) &&
      osl_docker_active? && !osl_docker_authz_enforcing?(10) && osl_docker_authz_probe
  end
end

ruby_block 'docker_authz_enforced' do
  block { raise 'dockerd does not enforce osl-docker-authz: a privileged create was not refused' }
  only_if do
    node['osl-docker']['authz']['enabled'] && !node.run_state.dig('osl_docker_daemon_plan', :restart) &&
      osl_docker_active? && !osl_docker_authz_enforcing?(10)
  end
end

# The Jenkins agents log in as alfred (created by osl-jenkins::default). Docker access is root-equivalent on the guest,
# so the group is the only way alfred reaches the socket; it gets no sudo.
group 'docker' do
  members %w(alfred)
  append true
  only_if { osl_docker_user?('alfred') }
end

# docker_volume resource does not have support for labels
execute 'docker volume create --label preserve=true ccache' do
  not_if { osl_docker_volume?('ccache') }
end

# Last, so that nothing the rootless account does can stop the checks above
include_recipe 'osl-docker::rootless'

# useradd re-sorts /etc/subuid and subgid, so the account rootless creates moves the remap user's lines
execute 'order docker userns ids after rootless' do
  command lazy { osl_docker_userns_command }
  only_if { node['osl-docker']['userns_remap']['enabled'] }
  not_if { osl_docker_userns_ordered? }
end
