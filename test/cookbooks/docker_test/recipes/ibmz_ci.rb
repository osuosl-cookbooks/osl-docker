# Stands in for osl-jenkins::default, which creates alfred before osl-docker::ibmz_ci on the s390x guests
user 'alfred' do
  shell '/bin/bash'
  manage_home true
end
