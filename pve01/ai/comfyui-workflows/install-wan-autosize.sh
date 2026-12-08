#!/bin/bash
# install-wan-autosize.sh - tiny custom node "Wan Auto Size": picks portrait / landscape / square
# and the 480p or 720p Wan size from the input photo. Run as root on pve01.
set -eu
pct exec 172 -- bash -c '
mkdir -p /opt/ComfyUI/custom_nodes/wan_autosize
cat > /opt/ComfyUI/custom_nodes/wan_autosize/__init__.py <<"EOF"
# Wan Auto Size - choose the Wan 2.2 output size from the input image orientation.
# Outputs width/height (multiples of 16) for WanImageToVideo.

PRESETS = {
    "480p": {"landscape": (832, 480), "portrait": (480, 832), "square": (624, 624)},
    "720p": {"landscape": (1280, 720), "portrait": (720, 1280), "square": (960, 960)},
}

class WanAutoSize:
    @classmethod
    def INPUT_TYPES(cls):
        return {"required": {
            "image": ("IMAGE",),
            "resolution": (["480p", "720p"], {"default": "480p"}),
            "orientation": (["auto", "landscape", "portrait", "square"], {"default": "auto"}),
        }}

    RETURN_TYPES = ("INT", "INT", "STRING")
    RETURN_NAMES = ("width", "height", "info")
    FUNCTION = "pick"
    CATEGORY = "video/wan"

    def pick(self, image, resolution, orientation):
        h, w = int(image.shape[1]), int(image.shape[2])
        if orientation == "auto":
            ratio = w / h
            orientation = "landscape" if ratio > 1.2 else "portrait" if ratio < 1 / 1.2 else "square"
        W, H = PRESETS[resolution][orientation]
        return (W, H, f"input {w}x{h} -> {orientation} {resolution}: {W}x{H}")

NODE_CLASS_MAPPINGS = {"WanAutoSize": WanAutoSize}
NODE_DISPLAY_NAME_MAPPINGS = {"WanAutoSize": "Wan Auto Size"}
EOF
systemctl restart comfyui'
echo "Installed. ComfyUI restarted; reload the page in ~30 s."
