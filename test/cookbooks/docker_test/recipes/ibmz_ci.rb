# Stands in for osl-jenkins::default, which creates alfred before osl-docker::ibmz_ci on the s390x guests
user 'alfred' do
  shell '/bin/bash'
  manage_home true
end

# osl-prometheus creates this on the real guests; the authz metrics script needs it
directory '/var/lib/node_exporter' do
  recursive true
end
