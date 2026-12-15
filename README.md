# nixos-tart

A NixOS (aarch64) GNOME desktop for [Tart](https://tart.run/) VMs on Apple
Silicon Macs, installed unattended with one command and described entirely by
`flake.nix`.

It is meant as a disposable Linux machine for building and testing software
from the Mac: host directories are shared into it, and SSH keys and API tokens
are lent to it for as long as you need them instead of being stored in it.

A user is automatically created and logged in. Username: `admin`, password:
`admin`. It can `sudo` without a password and SSH is enabled.

## Install

Run these from a checkout of this repository on the Mac.

- Install Tart: `brew install openai/tools/tart`
- Create the VM and install NixOS on it: `./create.exp nixos-tart`

This creates a VM with 6 CPUs, 8 GB of memory and a 60 GB disk, boots the
installer without a window, runs `install.sh` in it over the serial console and
returns once the VM has powered itself off. The argument is the name of the
Tart VM; the examples below assume `nixos-tart`.

The NixOS installer is downloaded on the first run and kept in
`~/Library/Caches/nixos-tart` for later ones. To boot another installer ISO
instead, pass its path as a second argument:
`./create.exp nixos-tart <installer.iso>`.

## Expanding resources available to the VM

The default VM is conservatively sized to allow running on less powerful test machines. You'll likely want to increase available resources to speed up builds.

Ex. `tart set nixos-tart --memory 32768 --cpu 14 --disk-size 100`

Where `--memory` is in mega bytes and the disk size in giga bytes.

## Use

- Start the VM: `tart run nixos-tart`
- SSH into it: `ssh admin@$(tart ip nixos-tart)`
- Copy and paste between the Mac and the VM's desktop; the clipboard is shared
  in both directions. `tart run --no-clipboard nixos-tart` keeps them apart.
- Share a host directory with `tart run --dir=<path> nixos-tart`. It is mounted
  in the guest at `/host` and listed as "host" in the sidebar of Files.
- Share several with `--dir=<name>:<path>`, once for each. They are mounted at
  `/host/<name>`, but Files then fails to open "host" from its sidebar; go to
  `/host/<name>` directly.
- Give the VM access to GitHub and API tokens without storing secrets in it,
  see [Secrets](#secrets).
- Enlarge the disk of the stopped VM with `tart set nixos-tart --disk-size <GB>`.
  The root partition and filesystem grow to fill it on the next boot.
- Start over from a clean system: `tart delete nixos-tart`, then install again.
  `tart clone nixos-tart <name>` makes a disposable copy instead.

## Scripted access

Scripts and coding agents can run commands in the VM without a password prompt
and without touching your SSH keys or agent. `askpass.sh` answers the prompt
with the `admin` password. From a checkout of this repository:

```sh
SSH_ASKPASS=./askpass.sh SSH_ASKPASS_REQUIRE=force \
  ssh -o IdentityAgent=none -o PubkeyAuthentication=no \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  admin@$(tart ip nixos-tart) <command>
```

- `SSH_ASKPASS_REQUIRE=force` makes `ssh` ask the script even when run from a
  terminal.
- `IdentityAgent=none` and `PubkeyAuthentication=no` keep your agent and keys
  out of the connection, so nothing the command does in the VM can use them.
- The two host key options stop reinstalled VMs, which get new host keys and
  reuse addresses, from failing the check or filling `~/.ssh/known_hosts`.

`scp` takes the same variables and options. Do not combine this with `-A`; to
lend the VM your agent, see [Secrets](#secrets).

## Secrets

Lend the VM your SSH agent and environment variables that hold secrets from one
SSH session on the Mac instead of copying them in:

`ssh -A -o SendEnv=CLOUDSMITH_API_KEY admin@$(tart ip nixos-tart)`

The variables that can be lent are listed in `sharedVariables` in `flake.nix`;
`CLOUDSMITH_API_KEY` is the only one to start with. Each has to be set in the
environment of that `ssh` command and named in a `SendEnv` option. A secrets
manager can set them for the one command, for example `op run -- ssh …` with
the 1Password CLI.

While that session is open, every other shell of `admin` in the VM (more SSH
sessions, terminals on the desktop) uses the same forwarded SSH agent and sees
the same variables. Interactive shells follow along at their next prompt, both
when the session opens and when it closes. The variables are only kept in
memory, and the SSH keys never leave the Mac.

An agent may hold keys for more than one GitHub account. `create.exp` therefore
copies the public half of the key that the Mac's SSH configuration uses for
`github.com` to `~/.ssh/github.pub` in the VM, where it is offered first. Change
which key that is in an existing VM with:

`scp <your-key>.pub admin@$(tart ip nixos-tart):.ssh/github.pub`

## Security

The VM is built to be convenient, not hardened: anyone who can reach its SSH
port can log in as `admin` with the published password and become root. While
a [lending session](#secrets) is open, they can also use your SSH agent and
read the lent variables.

**Never expose the VM to a wider network.** Tart's default networking only
lets the Mac and its other VMs reach it; keep it that way:

- Do not run it with `--net-bridged`, which puts it on the same network as the
  Mac.
- Do not forward ports to it from the Mac or tunnel its SSH port elsewhere.

If you keep a VM around for long, turn off password logins over SSH. Add your
public key and disable passwords in `flake.nix`, then
[apply it](#change-the-system):

```nix
users.users.admin.openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAA… you" ];
services.openssh.settings.PasswordAuthentication = false;
services.openssh.settings.KbdInteractiveAuthentication = false;
```

[Scripted access](#scripted-access) with `askpass.sh` stops working then, as it
relies on the password. The desktop still logs in automatically and `sudo`
still needs no password, so this protects the VM from the network, not from
someone at the Mac.

## Change the system

Edit `flake.nix`, then apply it from inside the guest with the checkout shared
as `/host` (`tart run --dir=$PWD nixos-tart`):

`sudo nixos-rebuild switch --flake path:/host#nixos-tart`

New VMs get the edited configuration from the start. The size of a new VM is
set in `create.exp`.

## Why `expect`

The stock NixOS installer offers one way in that needs no preparation: its
serial console, where it logs in automatically. Driving a console means waiting
for a prompt, typing a command and watching what comes back, which is what
`expect` is for. `create.exp` only does that much; the installation itself is
the plain shell script `install.sh`.

The alternatives each cost more:

- A shell script has no good way to wait for a prompt on a terminal, short of
  reimplementing `expect` with `read` loops and timeouts.
- Python with `pexpect`, or Packer with its Tart plugin, would do the same job
  but have to be installed first. `expect` ships with macOS.
- SSH into the installer needs a password or a key set in it first, which
  takes the console anyway.
- A custom installer image that installs by itself has to be built on Linux,
  which is the machine this project is there to provide.
