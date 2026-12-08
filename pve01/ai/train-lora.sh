#!/bin/bash
# train-lora.sh - train the "rzvn man" SDXL LoRA from \\files\ai\train\razvan\img\10_rzvn man\
# Tuned for a 16 GB RTX 5070 Ti: 1024 px, UNet-only, rank 32, AdamW8bit, ~2000 steps (~20-30 min).
# Run as root on pve01:  sudo bash /tmp/train-lora.sh            (optional: EPOCHS=10 sudo -E bash ...)
set -eu
EPOCHS=${EPOCHS:-8}
pct exec 172 -- env EPOCHS=$EPOCHS bash -c '
set -e
D=/mnt/mediaprv/stable/train/razvan
IMG="$D/img/10_rzvn man"
n=$(ls "$IMG" | grep -ciE "\.(jpg|jpeg|png|webp)$" || true)
[ "$n" -ge 10 ] || { echo "only $n images in $IMG - need at least 10"; exit 1; }

# Captions: every photo gets a .txt starting with the trigger. Missing ones are created with a default;
# edit them to add what differs per photo (clothes, setting, expression), never what is always you.
for f in "$IMG"/*.{jpg,jpeg,png,webp,JPG,JPEG,PNG}; do
  [ -e "$f" ] || continue
  t="${f%.*}.txt"; [ -s "$t" ] || echo "photo of rzvn man" > "$t"
done
echo "$n images, 10 repeats x $EPOCHS epochs = $((n*10*EPOCHS)) steps"

# Free the GPU: ask ComfyUI to unload its models first
curl -s -X POST -H "Content-Type: application/json" -d "{\"unload_models\":true,\"free_memory\":true}" \
  http://127.0.0.1:8188/free >/dev/null || true

cd /opt/sd-scripts
venv/bin/accelerate launch --num_cpu_threads_per_process 4 sdxl_train_network.py \
  --pretrained_model_name_or_path /mnt/aimodels/stable/checkpoints/sdxl/sd_xl_base_1.0.safetensors \
  --train_data_dir "$D/img" --output_dir /mnt/aimodels/stable/loras --logging_dir "$D/log" \
  --output_name rzvn_sdxl --save_model_as safetensors --save_every_n_epochs 1 \
  --resolution 1024,1024 --enable_bucket --min_bucket_reso 640 --max_bucket_reso 1536 --bucket_no_upscale \
  --caption_extension .txt \
  --network_module networks.lora --network_dim 32 --network_alpha 16 --network_train_unet_only \
  --cache_text_encoder_outputs --cache_latents --cache_latents_to_disk \
  --optimizer_type AdamW8bit --learning_rate 1e-4 --lr_scheduler cosine --lr_warmup_steps 100 \
  --max_train_epochs $EPOCHS --train_batch_size 1 --min_snr_gamma 5 --noise_offset 0.03 \
  --mixed_precision bf16 --save_precision bf16 --sdpa --gradient_checkpointing \
  --max_data_loader_n_workers 2 --persistent_data_loader_workers --seed 42
ls -lh /mnt/aimodels/stable/loras/rzvn_sdxl*
'
echo "== Done. In ComfyUI press R, load rzvn_sdxl-00000N.safetensors and compare the epochs."
