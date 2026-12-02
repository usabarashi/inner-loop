{ pkgs, package }:
pkgs.testers.nixosTest {
  name = "inner-loop-module";

  nodes.machine = { ... }: {
    imports = [ ../module.nix ];
    services.inner-loop = {
      enable = true;
      inherit package;
      piPath = "${pkgs.coreutils}/bin/true";
    };
  };

  testScript = ''
    machine.wait_for_unit("inner-loop.service")
    machine.wait_for_open_port(8080)
    machine.succeed("${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8080/healthz")
  '';
}
