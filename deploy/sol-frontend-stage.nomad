# Stage-jobb för Svenskt översättarlexikon: grenen sol2 på sol-stage.pub.lb.se.
#
# Samma bild, nät och hälsokontroll som produktionsjobbet i sol-frontend.nomad,
# men en replik, port 3036 och en egen Consul-tjänst, så att båda kan köra på
# samma noder. Appen läser lexikonet ur Directus (Nomad-jobbet filisol) och
# fritextsöket ur OpenSearch via sina egna serverrutter under /api/sol.
#
# Bygg bilden med docker-builder-multiarch från grenens commit och lås
# digesten här. När stage är godkänd flyttas digesten till sol-frontend.nomad.
variable "image" {
  type    = string
  default = "registry.service.consul:5000/sol-frontend@sha256:a0bea1abf57e3a2644b6f9a0418af0c67000161ad0c678129b6ec4b8ab3b5832"
}

job "sol-frontend-stage" {
  datacenters = ["local"]
  type        = "service"

  constraint {
    attribute = "${attr.cpu.arch}"
    value     = "amd64"
  }

  # Fritextsöket talar direkt med OpenSearch-klustret
  # (https://elasticsearch.service.consul:9200) med läskontot sol_frontend_reader,
  # som bara når indexet littb-live_sol. Klustret ligger på baremetal-noderna;
  # jobbet hålls där också, så att sökningen inte beror på vSwitch-länken till
  # molnet. Till 2026-12-14 gick anropen via opensearch-proxy (lb-infra), som
  # lade på klustrets administratörskonto åt vem som helst på nätet.
  constraint {
    attribute = "${node.class}"
    operator  = "regexp"
    value     = "^(colocated|xl|nlp|epyc)$"
  }

  affinity {
    attribute = "${node.unique.name}"
    operator  = "="
    value     = "lb-nlp-c"
    weight    = -100
  }

  meta {
    git_ref = "f9861c39921e0054e4864ef96e2624387adf75fd"
    branch  = "sol2"
  }

  group "frontend" {
    count          = 1
    shutdown_delay = "10s"

    network {
      mode = "host"
      port "http" {
        static = 3036
      }
    }

    update {
      max_parallel      = 1
      health_check      = "checks"
      min_healthy_time  = "20s"
      healthy_deadline  = "3m"
      progress_deadline = "5m"
      auto_revert       = true
    }

    restart {
      attempts = 3
      interval = "30m"
      delay    = "15s"
      mode     = "fail"
    }

    reschedule {
      delay          = "30s"
      delay_function = "exponential"
      max_delay      = "5m"
      unlimited      = true
    }

    service {
      name     = "sol-frontend-stage"
      provider = "consul"
      address  = "${meta.bind_ip}"
      port     = "http"
      tags     = ["sol-frontend", "stage", "caddy-host=sol-stage.pub.lb.se", "caddy-ingress=public", "caddy-https=on", "caddy-noindex=on"]

      check {
        name     = "frontend-http"
        type     = "http"
        # En textfil: Consul sparar svaret som kontrollens Output, och binär
        # PNG (ogiltig UTF-8) gjorde att Consuls gRPC-ström inte kunde skicka
        # tjänsten. Det gav EOF i Consul-agenterna och omladdning av ingressen
        # ungefär 300 gånger i timmen.
        path     = "/%C3%B6vers%C3%A4ttarlexikon/health.txt"
        interval = "10s"
        timeout  = "3s"
      }

      check_restart {
        limit = 3
        grace = "1m"
      }
    }

    task "frontend" {
      driver       = "docker"
      kill_timeout = "30s"

      # Directus-token från Nomad Variables, synkad från SOPS i lb-infra.
      # Item: opensearch_password, lösenordet för OpenSearch-kontot
      # sol_frontend_reader (läsrätt på littb-live_sol).
      # Item: directus_token, tillhör API-användaren sol-frontend@lb.se som
      # bara har läsrätt. Skapas om med scripts/directus-access.mjs.
      secret "runtime" {
        provider = "nomad"
        path     = "nomad/jobs/sol-frontend-stage/frontend/frontend"

        config {
          namespace = "default"
        }
      }

      config {
        image        = var.image
        force_pull   = true
        network_mode = "host"
        ports        = ["http"]
      }

      env {
        NODE_ENV          = "production"
        HOST              = "${meta.bind_ip}"
        PORT              = "${NOMAD_PORT_http}"
        NUXT_APP_BASE_URL = "/översättarlexikon/"

        # Lexikonets data läses ur Directus (Nomad-jobbet filisol), fritextsöket
        # ur OpenSearch. Båda nås bara av serverlagret, och Directus nås på den
        # interna Consul-adressen så att anropen inte går via den publika
        # ingressen och dess passiva hälsokontroll. NUXT_PUBLIC_API_BASE lämnas
        # osatt så att sidorna använder appens egna rutter under /api/sol.
        NUXT_DIRECTUS_URL       = "http://filisol.service.consul:8055"
        NUXT_DIRECTUS_TOKEN     = "${secret.runtime.directus_token}"
        NUXT_OPENSEARCH_URL     = "https://elasticsearch.service.consul:9200"
        NUXT_OPENSEARCH_AUTH    = "sol_frontend_reader:${secret.runtime.opensearch_password}"
        # Klustret har OpenSearchs demo-certifikat (se server/utils/opensearch.js).
        NUXT_OPENSEARCH_TLS_INSECURE = "true"
        NUXT_OPENSEARCH_INDEX   = "littb-live_sol"
        NUXT_PUBLIC_ASSETS_BASE = "https://sol-admin.lb.se/assets/"
      }

      resources {
        cpu        = 250
        memory     = 256
        memory_max = 512
      }

      logs {
        max_files     = 3
        max_file_size = 10
      }
    }
  }
}
