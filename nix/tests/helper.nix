{ pkgs, package, rootfs }:
pkgs.testers.nixosTest {
  name = "inner-loop-container-helper";

  nodes.machine = { ... }: {
    imports = [ ../module.nix ];
    services.inner-loop = {
      enable = true;
      inherit package;
      piPath = "/bin/pi";
      model = "test/model";
      home = "/var/lib/inner-loop-test-home";
      containerHelper = {
        enable = true;
        inherit rootfs;
        workspaceRoot = "/srv/inner-loop-untrusted/workspace";
      };
    };
  };

  testScript = ''
    machine.wait_for_unit("inner-loop-container-helper.socket")
    assert machine.succeed("systemctl show -p ActiveState --value inner-loop-container-helper.service").strip() == "inactive"
    machine.wait_for_file("/run/inner-loop/helper.sock")
    socket_inode = machine.succeed("stat -c %i /run/inner-loop/helper.sock").strip()
    machine.succeed("mkdir -p /srv/inner-loop-untrusted")
    machine.succeed("mkdir -p /srv/safe-workspace")
    machine.succeed("chmod 0755 /srv/safe-workspace")
    machine.succeed("rm -rf /srv/inner-loop-untrusted/workspace")
    machine.succeed("ln -s /srv/safe-workspace /srv/inner-loop-untrusted/workspace")
    machine.succeed("chmod 0755 /srv/inner-loop-untrusted")

    symlinked = machine.succeed(
        "su -s ${pkgs.bash}/bin/bash inner-loop -c "
        "'printf \"%s\\n\" \"{\\\"op\\\":\\\"start\\\",\\\"task_id\\\":\\\"task-2\\\"}\" "
        "| ${pkgs.socat}/bin/socat - UNIX-CONNECT:/run/inner-loop/helper.sock'"
    )
    response = __import__("json").loads(symlinked)
    assert response["op"] == "failed", response
    assert response["message"] == "workspace_ownership_failed", response
    machine.succeed("test ! -e /srv/safe-workspace/task-2")

    machine.succeed("rm /srv/inner-loop-untrusted/workspace")
    machine.succeed("mkdir -p /srv/inner-loop-untrusted/workspace")
    machine.succeed("chmod 0755 /srv/inner-loop-untrusted/workspace")
    machine.succeed("chmod 0777 /srv/inner-loop-untrusted")

    rejected = machine.succeed(
        "su -s ${pkgs.bash}/bin/bash inner-loop -c "
        "'printf \"%s\\n\" \"{\\\"op\\\":\\\"start\\\",\\\"task_id\\\":\\\"task-1\\\"}\" "
        "| ${pkgs.socat}/bin/socat - UNIX-CONNECT:/run/inner-loop/helper.sock'"
    )
    machine.wait_for_unit("inner-loop-container-helper.service")
    response = __import__("json").loads(rejected)
    assert response["op"] == "failed", response
    assert response["message"] == "workspace_ownership_failed", response

    machine.succeed("chmod 0755 /srv/inner-loop-untrusted")
    accepted = machine.succeed(
        "su -s ${pkgs.bash}/bin/bash inner-loop -c "
        "'printf \"%s\\n\" \"{\\\"op\\\":\\\"start\\\",\\\"task_id\\\":\\\"task-1\\\"}\" "
        "| ${pkgs.socat}/bin/socat - UNIX-CONNECT:/run/inner-loop/helper.sock'"
    )
    response = __import__("json").loads(accepted)
    assert (response["op"], response.get("message")) == ("started", None), response
    assert machine.succeed("stat -c %i /run/inner-loop/helper.sock").strip() == socket_inode

    destroyed = machine.succeed(
        "su -s ${pkgs.bash}/bin/bash inner-loop -c "
        "'printf "%s\n" "{\"op\":\"destroy\",\"task_id\":\"task-1\"}" "
        "| ${pkgs.socat}/bin/socat - UNIX-CONNECT:/run/inner-loop/helper.sock'"
    )
    assert __import__("json").loads(destroyed)["op"] == "destroyed", destroyed
  '';
}
