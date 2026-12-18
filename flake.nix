# NixOS desktop guest for Tart VMs on Apple Silicon, for building and testing
# software from the Mac. See `README.md` for how to install and run it.
{
  description = "NixOS desktop guest for Tart";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { nixpkgs, ... }:
    let
      # Environment variables that an SSH session may lend to every other
      # shell in the VM. See "Secrets" in `README.md`.
      sharedVariables = [ "CLOUDSMITH_API_KEY" ];

      # Defines a shell function that adopts what the lending session
      # publishes, and lets go of it again once that session is gone.
      pickUpSharedSession = ''
        __pick_up_shared_session() {
          [ -n "$XDG_RUNTIME_DIR" ] || return 0
          local lent="$XDG_RUNTIME_DIR/ssh-agent-forwarded" shared
          if [ -S "$lent" ]; then
            if [ "$SSH_AUTH_SOCK" != "$lent" ]; then
              export __own_ssh_auth_sock="$SSH_AUTH_SOCK"
              export SSH_AUTH_SOCK="$lent"
            fi
          elif [ "$SSH_AUTH_SOCK" = "$lent" ]; then
            export SSH_AUTH_SOCK="$__own_ssh_auth_sock"
          fi
          for shared in $__picked_up_variables; do
            unset "$shared"
          done
          # Exported like the variables themselves, so that shells started
          # from this one let go of what they inherited.
          export __picked_up_variables=
          while IFS= read -r shared; do
            eval "export $shared"
            __picked_up_variables="$__picked_up_variables ''${shared%%=*}"
          done < <(
            systemctl --user show-environment |
              grep -E '^(${nixpkgs.lib.concatStringsSep "|" sharedVariables})='
          )
        }
      '';
    in
    {
      nixosConfigurations.nixos-tart = nixpkgs.lib.nixosSystem {
        modules = [
          (
            { modulesPath, pkgs, ... }:
            {
              # Tart guests see the same virtio devices as QEMU guests.
              imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

              nixpkgs.hostPlatform = "aarch64-linux";
              system.stateVersion = "26.11";

              # `install.sh` creates these partitions and labels. The root
              # partition and filesystem grow on boot after enlarging the
              # stopped VM's disk with `tart set --disk-size`.
              boot.growPartition = true;
              fileSystems."/" = {
                device = "/dev/disk/by-label/nixos";
                fsType = "ext4";
                autoResize = true;
              };
              fileSystems."/boot" = {
                device = "/dev/disk/by-label/ESP";
                fsType = "vfat";
                options = [ "umask=077" ];
              };

              # The directory passed to `tart run --dir=<path>` appears as
              # `/host`. Named shares (`--dir=<name>:<path>`) appear as
              # `/host/<name>` instead, but GNOME Files cannot open `/host`
              # itself then: macOS reports incomplete file attributes for the
              # directory holding them. Mounting on first access keeps the mount from
              # failing at boot when the VM is run without any, and
              # `x-gvfs-show` lists it in the sidebar of GNOME Files. Files
              # mounts it as the logged in user when it is opened there first,
              # which needs `user`; `exec` undoes the `noexec` that implies.
              fileSystems."/host" = {
                device = "com.apple.virtio-fs.automount";
                fsType = "virtiofs";
                options = [
                  "x-systemd.automount"
                  "x-gvfs-show"
                  "user"
                  "exec"
                ];
              };

              # Rely on the removable-media fallback path so that clones of the
              # VM boot without depending on its NVRAM contents.
              boot.loader.systemd-boot.enable = true;
              boot.loader.efi.canTouchEfiVariables = false;

              networking.hostName = "nixos-tart";
              networking.networkmanager.enable = true;
              # Tart advertises the host as DNS server over both IPv4 (DHCP) and
              # IPv6 (router advertisement), but the macOS firewall can drop
              # everything sent to the host's IPv4 address, which makes every
              # lookup wait for a timeout. Only use the IPv6 one, and stop
              # NetworkManager from racing this profile with a default one.
              networking.networkmanager.settings.main.no-auto-default = "*";
              networking.networkmanager.ensureProfiles.profiles.tart = {
                connection = {
                  id = "tart";
                  type = "ethernet";
                };
                ipv4 = {
                  method = "auto";
                  ignore-auto-dns = true;
                };
                ipv6.method = "auto";
              };
              services.openssh.enable = true;

              # Lets one SSH session lend its forwarded agent and the variables
              # in `sharedVariables` to every other shell of the same user, so
              # that no secret is stored in the VM. See "Secrets" in
              # `README.md`.
              #
              # The session that forwards an agent publishes: the agent as a
              # stable socket path and the variables in the memory of the
              # user's systemd manager, until that session's shell exits. The
              # marker stops nested shells from publishing what they merely
              # inherited. All other shells pick them up: SSH commands once
              # when they start, and interactive shells before every prompt,
              # so that terminals follow the lending session coming and going.
              # The desktop login itself must not, or the whole desktop session
              # would keep pointing at the lent agent after it is gone.
              #
              # A forwarded agent may hold keys for several GitHub accounts, and
              # GitHub settles on the first one it recognises. A public key
              # placed at this path is offered before the others; without the
              # file the agent's own order applies.
              programs.ssh.extraConfig = ''
                Host github.com
                  IdentityFile ~/.ssh/github.pub
              '';
              services.openssh.settings.AcceptEnv = sharedVariables;
              programs.bash.shellInit = ''
                if [ -n "$XDG_RUNTIME_DIR" ] &&
                  [ -z "$__SHARED_SESSION_PUBLISHED" ] &&
                  [ -n "$SSH_CONNECTION" ] &&
                  [ -S "$SSH_AUTH_SOCK" ] &&
                  [ "$SSH_AUTH_SOCK" != "$XDG_RUNTIME_DIR/ssh-agent-forwarded" ]; then
                  export __SHARED_SESSION_PUBLISHED=1
                  ln -sfn "$SSH_AUTH_SOCK" "$XDG_RUNTIME_DIR/ssh-agent-forwarded"
                  __published=
                  for __name in ${nixpkgs.lib.concatStringsSep " " sharedVariables}; do
                    if [ -n "''${!__name}" ]; then
                      systemctl --user import-environment "$__name"
                      __published="$__published $__name"
                    fi
                  done
                  if [ -n "$__published" ]; then
                    trap "systemctl --user unset-environment$__published" EXIT
                  fi
                  unset __published __name
                elif [ -n "$SSH_CONNECTION" ]; then
                  ${pickUpSharedSession}
                  __pick_up_shared_session
                fi
              '';
              programs.bash.interactiveShellInit = ''
                ${pickUpSharedSession}
                PROMPT_COMMAND="__pick_up_shared_session''${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
              '';

              services.displayManager.gdm.enable = true;
              services.desktopManager.gnome.enable = true;
              services.displayManager.autoLogin = {
                enable = true;
                user = "admin";
              };

              # Tart offers the Mac's clipboard over a SPICE agent port; this
              # is the guest side that shares it with the desktop session.
              # The package's autostart entry for the per-session half is
              # ignored by both gnome-session and systemd, so a user service
              # starts it instead.
              services.spice-vdagentd.enable = true;
              systemd.user.services.spice-vdagent = {
                description = "Clipboard sharing with the host";
                wantedBy = [ "graphical-session.target" ];
                partOf = [ "graphical-session.target" ];
                after = [ "graphical-session.target" ];
                serviceConfig = {
                  # `-x` keeps it in the foreground for systemd to supervise.
                  ExecStart = "${pkgs.spice-vdagent}/bin/spice-vdagent -x";
                  Restart = "on-failure";
                };
              };

              # The Mac already locks and sleeps; a guest that blanks, locks or
              # suspends on its own only gets in the way.
              programs.dconf.profiles.user.databases = [
                {
                  settings = {
                    "org/gnome/desktop/session".idle-delay = nixpkgs.lib.gvariant.mkUint32 0;
                    "org/gnome/desktop/screensaver".lock-enabled = false;
                    "org/gnome/settings-daemon/plugins/power".sleep-inactive-ac-type = "nothing";
                    "org/gnome/shell".enabled-extensions = [
                      pkgs.gnomeExtensions.appindicator.extensionUuid
                    ];
                  };
                }
              ];
              # GNOME Shell has no tray of its own; this extension shows the
              # icons of apps such as 1Password in the top bar.
              environment.systemPackages = [ pkgs.gnomeExtensions.appindicator ];

              # Same throwaway credentials as the Tart images from Cirrus Labs.
              users.users.admin = {
                isNormalUser = true;
                initialPassword = "admin";
                extraGroups = [
                  "wheel"
                  "networkmanager"
                ];
              };
              security.sudo.wheelNeedsPassword = false;

              nix.settings.experimental-features = [
                "nix-command"
                "flakes"
              ];
              # The VM holds no GitHub credentials of its own, so HTTPS remotes
              # go over SSH, where the lent agent can authenticate.
              programs.git.enable = true;
              programs.git.config.url."git@github.com:".insteadOf = "https://github.com/";
              # Activates the `.envrc` of shared checkouts when entering them.
              programs.direnv.enable = true;

              # The 1Password app and CLI. The app registers the polkit
              # actions behind system authentication, which polkit matches by
              # name, so they also serve a locally built 1Password run by
              # `admin`.
              nixpkgs.config.allowUnfreePredicate =
                pkg:
                builtins.elem (nixpkgs.lib.getName pkg) [
                  "1password"
                  "1password-cli"
                ];
              programs._1password.enable = true;
              programs._1password-gui = {
                enable = true;
                polkitPolicyOwners = [ "admin" ];
              };
            }
          )
        ];
      };
    };
}
