#!/bin/bash
# download-wan22-v2v.sh - models + depth preprocessor for the Wan 2.2 Fun Control restyle (video2video) workflow.
# Fun Control A14B FP8 (high/low noise) + LightX2V 4-step LoRAs, into the AI models folder on the SA500.
# Text encoder (umt5 fp8) and VAE (wan_2.1) are reused from the i2v setup; downloaded only if missing.
# Run as root on pve01:  sudo bash /tmp/download-wan22-v2v.sh
set -eu
M=/mnt/pve/nvm2tb/aimodels/stable
R22=https://huggingface.co/Comfy-Org/Wan_2.2_ComfyUI_Repackaged/resolve/main/split_files
R21=https://huggingface.co/Comfy-Org/Wan_2.1_ComfyUI_repackaged/resolve/main/split_files
mkdir -p $M/diffusion_models $M/loras $M/text_encoders $M/vae
echo "free space on the SA500: $(df -h --output=avail $M | tail -1)  (needs about 32 GB)"

get() {  # get <url> <dest dir>
  out="$2/$(basename "$1")"
  if [ -s "$out" ] && ! [ -f "$out.part" ]; then echo "ok    $(basename "$out")"; return; fi
  echo "fetch $(basename "$out")"
  touch "$out.part"; curl -fL -C - -o "$out" "$1"; rm -f "$out.part"
}
get $R22/diffusion_models/wan2.2_fun_control_high_noise_14B_fp8_scaled.safetensors $M/diffusion_models
get $R22/diffusion_models/wan2.2_fun_control_low_noise_14B_fp8_scaled.safetensors  $M/diffusion_models
get $R22/loras/wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors $M/loras
get $R22/loras/wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors  $M/loras
get $R21/text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors $M/text_encoders
get $R21/vae/wan_2.1_vae.safetensors $M/vae

# Depth preprocessor nodes (Depth Anything V2 downloads its own weights on first use)
pct exec 172 -- bash -c '
set -e
D=/opt/ComfyUI/custom_nodes/comfyui_controlnet_aux
if [ -d $D ]; then echo "ok    comfyui_controlnet_aux"; else
  echo "install comfyui_controlnet_aux"
  git clone -q https://github.com/Fannovel16/comfyui_controlnet_aux $D
  /opt/ComfyUI/venv/bin/pip install -q -r $D/requirements.txt
  systemctl restart comfyui
fi'
ls -lh $M/diffusion_models | grep fun_control; ls -lh $M/loras | grep 4steps
echo "Done. Reload ComfyUI (press R) so the new models appear."
