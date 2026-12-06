{ pkgs, package, mcpPackage }:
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
      mcp = {
        enable = true;
        package = mcpPackage;
        address = "127.0.0.1";
        port = 8090;
        allowedHosts = [ "inner-loop.test" ];
      };
    };
  };

  testScript = ''
    import json
    import time

    machine.wait_for_unit("inner-loop.service")
    machine.wait_for_unit("inner-loop-mcp.service")
    machine.wait_for_open_port(8080)
    machine.wait_for_open_port(8090)
    machine.succeed("${pkgs.curl}/bin/curl -fsS http://127.0.0.1:8080/healthz")
    machine.succeed("${pkgs.curl}/bin/curl -fsS -H 'Host: inner-loop.test' http://127.0.0.1:8090/healthz")
    machine.succeed("systemctl show inner-loop-mcp.service -p Environment | grep -F INNER_LOOP_MCP_ALLOWED_HOSTS=inner-loop.test");
    machine.succeed("${pkgs.curl}/bin/curl -sS -o /dev/null -w '%{http_code}' -H 'Host: evil.example' http://127.0.0.1:8090/healthz | ${pkgs.gnugrep}/bin/grep -F 403");
    machine.succeed(
        "${pkgs.curl}/bin/curl -fsS -X POST http://127.0.0.1:8090/mcp "
        "-H 'Content-Type: application/json' "
        "-H 'Accept: application/json, text/event-stream' "
        "-H 'Host: inner-loop.test' "
        "--data '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\","
        "\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},"
        "\"clientInfo\":{\"name\":\"nixos-test\",\"version\":\"0.1\"}}}' "
        "| ${pkgs.gnugrep}/bin/grep -F '\"serverInfo\"'"
    )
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
