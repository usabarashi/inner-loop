{ pkgs, system, ... }:
let
  # The VM test also checks HOME and model; this image checks only the invocation shape.
  fakePi = pkgs.writeShellScriptBin "fake-pi" (import ./fake-pi.nix { });
in
{
  nixpkgs.hostPlatform = system;
  boot.isContainer = true;
  system.stateVersion = "25.11";

  users.users.task = {
    isNormalUser = true;
    uid = 1000;
    group = "task";
  };
  users.groups.task.gid = 1000;

  environment.systemPackages = [ fakePi ];

  services.getty.enable = false;
  services.openssh.enable = false;
  systemd.services."serial-getty@ttyS0".enable = false;
}
