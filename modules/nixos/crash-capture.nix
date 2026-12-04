# Leave evidence of crashes and spontaneous resets: kernel messages stream to
# another host as they're written (netconsole), a heartbeat there pins down when
# a host stopped, panics reboot and keep their text (pstore), and hardware
# errors are recorded (rasdaemon).
{ config, lib, pkgs, ... }:
let
  cfg = config.crashCapture;
  host = config.networking.hostName;
  port = 6666;
in
{
  options.crashCapture = {
    enable = lib.mkEnableOption "crash capture on this host";
    interface = lib.mkOption {
      type = lib.types.str;
      example = "enp4s0";
      description = "Wired interface netconsole sends from. netconsole bypasses routing, so it can't use Tailscale.";
    };
    receiverAddress = lib.mkOption {
      type = lib.types.str;
      example = "10.0.0.32";
      description = "IPv4 address, on the interface's LAN, of a host with crashCapture.receiver set.";
    };
    receiver.interface = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "eno1";
      description = "LAN interface to receive other hosts' netconsole messages and heartbeats on; null receives nothing.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      boot.kernel.sysctl = {
        # Reboot 10 s after a panic instead of hanging; efi_pstore saves its text.
        "kernel.panic" = 10;
        # netconsole is a console, so it only gets messages above the console
        # loglevel (4, errors and worse, from boot.consoleLogLevel). Send
        # everything but debug.
        "kernel.printk" = "7 4 1 7";
      };

      # systemd-pstore moves saved panics out of EFI variables to here at boot.
      environment.persistence."/persist/system".directories = [
        "/var/lib/systemd/pstore"
        "/var/lib/rasdaemon"
      ];

      hardware.rasdaemon = {
        enable = true;
        record = true;
      };

      # journald fsyncs every 5 s rather than every 60 s (boot.nix), so a hard
      # reset loses less of the userspace log. Later assignments win.
      services.journald.extraConfig = lib.mkAfter ''
        SyncIntervalSec=5s
      '';

      systemd.services.netconsole = {
        description = "Send kernel messages to ${cfg.receiverAddress} (netconsole)";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" "sys-kernel-config.mount" ];
        # DHCP finishes in the background, so retry until the interface has an
        # address and the receiver answers ARP.
        startLimitIntervalSec = 0;
        path = with pkgs; [ gawk gnugrep iproute2 iputils kmod ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 10;
        };
        script = ''
          set -euo pipefail
          target=/sys/kernel/config/netconsole/${cfg.receiverAddress}
          modprobe netconsole
          if [ -d "$target" ]; then
            echo 0 > "$target/enabled"
            rmdir "$target"
          fi

          # netconsole takes the source address when enabled.
          if ! ip -4 -o addr show dev ${cfg.interface} | grep -q inet; then
            echo "${cfg.interface} has no IPv4 address yet" >&2
            exit 1
          fi
          # netconsole sends raw frames, so it needs the receiver's MAC; an unset
          # one means broadcast, which the receiver drops for a unicast IP.
          ping -c 1 -W 2 -I ${cfg.interface} ${cfg.receiverAddress} >/dev/null || true
          mac=$(ip neigh show ${cfg.receiverAddress} dev ${cfg.interface} | awk '/lladdr/ { print $3; exit }')
          if [ -z "$mac" ]; then
            echo "no MAC for ${cfg.receiverAddress} on ${cfg.interface}" >&2
            exit 1
          fi

          mkdir "$target"
          echo ${cfg.interface} > "$target/dev_name"
          echo ${cfg.receiverAddress} > "$target/remote_ip"
          echo ${toString port} > "$target/remote_port"
          echo "$mac" > "$target/remote_mac"
          # Adds each message's level, sequence number and boot-relative timestamp.
          echo 1 > "$target/extended"
          echo 1 > "$target/enabled"
          echo "netconsole to ${cfg.receiverAddress} ($mac) via ${cfg.interface}"
        '';
        preStop = ''
          target=/sys/kernel/config/netconsole/${cfg.receiverAddress}
          if [ -d "$target" ]; then
            echo 0 > "$target/enabled"
            rmdir "$target"
          fi
        '';
      };

      # The receiver stamps each line as it arrives, so the last heartbeat
      # before a gap says when this host stopped, even if the kernel said nothing.
      systemd.services.netconsole-heartbeat = {
        description = "Send a heartbeat to ${cfg.receiverAddress} every 15 s";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        serviceConfig = {
          DynamicUser = true;
          Restart = "always";
        };
        script = ''
          while :; do
            echo "heartbeat ${host} $(date --iso-8601=seconds) uptime $(cut -d ' ' -f 1 /proc/uptime)" \
              2>/dev/null > /dev/udp/${cfg.receiverAddress}/${toString port} || true
            sleep 15
          done
        '';
      };
    })

    (lib.mkIf (cfg.receiver.interface != null) {
      # Lines land in this host's journal: journalctl -u netconsole-receiver
      systemd.services.netconsole-receiver = {
        description = "Log netconsole messages and heartbeats from other hosts";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.socat}/bin/socat -u UDP-RECV:${toString port} STDOUT";
          DynamicUser = true;
          Restart = "always";
        };
      };
      networking.firewall.interfaces.${cfg.receiver.interface}.allowedUDPPorts = [ port ];
    })
  ];
}
