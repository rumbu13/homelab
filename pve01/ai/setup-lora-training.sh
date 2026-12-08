#!/bin/bash
# setup-lora-training.sh - SDXL LoRA training (kohya sd-scripts) inside the ComfyUI container (CT 172).
# Own venv in /opt/sd-scripts (separate from ComfyUI's), SDXL base 1.0 as the training model,
# dataset folder on the "ai" share. Run as root on pve01:  sudo bash /tmp/setup-lora-training.sh
set -eu
pct exec 172 -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get -y -qq install git python3-venv >/dev/null

# 1. kohya sd-scripts + its own venv (PyTorch built for CUDA 13, needed by the RTX 50 series)
if [ ! -d /opt/sd-scripts ]; then git clone -q https://github.com/kohya-ss/sd-scripts /opt/sd-scripts; fi
cd /opt/sd-scripts && git pull -q
[ -d venv ] || python3 -m venv venv
venv/bin/pip install -q --upgrade pip
venv/bin/pip install -q torch torchvision --index-url https://download.pytorch.org/whl/cu130
venv/bin/pip install -q -r requirements.txt
venv/bin/pip install -q bitsandbytes
venv/bin/python -c "import torch; print(\"torch\", torch.__version__, \"GPU:\", torch.cuda.get_device_name(0))"

# 2. Base model to train on (LoRAs trained on base SDXL also work on most SDXL fine-tunes)
B=/mnt/aimodels/stable/checkpoints/sdxl/sd_xl_base_1.0.safetensors
mkdir -p $(dirname $B)
[ -s $B ] || curl -fL -C - -o $B https://huggingface.co/stabilityai/stable-diffusion-xl-base-1.0/resolve/main/sd_xl_base_1.0.safetensors

# 3. Dataset folders on the ai share:  \\files\ai\train\razvan\img\10_rzvn man\
mkdir -p "/mnt/mediaprv/stable/train/razvan/img/10_rzvn man" /mnt/mediaprv/stable/train/razvan/log
echo "dataset folder: /mnt/mediaprv/stable/train/razvan/img/10_rzvn man"
'
echo "== Done. Put your photos in  \\\\files\\ai\\train\\razvan\\img\\10_rzvn man\\  then run train-lora.sh"
