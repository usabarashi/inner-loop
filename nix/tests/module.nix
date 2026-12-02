{ pkgs, package }:
let
  fakePi = pkgs.writeShellScript "fake-pi" ''
    if [ "$1" != "--mode" ] || [ "$2" != "json" ] || [ "$3" != "--model" ] || [ "$4" != "test/model" ]; then
      exit 1
    fi
    exit 0
  '';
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
    };
  };

  testScript = ''
    import json

    machine.wait_for_unit("inner-loop.service")
    machine.wait_for_open_port(8080)
    machine.succeed("${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8080/healthz")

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
        machine.sleep(0.1)
    assert state == "succeeded", state
  '';
}
