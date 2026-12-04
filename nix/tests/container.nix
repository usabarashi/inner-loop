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
    machine.succeed("test -x ${rootfs}/sw/bin/fake-pi")
    machine.succeed("mkdir -p /tmp/inner-loop-workspace")
    machine.succeed("chown 1000:1000 /tmp/inner-loop-workspace")
    machine.succeed("mkdir -p /tmp/inner-loop-run/host/incoming /tmp/inner-loop-incoming")
    machine.succeed(
        "systemd-nspawn --quiet --settings=no --uid=1000 "
        "--directory ${rootfs} --read-only "
        "--private-network --tmpfs /tmp --bind /tmp/inner-loop-run:/run "
        "--bind /tmp/inner-loop-incoming:/run/host/incoming "
        "--bind-ro /nix/store:/nix/store "
        "--bind /tmp/inner-loop-workspace:/workspace --chdir /workspace "
        "-- ${pkgs.runtimeShell} -c '"
        "/sw/bin/fake-pi --mode json > /workspace/out.json"
        " && ${pkgs.coreutils}/bin/id -u | ${pkgs.gnugrep}/bin/grep -qx 1000"
        " && ${pkgs.coreutils}/bin/touch /workspace/out"
        " && ${pkgs.gnugrep}/bin/grep -E \" / .* ro,\" /proc/mounts"
        " && ${pkgs.gnugrep}/bin/grep -E \" /nix/store .* ro,\" /proc/mounts'"
    )
    machine.succeed("test -f /tmp/inner-loop-workspace/out")
    machine.succeed("${pkgs.jq}/bin/jq -e '.type == \"fake\"' /tmp/inner-loop-workspace/out.json")
  '';
}
