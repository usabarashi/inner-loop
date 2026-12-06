{ pkgs, package, rootfs, exitCode ? 0 }:
let
  testRootfs = pkgs.runCommand "inner-loop-api-rootfs" { } ''
    cp -r ${rootfs} $out
    chmod -R u+w $out
    cat > $out/bin/pi <<EOP
#!${pkgs.bash}/bin/bash
/bin/sleep 1
exit ${toString exitCode}
EOP
    chmod +x $out/bin/pi
  '';
in
pkgs.testers.nixosTest {
  name = "inner-loop-api-nspawn";
  nodes.machine = { ... }: {
    imports = [ ../module.nix ];
    services.inner-loop = {
      enable = true;
      inherit package;
      runner = "nspawn";
      piPath = "/bin/pi";
      model = "test/model";
      home = "/var/lib/inner-loop-test-home";
      containerHelper = { enable = true; rootfs = testRootfs; };
    };
  };
  testScript = ''
    import json
    import time
    machine.wait_for_unit("inner-loop-container-helper.socket")
    machine.wait_for_unit("inner-loop.service")
    machine.wait_for_open_port(8080)
    response = machine.succeed(
        "${pkgs.curl}/bin/curl -fsS -X POST http://127.0.0.1:8080/v1/tasks "
        "-H 'Content-Type: application/json' -H 'X-Inner-Loop-Client: nixos-test' "
        "--data '{\"prompt\":\"nspawn smoke\"}'")
    task_id = json.loads(response)["task_id"]
    state = ""
    for _ in range(300):
        state = machine.succeed(
            "${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8080/v1/tasks/" + task_id
            + " | ${pkgs.jq}/bin/jq -r .state").strip()
        if state in ("succeeded", "failed", "cancelled"):
            break
        time.sleep(0.1)
    expected = "${if exitCode == 0 then "succeeded" else "failed"}"
    assert state == expected, state
    if ${toString exitCode} != 0:
        actual = machine.succeed(
            "${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8080/v1/tasks/" + task_id
            + " | ${pkgs.jq}/bin/jq -r .exit.code").strip()
        assert actual == "${toString exitCode}", actual
  '';
}
