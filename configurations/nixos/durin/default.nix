{ flake, config, ... }:
let
  inherit (flake) inputs;
  inherit (inputs) self;
in
{

  networking.hostName = "durin";
  services.openssh.openFirewall = true;

  # Only the fixed desktop has a trusted physical console.
  specialisation.rescue.configuration = {
    boot.initrd.systemd.emergencyAccess = true;
    services.getty.autologinUser = "root";
  };
  networking.interfaces.enp4s0.wakeOnLan.enable = true;
  slopfactory.address = "10.8.0.3";
  amd = true;
  drive = "/dev/nvme0n1";
  system.stateVersion = "25.05";
  nix.settings.max-jobs = 12;

  # durin hard-resets about once a month with nothing in its journal
  # (task 3b9313c5). narvi's LAN address; netconsole can't go over Tailscale.
  crashCapture = {
    enable = true;
    interface = "enp4s0";
    receiverAddress = "10.0.0.32";
  };

  # Cross-compilation support via QEMU binfmt emulation
  nix.settings.extra-platforms = [ "i686-linux" "aarch64-linux" ];
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  # Log RCU Tasks holdout tasks and stacks after 15s (jiffies at CONFIG_HZ=1000).
  # This is a diagnostic threshold, not a limit on the shutdown wait.
  boot.kernelParams = [
    "rcupdate.rcu_task_stall_timeout=15000"
    # HACK: the RTL8761B USB dongle (0bda:a729) sometimes fails to wake from USB
    # autosuspend and hangs on the next HCI command (tx timeout + USB reset).
    # About 2 hangs/day before; none in the 9.6 days after disabling it.
    # Remove when: the kernel's btusb disables autosuspend for 0bda:a729 itself (a
    # quirk in drivers/bluetooth/btusb.c), or durin's Bluetooth dongle is replaced.
    "btusb.enable_autosuspend=0"
  ];

  services.pipewire.wireplumber = {
    extraScripts."default-nodes/prefer-blue-snowball.lua" = ''
      SimpleEventHook {
        name = "default-nodes/prefer-blue-snowball",
        after = {
          "default-nodes/find-best-default-node",
          "default-nodes/find-selected-default-node",
          "default-nodes/find-stored-default-node",
        },
        before = { "default-nodes/apply-default-node" },
        interests = {
          EventInterest {
            Constraint { "event.type", "=", "select-default-node" },
            Constraint { "default-node.type", "=", "audio.source" },
          },
        },
        execute = function (event)
          local available_nodes = event:get_data ("available-nodes")
          available_nodes = available_nodes and available_nodes:parse ()
          if not available_nodes then
            return
          end

          for _, node_props in ipairs (available_nodes) do
            local name = node_props ["node.name"]
            if name and name:match ("^alsa_input%.usb%-BLUE_MICROPHONE_Blue_Snowball_") then
              event:set_data ("selected-node-priority", 100000)
              event:set_data ("selected-node", name)
              return
            end
          end
        end,
      }:register ()
    '';

    extraConfig."99-prefer-blue-snowball" = {
      "wireplumber.components" = [
        {
          name = "default-nodes/prefer-blue-snowball.lua";
          type = "script/lua";
          provides = "custom.prefer-blue-snowball";
        }
      ];
      "wireplumber.profiles".main."custom.prefer-blue-snowball" = "required";
    };
  };

  # Forced-command PQ key so narvi can deliver SMART alerts without shell access.
  users.users.${config.mainUser}.openssh.authorizedKeys.keys = [
    ''command="/run/current-system/sw/bin/storage-health-notify narvi",restrict ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVACmwny49DPyi/1cadoPf/wYzN3LPf9/EFo7f388Og4e+b2vIfQ0m83JdHg0ImmWFQpjZjDnI4VnQQa7u/IN6huCX15LDGYnwpuAz3n5PKbucLoOj1A9ahHDatU3d+tfGs8Eg1LsCB117OKbM0TaMQuWRn8O5Gkq59X9dyiWUSnOLu97CfdoqGyRUjyNxSDgG6p681PlIWgMdylzNL0a71PmCoavcPqRF4hpXufsJue3H4KF7UAxIs97Y6zqofkBRd87vv4hLZWa/mQ+zLyqjl5Pt60UjmPmGx/1uvpSiurOiUiZMlkBFDclNq+rrhjXJHTmP1FjIEf+ES5ct2hM3iYtVgtmoMci59F2FbpNM0LFYa1WA6mojQrPREHAZTGo9R8iv/H52/xV3M0W8Wcnoy2MqBWBPetoAnf0PTh+vw7SYnrNf2nsiZpoTA1BhtrTXmYGeHghvLPSesdUs+YbL741IXLbs9bmz3DYU03eXoHAaCbMwdF6GxNeyr0WK+G4cvrDXuiisK/b3yfQR8dm2jvv9Ou0WGHyN3oUJ+YpyuB/wzNmbXx3/LWgIM12xhmK4/tIB4uxAAc0u4sZtJOz300L5IUDdriLv/ZTTJvr1mh2/R9jxk1jjE3bSrt7bUUdIDkliudt2oZyFicUzKsCCujS8EmjbHPTl3kRu1+ql5gsP9CnEMljhvs5jHkKrJGP/pRzfcgoDlK63uth8hva3EKmrnDv+Emf0XMP6bJK8llsjjXqaiwBawLr9wrDyMqJdHyhNhxiFpbs2ymfLStO3/lKYGnen2bH+DfIu3z4QIhd7JyagngUPZuWP7GYDw21RzeTngTkSG1XZHa3RvUSzbhen32NggO/xsWWPm1NV1RGWEijRnjJhZ5y+NEsBlaYE4slR3BaPF041P7yMPttaQR2vloS3xU6LpaawnEyc7aKbd7XNnT1Nd5luxvWfjmmlU25dSkzx0Xo5oSamU3Qg9Fit55W/H78W1i6BA2+fK2JRDXZwLVcSbuKWoMp932UdlGhzYiteYqBtA+bD7Bgi38D7Tn0X1bj8TUK1aii69dN7mpgzmAaeH25Ji5+IhbHujMNpgrIM5tI+TWPx6nj65EozzpaKnrC5BXb+V3MByXV2AkdmXE/ZhuAvm79/sKc/U40LOhyiI7rFkaxvYcpX83r5u5DP+0KULqYp/t1Mcn+4KCCEevtnDsRZzPC+Jip1N3LbpmYIu+TqYMs3u6NP1ewk8cA3VGmGXQDAgJgJWp6JY5Z6qhDRaLlRAcVC2UE/F8I62PTJaHQ9sBBTTzW31SdFZUO/vvohtzNWl4KXioDEkCN+9bIKhNGe1EkSNf4nb6/7dN9ayMlkcrxwRUE+04hZD1Kh8HdsJ5GAsOmaADlgOV8Ie9Je6u0p+iCoJkIEYydFp6sjPMfCXeEy22iPAQ5Aq0iB1FVMI83TlZe8jdd7+w/frgZmEzGFjjUc6+pGv1CHbgXQYAutf0BsacGo+2rk14sMjxXjYk0f+xynU+NFxyQUme38NZgxNSm8IXeIC8ae2wx62Qpn9hJqkh4NiBZbMHi5ZX6AYAlVIYDtzPD9dH91pfTKZGWXEjmqYYEHrhfR2UysUcJydr3CARvddgmgYATy1fC5QJNBduSrbA7AksJK0Z3whjoDdkO84HK05LKGGB2TgOL9tUPaZ45ZAjh13D7yTQR7BG2caLwnTbbeuPui/csoDAMHspyxxM7lH5GPZeMlM1mbT0/KUCGDiSYlbGld1l+0ovPvF6M8nFzxYtnaj3FI/6SUX/tZn75Jg storage-health@narvi''
  ];

  # The P1 wiki's weekly sync, here only: the push force-pushes the shared branch,
  # so a second machine doing it could drop this one's commit. Cron's PATH is the
  # system's, and git is in the user's profile.
  services.cron = {
    enable = true;
    systemCronJobs =
      let
        user = config.mainUser;
        run = script: "${user} PATH=/etc/profiles/per-user/${user}/bin:/run/current-system/sw/bin ${config.users.users.${user}.home}/Documents/P1-wiki/${script}";
      in
      [
        "0 18 * * 4 ${run "pullscript.sh"}"
        "0 23 * * 4 ${run "pushscript.sh"}"
      ];
  };

  # Monitor setup for desktop
  home-manager.users.${config.mainUser} = {
    programs.hyprland-custom = {
      dualMonitor = true;
      primaryMonitor = "HDMI-A-1,2560x1440@60,0x0,1";
      secondaryMonitor = "DP-1,1920x1080@60,2560x0,1";
    };
  };

  imports = [
    ./hardware.nix
  ] ++ (with self.nixosModules; [
    workstation
    builder
  ]);
}
