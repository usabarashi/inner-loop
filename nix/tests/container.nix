{ pkgs, rootfs }:
pkgs.testers.nixosTest {
  name = "inner-loop-container";

  nodes.machine = { ... }: {
    virtualisation = {
      memorySize = 2048;
      cores = 2;
      additionalPaths = [
        rootfs
        pkgs.bash
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.jq
      ];
    };
  };

  testScript = ''
    machine.succeed("test -x ${rootfs}/bin/fake-pi")
    machine.succeed("mkdir -p /tmp/inner-loop-workspace")
    machine.succeed("chown 1000:1000 /tmp/inner-loop-workspace")
    machine.succeed(
        "systemd-nspawn --quiet --settings=no "
        "--directory ${rootfs} --volatile=overlay --as-pid2 "
        "--private-network --tmpfs /tmp "
        "--bind-ro /nix/store:/nix/store "
        "--bind /tmp/inner-loop-workspace:/workspace --chdir /workspace "
        "-- /bin/bash -c '"
        "/bin/setpriv --reuid=1000 --regid=1000 --clear-groups /bin/fake-pi --mode json > /workspace/out.json"
        " && ${pkgs.coreutils}/bin/id -u | ${pkgs.gnugrep}/bin/grep -qx 1000"
        " && ${pkgs.coreutils}/bin/touch /workspace/out"
        " && ${pkgs.gnugrep}/bin/grep -E \" / .* ro,\" /proc/mounts"
        " && ${pkgs.gnugrep}/bin/grep -E \" /nix/store .* ro,\" /proc/mounts'"
    )
    machine.succeed("test -f /tmp/inner-loop-workspace/out")
    machine.succeed("${pkgs.jq}/bin/jq -e '.type == \"fake\"' /tmp/inner-loop-workspace/out.json")
  '';
}
