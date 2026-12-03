{ pkgs, package }:
let
  fakePi = pkgs.writeShellScript "fake-pi" (
    import ../fake-pi.nix {
      expectedHome = "/var/lib/inner-loop-test-home";
      expectedModel = "test/model";
    }
  );
in
pkgs.testers.nixosTest {
  name = "inner-loop-module";

  nodes.machine = { ... }: {
    imports = [ ../module.nix ];
    services.inner-loop = {
      enable = true;
      inherit package;
      piPath = "${fakePi}";
      model = "test/model";
      home = "/var/lib/inner-loop-test-home";
    };
  };

  testScript = ''
    import json
    import time

    machine.wait_for_unit("inner-loop.service")
    machine.wait_for_open_port(8080)
    machine.succeed("${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8080/healthz")
    machine.succeed("test \"$(stat -c %U /var/lib/inner-loop-test-home)\" = inner-loop")
    machine.succeed("systemctl show inner-loop.service -p Environment | grep -F HOME=/var/lib/inner-loop-test-home")

    response = machine.succeed(
        "${pkgs.curl}/bin/curl -fsS -X POST http://127.0.0.1:8080/v1/tasks "
        "-H 'Content-Type: application/json' "
        "-H 'X-Inner-Loop-Client: nixos-test' "
        "--data '{\"prompt\":\"smoke\"}'"
    )
    task_id = json.loads(response)["task_id"]
    assert task_id

    state = ""
    for _ in range(100):
        state = machine.succeed(
            "${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8080/v1/tasks/" + task_id
            + " | ${pkgs.jq}/bin/jq -r .state"
        ).strip()
        if state == "succeeded":
            break
        time.sleep(0.1)
    assert state == "succeeded", state
  '';
}
