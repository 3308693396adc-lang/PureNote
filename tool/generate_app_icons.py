"""Generate all Recording app icons (Android, Windows, Flutter asset, Splash)
from a 1024x1024 monochrome white-surface liquid-glass master render.

Usage:
    python tool/generate_app_icons.py [master_image_path]
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFilter


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_MASTER = ROOT / "release" / "icon_master_liquid_glass.png"

ANDROID_LEGACY_SIZES = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}

ANDROID_ADAPTIVE_SIZES = {
    "mdpi": 108,
    "hdpi": 162,
    "xhdpi": 216,
    "xxhdpi": 324,
    "xxxhdpi": 432,
}

ANDROID_SPLASH_SIZES = {
    "mdpi": 84,
    "hdpi": 126,
    "xhdpi": 168,
    "xxhdpi": 252,
    "xxxhdpi": 336,
}

WINDOWS_ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]


def fit_studio_background(arr: np.ndarray) -> np.ndarray:
    """Fit a smooth quadratic studio background plane from the outer border."""
    h, w, _ = arr.shape
    ys, xs = np.mgrid[0:h, 0:w]
    border = (xs < 40) | (xs >= w - 40) | (ys < 40) | (ys >= h - 40)
    xn = (xs / w) * 2.0 - 1.0
    yn = (ys / h) * 2.0 - 1.0
    x_all = np.stack(
        [np.ones_like(xn), xn, yn, xn**2, xn * yn, yn**2], axis=-1
    ).reshape(-1, 6)
    bg_est = np.zeros_like(arr)
    for c in range(3):
        coef, _, _, _ = np.linalg.lstsq(
            x_all[border.ravel()], arr[:, :, c].ravel()[border.ravel()], rcond=None
        )
        bg_est[:, :, c] = (x_all @ coef).reshape(h, w)
    return np.clip(bg_est, 0.0, 255.0)


def extract_centered_foreground(master_img: Image.Image) -> tuple[Image.Image, dict]:
    """Separate the physical liquid-glass + matte-black object and silky shadow
    from the white studio backdrop without jagged shadow cutoffs, and center it.
    """
    arr = np.array(master_img.convert("RGB"), dtype=np.float32)
    h, w, _ = arr.shape
    bg_est = fit_studio_background(arr)

    gray = cv2.cvtColor(arr.astype(np.uint8), cv2.COLOR_RGB2GRAY).astype(np.float32)
    gx = cv2.Sobel(gray, cv2.CV_32F, 1, 0, ksize=3)
    gy = cv2.Sobel(gray, cv2.CV_32F, 0, 1, ksize=3)
    grad = np.hypot(gx, gy)

    # Strict physical silhouette:
    # - Upper glass region (y < 760): grad > 30 preserves the delicate bright folded corner
    # - Lower matte-black shadow region (y >= 760): grad > 75 cuts cleanly along the crisp
    #   card bottom without ever capturing soft contact shadow
    ys_grid, _ = np.mgrid[0:h, 0:w]
    edges = np.where(ys_grid < int(h * 0.75), grad > 30.0, grad > 75.0).astype(np.uint8)
    dark_body = (gray < 42.0).astype(np.uint8)
    seed = np.maximum(edges, dark_body)
    closed = cv2.morphologyEx(
        seed, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (23, 23))
    )
    ff = closed.copy()
    cv2.floodFill(ff, np.zeros((h + 2, w + 2), np.uint8), (0, 0), 2)
    obj_mask = (ff != 2).astype(np.uint8)
    _, lbl, stats, _ = cv2.connectedComponentsWithStats(obj_mask)
    largest = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    obj_mask = (lbl == largest).astype(np.uint8)
    obj_mask = cv2.morphologyEx(
        obj_mask, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5))
    )

    ys_o, xs_o = np.where(obj_mask > 0)
    ox1, ox2 = int(xs_o.min()), int(xs_o.max())
    oy1, oy2 = int(ys_o.min()), int(ys_o.max())
    ocx = (ox1 + ox2) / 2.0
    ocy = (oy1 + oy2) / 2.0

    # 1.2px anti-aliased edge on physical silhouette
    obj_alpha = cv2.GaussianBlur(obj_mask.astype(np.float32), (5, 5), 0.9)

    # Pure smooth contact + glass caustic shadow outside physical silhouette
    bg_lum = bg_est.mean(axis=2)
    img_lum = arr.mean(axis=2)
    dark_shadow = np.array([10.0, 12.0, 16.0], dtype=np.float32)
    shadow_lum = float(dark_shadow.mean())
    raw_shadow = np.clip(
        (bg_lum - img_lum) / np.maximum(bg_lum - shadow_lum, 1.0), 0.0, 1.0
    )

    dist_out = cv2.distanceTransform(1 - obj_mask, cv2.DIST_L2, 5)
    t_dist = np.clip((dist_out - 70.0) / 100.0, 0.0, 1.0)
    dist_fade = 1.0 - (3.0 * t_dist**2 - 2.0 * t_dist**3)
    sa = raw_shadow * dist_fade

    # Smoothly gate ultra-faint JPEG background noise (<0.02)
    t_noise = np.clip((sa - 0.004) / 0.018, 0.0, 1.0)
    sa = sa * (3.0 * t_noise**2 - 2.0 * t_noise**3)
    sa = np.where(obj_mask > 0, sa, cv2.GaussianBlur(sa, (7, 7), 1.5))

    alpha_total = np.clip(np.maximum(obj_alpha, sa), 0.0, 1.0)

    denom = np.maximum(alpha_total[:, :, None], 0.04)
    exact_rgb = (arr - bg_est * (1.0 - alpha_total[:, :, None])) / denom
    w_obj = np.clip(obj_alpha[:, :, None], 0.0, 1.0)
    out_rgb = np.clip(exact_rgb * w_obj + dark_shadow * (1.0 - w_obj), 0.0, 255.0)

    fg_rgba = np.zeros((h, w, 4), dtype=np.uint8)
    fg_rgba[:, :, :3] = out_rgb.astype(np.uint8)
    fg_rgba[:, :, 3] = np.clip(alpha_total * 255.0, 0.0, 255.0).astype(np.uint8)

    # Check reconstruction fidelity on fitted studio backdrop
    af = fg_rgba[:, :, 3:4].astype(np.float32) / 255.0
    recon = fg_rgba[:, :, :3].astype(np.float32) * af + bg_est * (1.0 - af)
    mae = float(np.abs(recon - arr).mean())

    # Center silhouette cleanly at (w/2, h/2)
    dx = w / 2.0 - ocx
    dy = h / 2.0 - ocy
    mat = np.float32([[1.0, 0.0, dx], [0.0, 1.0, dy]])
    fg_centered = cv2.warpAffine(
        fg_rgba,
        mat,
        (w, h),
        flags=cv2.INTER_LANCZOS4,
        borderMode=cv2.BORDER_CONSTANT,
        borderValue=(0, 0, 0, 0),
    )
    # Also produce a lossless centered full-plate render (replicated white studio edges)
    # for standalone squircle icons so original photographic shadows are 100% untouched.
    plate_centered = cv2.warpAffine(
        arr.astype(np.uint8),
        mat,
        (w, h),
        flags=cv2.INTER_LANCZOS4,
        borderMode=cv2.BORDER_REPLICATE,
    )

    metrics = {
        "bbox": (ox1, oy1, ox2, oy2),
        "width_ratio": (ox2 - ox1 + 1) / w,
        "height_ratio": (oy2 - oy1 + 1) / h,
        "shift": (dx, dy),
        "recon_mae": mae,
        "plate_centered": Image.fromarray(plate_centered, "RGB").convert("RGBA"),
    }
    return Image.fromarray(fg_centered, "RGBA"), metrics


def make_studio_white_bg(size: int) -> Image.Image:
    """Clean luminous white-to-pearl backdrop matching the liquid-glass style."""
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float32) / max(size - 1, 1)
    diag = np.clip(0.52 * xx + 0.48 * yy, 0.0, 1.0)
    g = diag**1.35
    r = 255.0 - g * 15.0
    gr = 255.0 - g * 13.5
    b = 255.0 - g * 10.5
    rgb = np.stack([r, gr, b], axis=-1)
    return Image.fromarray(np.clip(rgb, 0.0, 255.0).astype(np.uint8), "RGB").convert(
        "RGBA"
    )


def make_squircle_mask(size: int, exponent: float = 4.6) -> Image.Image:
    s = max(size * 4, 256)
    y, x = np.ogrid[-1:1 : s * 1j, -1:1 : s * 1j]
    dist = (np.abs(x) ** exponent + np.abs(y) ** exponent) ** (1.0 / exponent)
    alpha = np.clip((1.0 - dist) * (s * 0.4), 0.0, 1.0) * 255.0
    return Image.fromarray(alpha.astype(np.uint8), "L").resize(
        (size, size), Image.Resampling.LANCZOS
    )


def make_adaptive_layers(
    fg_centered: Image.Image, size: int, fg_canvas_ratio: float = 0.675
) -> tuple[Image.Image, Image.Image]:
    """Create Android 108dp adaptive background and foreground layers."""
    bg = make_studio_white_bg(size)
    target = int(round(size * fg_canvas_ratio))
    fg_scaled = fg_centered.resize((target, target), Image.Resampling.LANCZOS)
    fg_layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    off = (size - target) // 2
    fg_layer.paste(fg_scaled, (off, off), fg_scaled)
    return bg, fg_layer


def make_monochrome_adaptive(size: int) -> Image.Image:
    """Crisp Material You monochrome silhouette of the dual-layer folded note."""
    s = max(size * 4, 512)
    yy, xx = np.mgrid[0:s, 0:s].astype(np.float32)

    def rrect_sdf(px, py, cx, cy, hw, hh, r):
        dx = np.abs(px - cx) - (hw - r)
        dy = np.abs(py - cy) - (hh - r)
        return (
            np.hypot(np.maximum(dx, 0.0), np.maximum(dy, 0.0))
            + np.minimum(np.maximum(dx, dy), 0.0)
            - r
        )

    def folded_card_sdf(px, py, cx, cy, hw, hh, r, cut_offset):
        base = rrect_sdf(px, py, cx, cy, hw, hh, r)
        diag = ((px - cx) + (cy - py) - cut_offset) / np.sqrt(2.0)
        k = r * 0.42
        hs = np.clip(0.5 + 0.5 * (diag - base) / k, 0.0, 1.0)
        return base * (1.0 - hs) + diag * hs + k * hs * (1.0 - hs)

    hw = s * 0.142
    hh = s * 0.142
    rad = s * 0.041
    bcx, bcy = s * 0.460, s * 0.540
    fcx, fcy = s * 0.540, s * 0.460

    d_back = folded_card_sdf(xx, yy, bcx, bcy, hw, hh, rad, hw * 1.18)
    d_front = folded_card_sdf(xx, yy, fcx, fcy, hw, hh, rad, hw * 1.15)

    stroke = s * 0.022
    gap = s * 0.015
    front_ring = np.abs(d_front + stroke * 0.5) - stroke * 0.5
    back_visible = np.maximum(d_back, -(d_front - gap))
    d_comb = np.minimum(back_visible, front_ring)

    alpha = np.clip(0.5 - d_comb / 1.5, 0.0, 1.0)
    rgba = np.zeros((s, s, 4), dtype=np.uint8)
    rgba[:, :, :3] = 255
    rgba[:, :, 3] = (alpha * 255.0).astype(np.uint8)
    return Image.fromarray(rgba, "RGBA").resize((size, size), Image.Resampling.LANCZOS)


def make_standalone_icon(
    plate_centered: Image.Image,
    size: int,
    fill_ratio: float = 0.922,
    light_rim_alpha: float = 0.13,
    shadow_alpha: float = 0.20,
    sharpen_small: bool = False,
) -> Image.Image:
    """Build a standalone rounded-squircle icon with soft studio shadow and
    a delicate outer hairline so the bright white plate stays crisp on light
    desktop taskbars as well as dark wallpapers.
    """
    work_size = max(size * 4, 1024)
    plate_full = plate_centered.resize((work_size, work_size), Image.Resampling.LANCZOS)

    icon_d = int(round(work_size * fill_ratio))
    sq_mask = make_squircle_mask(icon_d, exponent=4.6)
    card = Image.new("RGBA", (icon_d, icon_d), (0, 0, 0, 0))
    card.paste(
        plate_full.resize((icon_d, icon_d), Image.Resampling.LANCZOS), (0, 0), sq_mask
    )

    if light_rim_alpha > 0:
        rim_w = max(4, int(round(work_size / 180.0)))
        inner_d = icon_d - rim_w * 2
        inner_mask = make_squircle_mask(inner_d, exponent=4.6)
        outer_arr = np.array(sq_mask, dtype=np.float32)
        inner_arr = np.zeros_like(outer_arr)
        inner_arr[rim_w : rim_w + inner_d, rim_w : rim_w + inner_d] = np.array(
            inner_mask, dtype=np.float32
        )
        border_a = np.clip((outer_arr - inner_arr) / 255.0, 0.0, 1.0) * light_rim_alpha
        rim = np.zeros((icon_d, icon_d, 4), dtype=np.uint8)
        rim[:, :, :3] = 24
        rim[:, :, 3] = (border_a * 255.0).astype(np.uint8)
        card = Image.alpha_composite(card, Image.fromarray(rim, "RGBA"))

    canvas = Image.new("RGBA", (work_size, work_size), (0, 0, 0, 0))
    ox = (work_size - icon_d) // 2
    oy = int(round((work_size - icon_d) * 0.42))

    if shadow_alpha > 0:
        sh = Image.new("RGBA", (work_size, work_size), (0, 0, 0, 0))
        sh_solid = Image.new("RGBA", (icon_d, icon_d), (12, 14, 18, 255))
        sh_solid.putalpha(sq_mask.point(lambda p: int(p * shadow_alpha)))
        sh.paste(sh_solid, (ox, oy + int(round(work_size * 0.018))), sh_solid)
        sh = sh.filter(ImageFilter.GaussianBlur(radius=work_size * 0.017))
        canvas = Image.alpha_composite(canvas, sh)

    canvas.paste(card, (ox, oy), card)
    out = canvas.resize((size, size), Image.Resampling.LANCZOS)

    if sharpen_small and size <= 32:
        # Subtle crispness boost on tiny Windows taskbar / titlebar icons
        rgb = out.convert("RGB").filter(
            ImageFilter.UnsharpMask(radius=0.8, percent=55, threshold=2)
        )
        rgb = rgb.convert("RGBA")
        rgb.putalpha(out.getchannel("A"))
        out = rgb

    return out


def main() -> None:
    master_path = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_MASTER
    if not master_path.is_file():
        raise FileNotFoundError(f"Master icon not found: {master_path}")

    master = Image.open(master_path).convert("RGB")
    fg_centered, metrics = extract_centered_foreground(master)
    print(
        f"Master loaded ({master.size}), silhouette={metrics['bbox']}, "
        f"ratio=({metrics['width_ratio']:.3f}, {metrics['height_ratio']:.3f}), "
        f"shift=({metrics['shift'][0]:.1f}, {metrics['shift'][1]:.1f}), "
        f"recon_mae={metrics['recon_mae']:.3f}"
    )

    plate_centered = metrics["plate_centered"]

    # 1. Flutter bundled icon asset (512x512 RGBA)
    app_icon_path = ROOT / "app" / "assets" / "icon" / "app_icon.png"
    app_icon = make_standalone_icon(plate_centered, 512)
    app_icon.save(app_icon_path, format="PNG", optimize=True)
    print(f"Wrote {app_icon_path}")

    # 2. Windows multi-resolution ICO (16..256)
    ico_path = ROOT / "app" / "windows" / "runner" / "resources" / "app_icon.ico"
    ico_frames = [
        make_standalone_icon(
            plate_centered,
            sz,
            fill_ratio=0.935 if sz <= 32 else 0.922,
            light_rim_alpha=0.18 if sz <= 32 else 0.13,
            shadow_alpha=0.14 if sz <= 32 else 0.20,
            sharpen_small=True,
        )
        for sz in WINDOWS_ICO_SIZES
    ]
    ico_frames[-1].save(
        ico_path,
        format="ICO",
        append_images=ico_frames[:-1],
        sizes=[(sz, sz) for sz in WINDOWS_ICO_SIZES],
    )
    print(f"Wrote {ico_path} ({WINDOWS_ICO_SIZES})")

    # 3. Android mipmap legacy + adaptive (background / foreground / monochrome)
    res_root = ROOT / "app" / "android" / "app" / "src" / "main" / "res"
    standalone_master = make_standalone_icon(plate_centered, 512)
    for density, sz in ANDROID_LEGACY_SIZES.items():
        d_dir = res_root / f"mipmap-{density}"
        d_dir.mkdir(parents=True, exist_ok=True)
        standalone_master.resize((sz, sz), Image.Resampling.LANCZOS).save(
            d_dir / "ic_launcher.png", format="PNG", optimize=True
        )

    mono_master = make_monochrome_adaptive(432)
    bg_master, fg_master = make_adaptive_layers(fg_centered, 432, fg_canvas_ratio=0.675)
    for density, sz in ANDROID_ADAPTIVE_SIZES.items():
        d_dir = res_root / f"mipmap-{density}"
        d_dir.mkdir(parents=True, exist_ok=True)
        bg_master.resize((sz, sz), Image.Resampling.LANCZOS).save(
            d_dir / "ic_launcher_background.png", format="PNG", optimize=True
        )
        fg_master.resize((sz, sz), Image.Resampling.LANCZOS).save(
            d_dir / "ic_launcher_adaptive.png", format="PNG", optimize=True
        )
        mono_master.resize((sz, sz), Image.Resampling.LANCZOS).save(
            d_dir / "ic_launcher_monochrome.png", format="PNG", optimize=True
        )
    print("Wrote Android mipmap legacy + adaptive + background + monochrome sets")

    # 4. Android splash logos
    for density, sz in ANDROID_SPLASH_SIZES.items():
        d_dir = res_root / f"drawable-{density}"
        d_dir.mkdir(parents=True, exist_ok=True)
        standalone_master.resize((sz, sz), Image.Resampling.LANCZOS).save(
            d_dir / "ic_splash_logo.png", format="PNG", optimize=True
        )
    print("Wrote Android drawable splash logo set")


if __name__ == "__main__":
    main()
