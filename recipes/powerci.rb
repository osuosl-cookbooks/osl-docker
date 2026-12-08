#
# Cookbook:: osl-docker
# Recipe:: powerci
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

node.override['osl-docker']['host'] = 'tcp://0.0.0.0:2375'
node.default['osl-docker']['prune']['volume_filter'] = %w(label!=preserve=true)

include_recipe 'osl-docker::default'

jenkins_nodes = search(:node, 'roles:powerci_jenkins', filter_result: { 'ipaddress' => ['ipaddress'] })
controllers = jenkins_nodes.map { |n| n['ipaddress'] }.compact.sort
Chef::Log.warn('osl-docker::powerci: no powerci_jenkins node found; closing 2375 to every source') if controllers.empty?

# Plain 2375 is reachable only from the controller; osl_only would discard allowed_ipv4
edit_resource!(:osl_firewall_docker, 'osl-docker') do
  allowed_ipv4 controllers
  allowed_ipv6 []
  osl_only false
end

directory '/etc/osl-docker'

# The sources 2375 is open to, one per line, for monitoring to compare against
file '/etc/osl-docker/api-expected' do
  content "# Managed by Chef! Changes will be overwritten.\n#{controllers.map { |ip| "#{ip}\n" }.join}"
end

# docker_volume resource does not have support for labels
execute 'docker volume create --label preserve=true ccache' do
  not_if { osl_docker_volume?('ccache') }
end
