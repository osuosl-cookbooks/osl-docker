osl-docker Cookbook
===================

OSL wrapper cookbook using [docker](https://supermarket.chef.io/cookbooks/docker) as a base. It installs the docker
package from Docker Inc. and starts the docker service.

Requirements
------------
#### Platforms
- AlmaLinux 8, 9, 10
- Debian 12
- Ubuntu 24.04

- Chef 12.18.x or higher

Attributes
----------

- ``node['osl-docker']['package']`` -- Key/value hash which directly relates to the ``docker_installation_package``
  resource.
- ``node['osl-docker']['service'] `` -- Key/value hash which directly relates to the ``docker_service``.
- ``node['osl-docker']['tls']`` -- Boolean for enabling TLS for the docker service. Default: ``false``
- ``node['osl-docker']['data_bag']`` -- Name of the data bag to find the TLS certificates. Default: ``docker``
- ``node['osl-docker']['ipv6_accept_ra']`` -- Keep honouring IPv6 router advertisements on the default interface
  once dockerd enables forwarding (see `osl-docker::default`). Set to ``false`` to keep a host IPv4-only.
  Default: ``true``
- ``node['osl-docker']['prune']['volume_filter']`` -- Filters (``label!=preserve=true``) added to the hourly volume prune
  and the weekly ``docker system prune -a``. Default: ``[]``
- ``node['osl-docker']['prune']['until']`` -- Age limit for the weekly ``docker system prune -a`` (``--filter until=``),
  so images, containers and networks younger than this survive it. Docker dates an image by its pull on the containerd
  image store and by its build on overlay2, never by its last use. Default: ``nil`` (prune every unused image)
- ``node['osl-docker']['authz']['enabled']`` -- Turn on `osl-docker::authz`, which only `osl-docker::ibmz_ci` includes.
  Default: ``false``
- ``node['osl-docker']['authz']['workspace_root']`` -- The directory the plugin allows bind mounts under. Any other
  value writes a drop-in that passes it to the plugin. Default: ``/home/alfred/jenkins/workspace``, the plugin's own
- ``node['osl-docker']['authz']['repo_baseurl']`` -- An optional staging yum repo for a plugin build not yet published;
  production nodes never set it. Default: ``nil``
- ``node['osl-docker']['userns_remap']['enabled']`` -- Turn on user namespace remapping in `osl-docker::userns_remap`,
  which only `osl-docker::ibmz_ci` includes. Default: ``false``
- ``node['osl-docker']['userns_remap']['user']`` (``dockremap``) and ``['base']`` (``1000000``) -- the account that
  holds the subordinate ids, and the host uid container root becomes.

For example, if you wish to set the package version you could do the following:

``` ruby
node['osl-docker']['package']['version'] = '1.13.1'
```

If you wish to have have docker to listen on TCP instead of a socket, you can do the following:

``` ruby
node['osl-docker']['service']['host'] = 'tcp://0.0.0.0:2375'
```

A TCP listener is plain text with no authentication, so anyone who reaches the port controls the host. Set it only
behind a firewall rule or with TLS (below). The `osl-docker::ibmz_ci` recipe listens on the unix socket only and opens
no firewall rule for 2375 or 2376; it adds the `alfred` user (from `osl-jenkins::default`, when it exists) to the
`docker` group so the Jenkins agents can run builds, without sudo; it also removes any `DOCKER_HOST` export left in
`/etc/profile.d` by an older run. When ``node['osl-docker']['host']`` is unset, the default recipe removes that file.

The `osl-docker::powerci` recipe keeps plain 2375, but the firewall accepts only the address of the node with the
`powerci_jenkins` role (found with a Chef search). With no such node the port is closed to every source. The sources
it is open to are listed in `/etc/osl-docker/api-expected`, one per line after a comment header.

TLS
---

If you wish to enable TLS for the docker daemon, you need to set the ``node['osl-docker']['tls']`` attribute to
``true`` and also create TWO data bag items using the FQDN of the host as part of the name (replacing periods with
dashes). One data bag item is for the server certificates and the other is for the client certificates. These all need
to be created from a certificate authority that we manage internally using easy-rsa.

For example, if we created certificates for foo.example.org, we would create a one data bag item named
``server-foo-example-org.json`` which includes the CA cert (as the ``chain_file``), cert and key for the server. Then
you also need to create a data bag item named ``client-foo-example-org.json`` which contains the client certs.  The CA
cert should be the same for this one as well.

Here's an example of what should be in the encrypted data bag item (without showing any certs).

Server data bag item:

``` json
{
  "cert": "<server cert>",
  "chain": "<CA cert>",
  "id": "server-foo-example-org",
  "key": "<server key>"
}
```

Client data bag item:

``` json
{
  "cert": "<client cert>",
  "chain": "<CA cert>",
  "id": "client-foo-example-org",
  "key": "<client key>"
}
```

Usage
-----
#### osl-docker::default

Installs Docker from Docker Inc's repo and starts the docker service

dockerd enables IPv6 forwarding, and a forwarding kernel ignores router advertisements, so a host that gets its
IPv6 address by kernel SLAAC loses its IPv6 default route, or never gets an address when dockerd starts before the
first RA. When the kernel handles RAs on the default interface (`accept_ra` is not `0`), this recipe sets
`net/ipv6/conf/<interface>/accept_ra` to `2` so RAs keep being honoured. Interfaces where NetworkManager handles RAs
itself (`accept_ra` is `0`) are left alone. A host on a network that sends RAs gains IPv6 on its next converge; set
``node['osl-docker']['ipv6_accept_ra']`` to ``false`` to prevent that.

Setting the attribute to ``false`` on a host that already converged removes the persisted setting, which takes effect
at the next boot. To drop IPv6 immediately, also run:

``` console
sysctl -w net/ipv6/conf/<interface>/accept_ra=1
ip -6 addr flush dev <interface> scope global dynamic
```

Without the flush, the SLAAC address outlives its default route (the routers checked so far advertise a 60 second
router lifetime) and Nagios keeps checking an address the host can no longer answer on.

How docker.service is tied to the host firewall follows the node's `osl-firewall` backend
(`node['osl-firewall']['backend']`):

| | `iptables` (default) | `nftables` |
|---|---|---|
| `PartOf=` | `iptables.service ip6tables.service`, because an iptables restart flushes Docker's rules | none: osl-firewall's nftables reloads never touch them |
| `After=` | `iptables.service ip6tables.service` | `osl-firewall.service` |
| `daemon.json` | unchanged | `ip-forward-no-drop: true` with docker-ce |

Docker sets the iptables `FORWARD` policy to drop whenever it enables IP forwarding itself, which on nftables hosts
happens at every boot. On iptables hosts osl-firewall's `DOCKER-USER` accept rule hides that; on nftables hosts
`ip-forward-no-drop` keeps other routed traffic, such as libvirt guests on CI runners, flowing. The distro
`docker.io` package (riscv64 and ppc64le Debian) may predate the option, so it is set only with docker-ce. A host
switched to nftables restarts Docker once for the `daemon.json` change; `--live-restore` keeps containers running.

#### osl-docker::authz

Installs `osl-docker-authz`, a Docker authorization plugin that refuses every API request outside a short allowlist,
so a build user in the `docker` group cannot start a privileged container or mount the host. dockerd 29.x has no
option that refuses `--privileged`. The plugin source and RPM live in `git.osuosl.org/rpms/osl-docker-authz`; its
README lists exactly what is allowed (the workspace owner's numeric uid:gid, no host namespaces, devices or capabilities, bind
mounts only from the Jenkins workspace tree, `workspace_root`, and the `ccache` volume).

`osl-docker::ibmz_ci` includes this recipe before `osl-docker::default` and turns the gate on with
``node['osl-docker']['authz']['enabled']`` (default `false`); no other recipe includes it. It imports the OSL repo
signing key (EL9 and later), installs the RPM with `action :upgrade`, enables the socket `osl-docker-authz.socket`,
adds a `docker.service` drop-in (`Wants=` and `After=` the socket, sorted after `ldap`) and puts
`"authorization-plugins": ["osl-authz"]` in `daemon.json`.

`osl-docker::default` applies that key without restarting dockerd. When it is the only thing that changed in
`daemon.json`, the converge probes the plugin socket and runs `systemctl reload docker`; under `--live-restore` the
running containers are untouched. Any other `daemon.json` change still restarts dockerd as before. If the plugin does
not answer, the key is removed again and the converge fails: dockerd exits when a configured plugin is missing, and
while the plugin is down it refuses every Docker call, prune crons included.

Break-glass: Chef writes the key back on its next converge, so first stop it, by removing `/etc/cron.d/chef-client` or
setting the gate to `false` with an override. Then, with dockerd up, remove `authorization-plugins` from
`/etc/docker/daemon.json` and run `systemctl reload docker`; with dockerd down, edit the file and
`systemctl restart docker`.

Monitoring: a one-minute timer runs `/usr/local/sbin/osl-docker-authz-metrics.rb`, which writes
`/var/lib/node_exporter/osl_docker_authz.prom` (`osl_docker_authz_plugin_up`, `osl_docker_authz_enforcing` and
`osl_docker_authz_probe_timestamp_seconds`) for node_exporter's textfile collector. osl-prometheus'
`osl_docker_authz.rules` warns in Slack on all three. `enforcing` is a privileged create for the image
`osl-authz-probe`, which does not exist:
the plugin refuses it and logs a `DENY` line a minute, which is the monitor and not an attack. A host whose file is
missing raises no alert. The directory comes from osl-prometheus; the script exits 1 without it.

To remove the plugin, set the gate to `false` with an override attribute, let Chef converge (it drops the key, reloads
dockerd, deletes the drop-ins and removes the metrics timer, script and file), then remove the package.

The repo carries EL9 and EL10 packages for x86_64, aarch64, ppc64le and s390x, except EL10 s390x. An EL10 s390x host
fails its converge until the repo has that package, and an EL8 host has none at all. No kitchen suite sets
``repo_baseurl`` now.

Resources
---------
#### osl-docker::userns_remap

Remaps the main dockerd's users (`userns-remap`), so root in a container is an unused host uid (`base`) while the
Jenkins user `alfred` keeps its own uid and can still read and delete what its jobs write. `osl-docker::ibmz_ci`
includes it; it does nothing until ``node['osl-docker']['userns_remap']['enabled']`` is `true`. `alfred` has to exist
when it runs.

dockerd maps the ranges in `/etc/subuid` and `/etc/subgid` in file order, and `useradd` re-sorts those files. A
`docker.service` drop-in runs `/usr/local/sbin/osl-docker-userns-subids` before every start to put the lines back, and
dockerd does not start if it cannot.

The converge fails, before userns-remap writes anything, when the setting would differ from the containers that are
running. Under `--live-restore` they would outlive the restart with the old mapping, and `docker ps` would not list
them. If a container starts later in that converge, it still fails before the restart, but `daemon.json` already holds
the change and the next dockerd restart applies it.

Turning it on restarts dockerd once. It then keeps its data in `/var/lib/docker/<base>.<base>`, with the overlay2
store, so images are pulled again and volumes start empty. Before the first host, check that no other user's range in
`/etc/subuid` or `/etc/subgid` overlaps `base` to `base + 65535`. Roll it out one host at a time:

1. Pause chef-client and the Jenkins node.
2. Check `ctr -n moby tasks ls` lists nothing.
3. Wipe the job workspaces: files real root made there can't be removed by a remapped job.
4. Set the node attribute and converge.

To turn it off, drain the host the same way, set the attribute to `false` and converge **before** reverting any cookbook
pin: a release without this recipe switches back without checking for running containers. Once a role carries the
setting, delete the node attributes used for the rollout.

The old store stays. To reclaim it once the remap is proven, remove the images in containerd namespace `moby` (never
`moby-<base>.<base>`) and the old `containers`, `image`, `volumes` and network directories directly under
`/var/lib/docker` (never `<base>.<base>`). Turning the setting off after that pulls images again and recreates the
`ccache` volume.

#### osl-docker::rootless

Runs a second, rootless dockerd for one CI account whose jobs need privileged containers or `docker build`, which the
authz plugin refuses on the main daemon. `osl-docker::ibmz_ci` includes it; it does nothing until
``node['osl-docker']['rootless']['enabled']`` is `true`.

**This daemon is outside the authz plugin.** It gives no root on the host, but whatever its account runs is not held to
the plugin's allowlist. Use it only for a project that was granted that exception.

Turned on, it:

- creates the account (`strimzi`, uid 10010), with no `docker` group and no sudo, whose SSH key Chef manages in
  `/etc/ssh/authorized_keys.d/` through an sshd `Match User` block (the account cannot add keys of its own);
- enables lingering, delegates the cgroup controllers, limits the account's slice (`cpu_quota`, `memory_max`) and runs
  `docker-rootless.service` (`slirp4netns` network, socket `/run/user/10010/docker.sock`, config
  `/etc/docker-rootless/strimzi.json` with the main daemon's mirror, DNS and log limits);
- publishes ports on loopback by default, on every network (a job can still ask for `0.0.0.0`);
- prunes hourly (containers over 12 hours old, unused volumes, dangling images, week-old build cache) and weekly
  (unused images over 30 days old);
- removes `alfred`'s ranges from `/etc/subuid` and `/etc/subgid`, so the Jenkins user cannot start a rootless daemon;
- mounts `/proc` with `hidepid=2`, so accounts see only their own processes. Members of `hidepid_users` (those that
  exist), `systemd-logind` and the account's user manager keep seeing all of them through the `procview` group.

The account's user manager needs that group to start containers, so a process started through it
(`systemd-run --user`) sees every account's command lines. The account's login shells do not, and `alfred` cannot
see the account's processes. Do not pass secrets on a command line.

The accounts are still not fully apart: while a job runs, other users on the host can connect to its published ports
on loopback, so use test credentials only. There is no disk limit for the account on the shared `/`.

A change to the daemon's config or unit restarts it, which stops its running containers.

Set with it:

- ``node['osl-docker']['rootless']['public_key']`` -- the Jenkins controller's SSH public key for the account.
- ``node['osl-docker']['rootless']['cpu_quota']`` (`200%`) and ``['memory_max']`` (`16G`) -- cover the agent, daemon
  and containers together.

Monitoring: a one-minute timer writes `osl_docker_rootless_up` and `osl_docker_rootless_probe_timestamp_seconds` to
`/var/lib/node_exporter/osl_docker_rootless.prom`. The directory comes from osl-prometheus.

To turn it off, take the Jenkins node offline, set the gate to `false` with an override attribute, let Chef converge,
then delete any node attribute that turned it on. Removing the cookbook version or pin cleans nothing up. The converge
expires the account, removes its crontab and ends its processes. The account, its data and the packages stay, and
`alfred` stays without subordinate ids.

#### osl_dockercompose

Runs a Docker Compose project (`docker compose -p <name>`) from `directory` with the given `config_files`.

| Action | What it runs |
|---|---|
| `:up` (default) | `up -d --wait` when any long-running service is down, then the `pull_images` check below |
| `:rebuild` | `up --pull always --build -d --wait`, usually notified by the resources that write the project's files |
| `:restart` | `restart` |

| Property | Type | Default | Description |
|---|---|---|---|
| `directory` | String | required | Where the compose files live |
| `config_files` | Array | `[]` | Compose files, passed as `-f` in order |
| `pull_images` | true, false | `true` | Pull the project's own images every converge and recreate what runs an outdated one |

`pull_images` reads the images from the compose files themselves (`.env` values and defaults resolved), so nothing has
to mirror their tags. Each converge it runs `pull --ignore-buildable --ignore-pull-failures`, then asks compose itself
whether `up` would recreate anything (`--dry-run up -d --pull never --no-build`). Any `Recreate` runs
`up -d --pull never`. Because the decision is compose's own, the check and the recreate can't disagree, whatever image
store the host uses, and a stack that a failed rebuild or a manual `docker pull` left behind heals on the next converge.

- Locally built images are never pulled, and a stopped or exited one-shot service never counts as stale. A recreate
  still starts exited one-shots again, as `up` does.
- The recreate doesn't wait for health (`--wait`), so a slow-starting service or an unrelated unhealthy one doesn't
  fail the converge. `:up` and `:rebuild` still wait.
- A failed dry run logs a warning and leaves the stack as it is.
- A failed pull logs a warning and keeps the stack running; the next converge retries.
- Every upstream rebuild of a tag means a short restart of the containers that use it. That includes database images on
  a moving tag such as `postgres:16` or `mongo:8.0`, which restart when upstream pushes a new patch build.
- `pull_images false` opts a stack out, leaving its images to `:rebuild` and any `docker_image` resources.
- The pull runs even under why-run, as the docker cookbook's `docker_image :pull` does.
- A changed compose file also shows as `Recreate`, so a run that notifies `:rebuild` can recreate the stack twice, which
  is harmless.

``` ruby
osl_dockercompose 'app' do
  directory '/opt/app'
  config_files %w(compose.yml)
end

# Keep this stack on the images it already has
osl_dockercompose 'pinned' do
  directory '/opt/pinned'
  pull_images false
end
```

Contributing
------------

1. Fork the repository on Github
2. Create a named feature branch (like `username/add_component_x`)
3. Write tests for your change
4. Write your change
5. Run the tests, ensuring they all pass
6. Submit a Pull Request using Github

License and Authors
-------------------
- Author:: Oregon State University <chef@osuosl.org>

```text
Copyright:: 2017, Oregon State University

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```
