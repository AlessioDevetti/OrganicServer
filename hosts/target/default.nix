{ config, lib, pkgs, revision, ... }:
{
  imports = [
    ../../modules/network-ipv6.nix
    ../../modules/policy-assertions.nix
    ../../modules/docker.nix
    ../../modules/users-ssh.nix
    ../../modules/secrets.nix
    ../../modules/stacks.nix
    ../../modules/disk-small.nix
    ../../modules/auto-upgrade.nix
    ../../modules/report.nix
  ] ++ lib.optional (builtins.pathExists ./hardware-configuration.nix) ./hardware-configuration.nix;

  # Placeholder: generare hardware-configuration.nix con nixos-generate-config
  # sul target e non committare identificativi hardware/MAC reali.
  fileSystems."/" = lib.mkDefault {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };
  boot.loader.systemd-boot.enable = lib.mkDefault true;
  boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;

  networking.hostName = "organic-target";
  time.timeZone = "UTC";
  system.stateVersion = "26.11";

  # Configurazione dual-stack IPv6-first; override con placeholder reali in
  # inventory/host_vars o modulo host locale (mai IP reali in Git pubblico).
  organic.network = {
    edgeSubnet = "2001:db8:20::/64";
    edgeGateway = "2001:db8:20::1";
    edgeIpv4Subnet = "192.0.2.0/24";
    edgeIpv4Gateway = "192.0.2.1";
    internalSubnet = "2001:db8:30::/64";
    internalGateway = "2001:db8:30::1";
    internalIpv4Subnet = "198.51.100.0/24";
    internalIpv4Gateway = "198.51.100.1";
    dockerFixedCidrV6 = "2001:db8:10::/64";
    ipv6Forwarding = true;
    rfc7217Interfaces = [ ];
  };

  organic.disk = {
    configurationLimit = 3;
    gcDates = "daily";
    gcOlderThan = "3d";
    journalMaxUse = "200M";
    dockerPruneDates = "weekly";
  };

  organic.stacks = {
    whoami = { enable = true; };
  };

  # Modalità A (default): deploy da CI runner su merge main.
  # Opt-in Tier 3: impostare "auto-upgrade" per system.autoUpgrade pull.
  organic.deploy.mode = "ci";

  organic.secrets = {
    # Abilitare dopo aver predisposto file sops cifrato e chiave age sul target.
    enable = false;
    sopsFile = "/etc/organic-server/sops/secrets.yaml";
    ageKeyFile = "/var/lib/sops-nix/key.txt";
  };

  organic.report = {
    enable = true;
    giteaUrl = "https://git.example.com";
    giteaRepo = "owner/organic-server";
    repoRevision = revision;
  };
}
