{ pkgs, rootfs }:
pkgs.testers.nixosTest {
  name = "inner-loop-container";

  nodes.machine = { ... }: {
    virtualisation = {
      memorySize = 2048;
      cores = 2;
    };
  };

  testScript = ''
    machine.succeed("test -x ${rootfs}/sw/bin/fake-pi")
    machine.succeed("mkdir -p /tmp/inner-loop-workspace")
    machine.succeed(
        "systemd-nspawn --quiet --directory ${rootfs} --read-only "
        "--private-network --tmpfs /tmp --tmpfs /run "
        "--bind-ro /nix/store:/nix/store "
        "--bind /tmp/inner-loop-workspace:/workspace --chdir /workspace "
        "-- /sw/bin/fake-pi --mode json"
    )
  '';
}
