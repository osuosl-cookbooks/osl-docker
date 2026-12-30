# Turns the rootless daemon on, with a throwaway key pair to prove the sshd login
key = '/root/rootless_test'

Mixlib::ShellOut.new('ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key).run_command.error! unless ::File.exist?(key)

node.default['osl-docker']['rootless']['enabled'] = true
node.default['osl-docker']['rootless']['public_key'] = ::File.read("#{key}.pub").strip
# What base sets on the real guests, so the login lands in the account's slice
node.default['openssh']['server']['use_p_a_m'] = 'yes'

# Stands in for base's monitoring user, which has to keep seeing processes
user 'nrpe' do
  system true
  shell '/sbin/nologin'
end

# Stands in for node_exporter's user, whose process collector reads every /proc entry
user 'prometheus' do
  system true
  shell '/sbin/nologin'
end

package 'polkit'

include_recipe 'openssh'
