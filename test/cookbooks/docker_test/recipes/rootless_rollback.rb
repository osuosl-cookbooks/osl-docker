# The first converge runs with the rootless daemon and every later one with the gate off, to prove the rollback
seen = '/var/lib/docker_test_rootless_seen'

node.override['osl-docker']['rootless']['enabled'] = false if ::File.exist?(seen)

file seen
