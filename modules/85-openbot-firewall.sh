#!/usr/bin/env bash
# Keeps the OpenBot container (bridge br-openbot) off the host, the LAN, the tailnet and other containers.
# Off by default: add openbot-firewall to MODULES in the host profile, then `vps apply openbot-firewall`.
# A separate nftables table: it does not touch ufw, Docker's rules or SSH, and matches only br-openbot and
# br-openbot-apps (internal network where OpenBot reaches its app gateway; nothing may leave it).
source "$(dirname "$0")/../lib/common.sh"

apt_install nftables

write_root_file /etc/openbot-firewall.nft 644 <<'NFT' || (($? == 1)) || die "could not write /etc/openbot-firewall.nft"
# Managed by vps (modules/85-openbot-firewall.sh). Loaded atomically by openbot-firewall.service.
table inet openbot_firewall
delete table inet openbot_firewall
table inet openbot_firewall {
  set blocked {
    type ipv4_addr
    flags interval
    elements = {
      0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12,
      192.0.0.0/24, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/4, 240.0.0.0/4
    }
  }
  # Container -> host itself.
  chain input {
    type filter hook input priority -10; policy accept;
    iifname "br-openbot" drop
    iifname "br-openbot-apps" drop
  }
  # Container -> LAN, tailnet, other containers (published ports are already rewritten to them here).
  chain forward {
    type filter hook forward priority -10; policy accept;
    iifname "br-openbot" ip daddr @blocked drop
    iifname "br-openbot" meta nfproto ipv6 drop
    iifname "br-openbot-apps" oifname != "br-openbot-apps" drop
  }
}
NFT

# No ExecStop: stopping the unit must not open the container up.
write_root_file /etc/systemd/system/openbot-firewall.service 644 <<'UNIT' || (($? == 1)) || die "could not write openbot-firewall.service"
[Unit]
Description=Isolate the OpenBot container (managed by vps)
After=nftables.service
Before=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/openbot-firewall.nft

[Install]
WantedBy=multi-user.target
UNIT

as_root systemctl daemon-reload || die "systemctl daemon-reload failed"
as_root systemctl enable openbot-firewall.service >/dev/null 2>&1 || die "could not enable openbot-firewall.service"
as_root systemctl restart openbot-firewall.service || die "could not load the OpenBot firewall"
ok "openbot-firewall active"
