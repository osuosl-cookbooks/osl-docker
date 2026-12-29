# Stands in for osl-jenkins::default, which creates alfred before osl-docker::ibmz_ci on the s390x guests
group 'alfred' do
  gid 10000
end

user 'alfred' do
  uid 10000
  gid 10000
  shell '/bin/bash'
  manage_home true
end

# Containers run as the owner of the workspace root
%w(/home/alfred/jenkins /home/alfred/jenkins/workspace).each do |d|
  directory d do
    owner 'alfred'
    group 'alfred'
  end
end

# osl-prometheus creates this on the real guests; the authz metrics script needs it
directory '/var/lib/node_exporter' do
  recursive true
end
