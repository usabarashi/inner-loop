{ pkgs, system, ... }:
let
  fakePi = pkgs.writeShellScriptBin "fake-pi" ''
    if [ "$1" = "--mode" ] && [ "$2" = "json" ]; then
      exit 0
    fi
    exit 1
  '';
in
{
  nixpkgs.hostPlatform = system;
  boot.isContainer = true;
  system.stateVersion = "25.11";

  environment.systemPackages = [ fakePi ];

  services.getty.enable = false;
  services.openssh.enable = false;
  systemd.services."serial-getty@ttyS0".enable = false;
}
