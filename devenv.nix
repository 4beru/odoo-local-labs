{ pkgs, lib, ... }:

{
  # Use the workstation's existing rootless Podman installation and storage.
  packages = with pkgs; [
    bash coreutils curl git jq python3 ripgrep
  ];

  services.postgres = {
    enable = true;
    package = pkgs.postgresql_17;
    listen_addresses = "127.0.0.1";
    port = 55432;
    initialDatabases = [{
      name = "odoo18_test";
      user = "zen_odoo_dev";
      pass = "odoo-lab-local-only";
    }];
    settings = {
      password_encryption = "scram-sha-256";
      max_connections = 50;
      unix_socket_permissions = "0700";
    };
    hbaConf = ''
      local all all peer
      # Odoo 18 checks pg_database via the maintenance DB at startup.
      host postgres zen_odoo_dev 127.0.0.1/32 scram-sha-256
      host odoo18_test zen_odoo_dev 127.0.0.1/32 scram-sha-256
      host all all 0.0.0.0/0 reject
      host all all ::/0 reject
    '';
  };

  processes.postgres.ready.exec = lib.mkForce ''
    bash "$DEVENV_ROOT/scripts/lab.sh" db-ready
  '';

  processes.odoo = {
    exec = ''bash "$DEVENV_ROOT/scripts/lab.sh" serve'';
    after = [ "devenv:processes:postgres" ];
    ready = {
      exec = ''curl --fail --silent --max-time 2 http://127.0.0.1:8069/web/health >/dev/null'';
      initial_delay = 2;
      failure_threshold = 120;
    };
    shutdown = {
      signal = 15;
      grace = 70;
    };
  };

  scripts = {
    odoo-configure.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" configure "$@"'';
    odoo-doctor.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" doctor "$@"'';
    odoo-init.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" init "$@"'';
    odoo-install.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" install "$@"'';
    odoo-update.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" update "$@"'';
    odoo-test.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" test "$@"'';
    odoo-shell.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" shell "$@"'';
    odoo-db-restore.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" restore "$@"'';
    odoo-db-audit.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" audit "$@"'';
    odoo-db-approve.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" approve "$@"'';
    odoo-db-restore-status.exec = ''exec bash "$DEVENV_ROOT/scripts/lab.sh" db-status "$@"'';
  };
}
