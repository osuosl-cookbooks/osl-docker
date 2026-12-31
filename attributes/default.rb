default['osl-docker']['service'] = {}
default['osl-docker']['daemon'] =
  {
    'metrics-addr' => '0.0.0.0:9323',
    'experimental' => true,
    'ip6tables' => true,
    'dns' => %w(140.211.166.130 140.211.166.131 216.165.191.54),
    'log-opts' => {
      'max-size' => '100m',
      'max-file' => '10',
    },
    'registry-mirrors' => %w(https://registry.osuosl.org),
  }
default['osl-docker']['prune']['volume_filter'] = []
# Age limit for the weekly image prune, e.g. '168h'; nil prunes every unused image.
default['osl-docker']['prune']['until'] = nil
default['osl-docker']['tls'] = false
default['osl-docker']['host'] = node['osl-docker']['tls'] ? 'tcp://127.0.0.1:2376' : nil
default['osl-docker']['data_bag'] = 'docker'
default['osl-docker']['client_only'] = false
default['osl-docker']['setup_repo'] = true
default['osl-docker']['ipv6_accept_ra'] = true

# Docker authorization plugin (osl-docker::authz): the gate only turns on in ibmz_ci. repo_baseurl is an optional
# staging yum repo for a build not yet published; no suite sets it now.
default['osl-docker']['authz']['enabled'] = false
default['osl-docker']['authz']['repo_baseurl'] = nil
# Bind mounts the plugin allows; keep it equal to the plugin's own default so no systemd drop-in is written
default['osl-docker']['authz']['workspace_root'] = '/home/alfred/jenkins/workspace'

# Rootless dockerd for one extra CI account (osl-docker::rootless), outside the authz plugin; only ibmz_ci reads it
default['osl-docker']['rootless']['enabled'] = false
default['osl-docker']['rootless']['user'] = 'strimzi'
default['osl-docker']['rootless']['uid'] = 10010
# The Jenkins controller's SSH public key for that account
default['osl-docker']['rootless']['public_key'] = nil
default['osl-docker']['rootless']['cpu_quota'] = '200%'
default['osl-docker']['rootless']['memory_max'] = '16G'
# Group that still sees every process once /proc has hidepid=2, and who goes in it
default['osl-docker']['rootless']['hidepid_gid'] = 10011
default['osl-docker']['rootless']['hidepid_users'] = %w(nrpe nagios polkitd prometheus)

# userns-remap for the ibmz_ci dockerd (osl-docker::userns_remap): container root becomes uid `base`, and the
# Jenkins account alfred keeps its own uid
default['osl-docker']['userns_remap']['enabled'] = false
default['osl-docker']['userns_remap']['user'] = 'dockremap'
default['osl-docker']['userns_remap']['base'] = 1_000_000
