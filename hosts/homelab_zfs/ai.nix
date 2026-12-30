# CPU-only local LLM host. Serves Ollama to Open WebUI and Lupin on homelab.
{ pkgs, ... }:

let
  models = [
    "flint-1.1:latest"
    "qwen3.6:35b-a3b-coding"
  ];

  # Direct HuggingFace GGUF models (avoids HF's OCI gateway redirect bug on small files).
  hfGgufModels = [
    {
      name = "marlin-4b:latest";
      file = "Marlin-4B-Q4_K_M.gguf";
      url = "https://huggingface.co/SimeronAI/Marlin-4B/resolve/main/Marlin-4B-Q4_K_M.gguf";
      sha256 = "0cc87d65eadfa1323765ff362e1e21645d139e5ebb1487c8a382c6667a63faa6";
    }
    {
      name = "marlin-9b:latest";
      file = "Marlin-9B-Q4_K_M.gguf";
      url = "https://huggingface.co/SimeronAI/Marlin-9B/resolve/main/Marlin-9B-Q4_K_M.gguf";
      sha256 = "9f9ad896515efa20d7188198c3d7e24a937a91c471318f7b69d5d7766b3bd1df";
    }
  ];

  hfPullBlock = pkgs.lib.concatMapStringsSep "\n" (m: ''
    if curl -s http://localhost:11434/api/tags | grep -q '"name":"${m.name}"'; then
      echo "${m.name} already present"
    else
      blob="/var/lib/ollama/models/blobs/sha256-${m.sha256}"
      if [ ! -f "$blob" ]; then
        echo "Downloading ${m.file}..."
        mkdir -p /var/lib/ollama/models/blobs
        curl -fL "${m.url}" -o "$blob.part"
        mv "$blob.part" "$blob"
      fi
      echo "Creating ${m.name}..."
      curl -sf -X POST http://localhost:11434/api/create \
        -H "Content-Type: application/json" \
        --data '{"model":"${m.name}","files":{"${m.file}":"sha256:${m.sha256}"},"system":"Think concisely and directly inside <think>. Give a clear final answer.","parameters":{"temperature":0.0},"stream":false}' \
        -o /dev/null
      echo "Create complete: ${m.name}"
    fi
  '') hfGgufModels;
in
{
  virtualisation.oci-containers.containers.ollama = {
    image = "ollama/ollama:0.40.26@sha256:668c3d617fb5909328accbb74eb435e2fde5573a6b8227636c6d90fa0abf52b5";
    ports = [ "11434:11434" ];
    volumes = [
      "/var/lib/ollama:/root/.ollama"
    ];
    environment = {
      # Keep the model resident for 2h between prompts; cold reloads are ~60s on CPU.
      OLLAMA_KEEP_ALIVE = "2h";
      # One request at a time: each slot gets its own KV cache.
      OLLAMA_NUM_PARALLEL = "1";
      OLLAMA_MAX_LOADED_MODELS = "1";
      # Quantized KV cache + flash attention so 128K context fits cleanly in 32GB RAM.
      OLLAMA_FLASH_ATTENTION = "1";
      OLLAMA_KV_CACHE_TYPE = "q8_0";
      # Default context when a client doesn't specify num_ctx.
      OLLAMA_CONTEXT_LENGTH = "131072";
    };
    autoStart = true;
  };

  # Pull the configured models once the container's HTTP API is up; idempotent.
  systemd.services.ollama-model-pull = {
    description = "Ensure Ollama has configured models downloaded";
    after = [ "docker-ollama.service" ];
    wants = [ "docker-ollama.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.curl ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # Image pull on first run plus model pulls can take a while.
      TimeoutStartSec = "3h";
    };
    script = ''
      set -euo pipefail

      # Wait up to 20 min for the API: first-run image pull can be slow.
      for _ in $(seq 600); do
        curl -sf -m 3 http://localhost:11434/api/tags >/dev/null && break
        sleep 2
      done

      if ! curl -sf -m 3 http://localhost:11434/api/tags >/dev/null; then
        echo "Ollama API never became reachable at localhost:11434" >&2
        exit 1
      fi

      for model in ${builtins.concatStringsSep " " models}; do
        if curl -s http://localhost:11434/api/tags | grep -q "\"name\":\"$model\""; then
          echo "$model already present"
          continue
        fi

        echo "Pulling $model..."
        curl -sf -X POST http://localhost:11434/api/pull \
          --data "{\"name\":\"$model\",\"stream\":false}" \
          -o /dev/null
        echo "Pull complete: $model"
      done

      ${hfPullBlock}
    '';
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/ollama 0755 olek docker - -"
  ];

  networking.firewall.allowedTCPPorts = [
    11434
  ];
}
