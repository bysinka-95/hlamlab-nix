{ config, lib, ... }:
let
  svc = config.hlamlab.services;

  # One Grafana-managed alert rule: the Prometheus query gives a value per
  # series, and the rule fires for each series where `value <op> limit`.
  rule = { uid, title, expr, op, limit, for ? "5m", summary }: {
    inherit uid title for;
    condition = "B";
    data = [
      {
        refId = "A";
        datasourceUid = "prometheus";
        relativeTimeRange = { from = 600; to = 0; };
        model = { refId = "A"; inherit expr; instant = true; };
      }
      {
        refId = "B";
        datasourceUid = "__expr__";
        model = {
          refId = "B";
          type = "threshold";
          expression = "A";
          conditions = [{ evaluator = { type = op; params = [ limit ]; }; }];
        };
      }
    ];
    # A series that stops is not a failure: `up` catches a lost target.
    noDataState = "OK";
    execErrState = "Error";
    annotations.summary = summary;
  };

  # Containers that Gatus checks (see gatus.nix): their own node exporter
  # going down would only repeat the Gatus alert.
  gatusChecked = lib.attrNames (lib.filterAttrs
    (name: s: s.enable && s.traefik.enable && name != "gatus") svc);

  rules = [
    (rule {
      # Gatus already checks each web service through Traefik. This covers
      # the rest: exporters, CrowdSec, cloudflared, Prometheus, Loki, Gatus.
      uid = "target-down";
      title = "Target down";
      expr = ''up{instance!~"${lib.concatStringsSep "|" gatusChecked}"}'';
      op = "lt";
      limit = 1;
      summary = "Prometheus cannot scrape {{ $labels.job }}/{{ $labels.instance }}.";
    })
    (rule {
      # Gatus checks from the inside, so it does not see the tunnel.
      uid = "tunnel-down";
      title = "Cloudflare tunnel down";
      expr = "cloudflared_tunnel_ha_connections";
      op = "lt";
      limit = 1;
      summary = "cloudflared has no connection to Cloudflare. The sites are not reachable from the internet.";
    })
    (rule {
      uid = "host-cpu";
      title = "Host CPU high";
      expr = ''1 - avg(rate(node_cpu_seconds_total{job="node",mode="idle"}[5m]))'';
      op = "gt";
      limit = 0.85;
      for = "10m";
      summary = "CPU is {{ humanizePercentage $values.A.Value }} busy. See the cAdvisor dashboard for the container.";
    })
    (rule {
      uid = "disk-full";
      title = "Disk almost full";
      expr = ''node_filesystem_avail_bytes{job="node",fstype!~"ramfs|tmpfs"} / node_filesystem_size_bytes'';
      op = "lt";
      limit = 0.1;
      for = "15m";
      summary = "{{ $labels.mountpoint }} has {{ humanizePercentage $values.A.Value }} free.";
    })
    (rule {
      uid = "zpool-unhealthy";
      title = "ZFS pool not online";
      expr = ''node_zfs_zpool_state{state="online"}'';
      op = "lt";
      limit = 1;
      for = "1m";
      summary = "Pool {{ $labels.zpool }} is not online. Run `zpool status`.";
    })
    (rule {
      uid = "host-memory";
      title = "Host memory low";
      expr = "node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes";
      op = "lt";
      limit = 0.1;
      for = "10m";
      summary = "{{ humanizePercentage $values.A.Value }} of host memory is available.";
    })
    (rule {
      uid = "container-memory";
      title = "Container near its memory limit";
      expr = ''container_memory_working_set_bytes{id=~"/machine.slice/container@.*"} / (container_spec_memory_limit_bytes > 0)'';
      op = "gt";
      limit = 0.9;
      for = "10m";
      summary = "{{ $labels.id }} uses {{ humanizePercentage $values.A.Value }} of its ramLimit.";
    })
    (rule {
      uid = "unit-failed";
      title = "Systemd unit failed";
      expr = ''node_systemd_unit_state{state="failed"}'';
      op = "gt";
      limit = 0;
      summary = "{{ $labels.name }} failed in {{ $labels.instance }}.";
    })
    (rule {
      # The Traefik bouncer asks CrowdSec for new decisions about once a
      # minute. Without that, banned addresses get through.
      uid = "bouncer-stale";
      title = "CrowdSec bouncer stale";
      expr = "sum(increase(cs_lapi_bouncer_requests_total[15m]))";
      op = "lt";
      limit = 1;
      for = "0s";
      summary = "The Traefik bouncer did not ask CrowdSec for decisions in 15 minutes.";
    })
  ];
in
{
  hlamlab.services.grafana = {
    ip = "10.0.0.9";
    port = 3000;

    ramLimit = "768M";

    # Its two datasources.
    talksTo = {
      prometheus = [ svc.prometheus.port ];
      loki = [ svc.loki.port ];
    };

    secrets = {
      grafana-oidc-secret = {
        key = "grafana/oidc-client-secret";
        unit = "grafana.service";
      };
      # Break-glass local admin. Only usable if you temporarily flip
      # auth.disable_login_form back to false.
      grafana-admin-password = {
        key = "grafana/admin-password";
        unit = "grafana.service";
      };
      # Grafana DB encryption key (no default in 26.05). Keep this stable —
      # rotating it orphans encrypted secrets in Grafana's DB.
      grafana-secret-key = {
        key = "grafana/secret-key";
        unit = "grafana.service";
      };
    } // lib.optionalAttrs svc.gotify.enable {
      # Token of the Grafana app in Gotify.
      grafana-gotify-token = {
        key = "grafana/gotify-token";
        unit = "grafana.service";
      };
    };

    containerConfig = { pkgs, ... }:
      let
        # Provisioned dashboards from grafana.com ship "__inputs" with a
        # ${DS_PROMETHEUS} / ${DS_LOKI} placeholder that only the UI import
        # wizard substitutes — file provisioning does not, hence the classic
        # "datasource ${DS_PROMETHEUS} not found". We pin the datasource UIDs
        # (below) and rewrite every dashboard JSON to those UIDs at build time.
        dashboards = pkgs.runCommand "grafana-dashboards" { } ''
          mkdir -p $out
          for f in ${./dashboards}/*.json; do
            ${pkgs.gnused}/bin/sed \
              -e 's/''${DS_PROMETHEUS}/prometheus/g' \
              -e 's/''${DS_LOKI}/loki/g' \
              "$f" > "$out/$(basename "$f")"
          done
        '';
      in
      {
        services.grafana = {
          enable = true;
          dataDir = "/var/lib/grafana";

          settings = {
            server = {
              http_addr = "0.0.0.0";
              http_port = svc.grafana.port;
              domain = svc.grafana.fqdn;
              root_url = "${svc.grafana.baseUrl}/";
              enforce_domain = false;
            };

            # Break-glass only; login form disabled below.
            security.admin_password = "$__file{${svc.grafana.secrets.grafana-admin-password.path}}";
            security.secret_key = "$__file{${svc.grafana.secrets.grafana-secret-key.path}}";

            analytics.reporting_enabled = false;
            analytics.check_for_updates = false;

            users = {
              auto_assign_org = true;
              auto_assign_org_role = "Viewer";
            };

            # OIDC-only: no local login form, jump straight to Authelia.
            auth.disable_login_form = true;

            "auth.generic_oauth" = {
              enabled = true;
              name = "Authelia";
              icon = "signin";
              client_id = "grafana";
              client_secret = "$__file{${svc.grafana.secrets.grafana-oidc-secret.path}}";
              scopes = "openid profile email groups";
              empty_scopes = false;
              auth_url = "${svc.authelia.baseUrl}/api/oidc/authorization";
              token_url = "${svc.authelia.baseUrl}/api/oidc/token";
              api_url = "${svc.authelia.baseUrl}/api/oidc/userinfo";
              login_attribute_path = "preferred_username";
              groups_attribute_path = "groups";
              name_attribute_path = "name";
              use_pkce = true;
              auto_login = true;
              # Server-admin requires this opt-in — without it OIDC users cap at
              # Org Admin and a null role lands them on Viewer (the bug you hit).
              allow_assign_grafana_admin = true;
              role_attribute_strict = true;
              # `admins` is declared in lldap.nix.
              role_attribute_path = "contains(groups[*], 'admins') && 'GrafanaAdmin' || 'Viewer'";
            };
          };

          provision = {
            enable = true;

            datasources.settings = {
              apiVersion = 1;
              datasources = [
                {
                  name = "Prometheus";
                  type = "prometheus";
                  uid = "prometheus"; # pinned — dashboards rewritten to this UID
                  access = "proxy";
                  url = "http://${svc.prometheus.address}";
                  isDefault = true;
                  jsonData.timeInterval = "15s";
                }
                {
                  name = "Loki";
                  type = "loki";
                  uid = "loki"; # pinned
                  access = "proxy";
                  url = "http://${svc.loki.address}";
                }
              ];
            };

            dashboards.settings = {
              apiVersion = 1;
              providers = [{
                name = "default";
                options.path = dashboards;
                options.foldersFromFilesStructure = true;
                allowUiUpdates = false;
              }];
            };

            # Alerts go to Gotify. Grafana's webhook body has the `title` and
            # `message` fields that Gotify reads.
            alerting = lib.mkIf svc.gotify.enable {
              contactPoints.settings = {
                apiVersion = 1;
                contactPoints = [{
                  orgId = 1;
                  name = "gotify";
                  receivers = [{
                    uid = "gotify";
                    type = "webhook";
                    settings = {
                      url = "${svc.gotify.baseUrl}/message";
                      httpMethod = "POST";
                      authorization_scheme = "Bearer";
                      authorization_credentials = "$__file{${svc.grafana.secrets.grafana-gotify-token.path}}";
                      # Short text for the phone: one summary line per alert.
                      title = ''{{ if eq .Status "firing" }}🔴{{ else }}✅{{ end }} {{ .CommonLabels.alertname }}'';
                      message = ''{{ range .Alerts }}{{ if eq .Status "resolved" }}Resolved: {{ end }}{{ .Annotations.summary }}{{ "\n" }}{{ end }}'';
                    };
                  }];
                }];
              };
              policies.settings = {
                apiVersion = 1;
                policies = [{ orgId = 1; receiver = "gotify"; group_by = [ "alertname" ]; }];
              };
              rules.settings = {
                apiVersion = 1;
                groups = [{
                  orgId = 1;
                  name = "hlamlab";
                  folder = "Alerts";
                  interval = "1m";
                  inherit rules;
                }];
              };
            };
          };
        };

      };
  };

}
