#
# Cookbook:: osl-docker
# Recipe:: userns_remap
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

# Include before osl-docker::default, which writes daemon.json; the caller restarts dockerd after it
remap = node['osl-docker']['userns_remap']
script = '/usr/local/sbin/osl-docker-userns-subids'

if run_context.loaded_recipe?('osl-docker::default')
  raise 'osl-docker::userns_remap must be included before osl-docker::default'
end

node.run_state['osl_docker_userns_managed'] = true

# Before anything is written, gate on or off
ruby_block 'docker_userns_drain_check' do
  block { osl_docker_assert_drained }
  only_if { osl_docker_busy_namespaces(osl_docker_userns_namespace).any? }
end

if remap['enabled']
  # A system user is given no subordinate ids of its own
  user remap['user'] do
    system true
    shell '/sbin/nologin'
    manage_home false
  end

  cookbook_file script do
    source 'userns/osl-docker-userns-subids'
    mode '0755'
  end

  execute 'order docker userns ids' do
    command osl_docker_userns_command
    not_if { osl_docker_userns_ordered? }
  end

  # A later useradd re-sorts the files, so put the order back before every start
  osl_systemd_unit_drop_in 'userns' do
    unit_name 'docker.service'
    content <<~EOC
      [Service]
      ExecStartPre=#{osl_docker_userns_command}
    EOC
  end

  node.default['osl-docker']['daemon']['userns-remap'] = remap['user']
else
  # default.rb drops the daemon.json key; the ids and the remapped data stay
  osl_systemd_unit_drop_in 'userns' do
    unit_name 'docker.service'
    action :delete
  end

  file script do
    action :delete
  end
end
