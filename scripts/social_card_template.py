#!/usr/bin/env python3
"""Unified social card template (same 1200x630 / 1280x640 layout as the seven
products exported on 2026-12-25). One function, `render`, drives every card.

The layout is HTML/CSS rendered by headless Chrome, so the type ramp, gradient
and frame treatment are literally the same stylesheet as the other products:

    brand   58px icon + 30px name, top 65px, left 64 (72 on GitHub size)
    copy    461px column (495 on GitHub size) from top 183px
            h1 51px/1.09 weight 800, second line in the accent colour
            p  25px/1.38 weight 500, max 443px, 29px below the headline
    footer  19px weight 650, bottom 67px
    visual  594x506 (615x506) at left 548 (595): label row + 414px frame
            rgba(255,255,255,.64) border rgba(94,113,135,.19) radius 17px,
            screenshot contained inside, radius 10px

Callers pass a product dict (palette + per-language copy) and the output path.
Headlines that are too wide shrink from 51px down to 34px before rendering.

Keep this file byte-identical across products; only the copy and palette in the
calling script change.
"""
from __future__ import annotations

import base64
import shutil
import subprocess
import tempfile
from pathlib import Path
from string import Template

CHROME_CANDIDATES = (
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
)

CSS = """*{box-sizing:border-box}
html,body{width:${W}px;height:${H}px;margin:0;overflow:hidden}
body{font-family:-apple-system,BlinkMacSystemFont,"Helvetica Neue",Arial,"PingFang SC","Hiragino Sans","Apple SD Gothic Neo",sans-serif;
 color:${ink};background:linear-gradient(125deg,${bg} 12%,${end} 100%);position:relative}
.brand{position:absolute;top:65px;left:${brand_left}px;display:flex;align-items:center;gap:15px;font-size:30px;font-weight:760;letter-spacing:-.8px}
.brand img{width:58px;height:58px;object-fit:contain}
.copy{position:absolute;top:183px;left:${copy_left}px;width:${copy_width}px}
h1{margin:0;font-size:51px;font-weight:800;line-height:1.09;letter-spacing:-1.5px}
h1 span{display:block;white-space:nowrap}h1 span:last-child{color:${accent}}
.description{font-size:25px;line-height:1.38;letter-spacing:-.25px;max-width:443px;margin:29px 0 0;color:${muted};font-weight:500}
footer{position:absolute;bottom:67px;left:${copy_left}px;font-size:19px;font-weight:650;color:${muted}}
.visual{position:absolute;left:${vx}px;top:${vy}px;width:${vw}px;height:506px;display:flex;flex-direction:column;justify-content:center;align-items:stretch;gap:12px}
.visual-label{display:flex;justify-content:space-between;align-items:baseline;gap:15px;color:${ink};font-size:17px;font-weight:700;letter-spacing:-.13px}
.visual-label small{font-size:15px;color:${muted};font-weight:600;text-align:right;white-space:nowrap}
.frame{border-radius:17px;background:rgba(255,255,255,.64);border:1px solid rgba(94,113,135,.19);box-shadow:0 20px 40px rgba(18,37,61,.21);width:100%;height:414px;padding:8px;display:flex;align-items:center;justify-content:center;overflow:hidden}
.frame img{width:100%;height:100%;object-fit:contain;object-position:center;display:block;border-radius:10px}
"""

SHRINK = """<script>
const h=document.querySelector('h1'),spans=[...h.children];
let n=51;while(spans.some(el=>el.scrollWidth>el.clientWidth)&&n>=34){h.style.fontSize=(--n)+'px'}
</script>"""


def _data_uri(path: Path) -> str:
    mime = "image/png" if path.suffix.lower() == ".png" else "image/webp"
    return f"data:{mime};base64,{base64.b64encode(path.read_bytes()).decode()}"


def _esc(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def chrome() -> str:
    for candidate in CHROME_CANDIDATES:
        if Path(candidate).exists():
            return candidate
    found = shutil.which("google-chrome") or shutil.which("chromium")
    if not found:
        raise SystemExit("Chrome not found: the unified social card template renders through headless Chrome.")
    return found


def html(product: dict, lang: str, github: bool) -> str:
    copy = product["en"] if lang == "en" else product["copy"][lang]
    palette = product["palette"]
    W, H = (1280, 640) if github else (1200, 630)
    css = Template(CSS).substitute(
        W=W, H=H, **palette,
        brand_left=72 if github else 64,
        copy_left=74 if github else 66,
        copy_width=495 if github else 461,
        vx=595 if github else 548,
        vy=66 if github else 62,
        vw=615 if github else 594,
    )
    lines = "".join(f"<span>{_esc(line)}</span>" for line in copy["lines"])
    return (
        f'<!doctype html><html lang="{lang}"><meta charset="utf-8"><style>{css}</style><body>'
        f'<div class="brand"><img src="{_data_uri(Path(product["icon"]))}" alt=""><span>{_esc(product["name"])}</span></div>'
        f'<main class="copy"><h1>{lines}</h1><p class="description">{_esc(copy["desc"])}</p></main>'
        f'<aside class="visual"><div class="visual-label"><span>{_esc(copy["label"])}</span>'
        f'<small>{_esc(copy["detail"])}</small></div>'
        f'<div class="frame"><img src="{_data_uri(Path(product["screen"]))}" alt=""></div></aside>'
        f'<footer>{_esc(product["footer"][lang])}</footer>{SHRINK}</body></html>'
    )


def render(product: dict, lang: str, out: Path, github: bool = False) -> Path:
    """Render one card. `out` is a .png path; parent directories are created."""
    W, H = (1280, 640) if github else (1200, 630)
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="unified-card-") as tmp:
        page = Path(tmp) / "card.html"
        page.write_text(html(product, lang, github), encoding="utf-8")
        shot = Path(tmp) / "card.png"
        subprocess.run(
            [
                chrome(), "--headless=new", "--no-sandbox", "--disable-gpu",
                "--hide-scrollbars", "--force-device-scale-factor=1",
                "--force-color-profile=srgb",
                f"--window-size={W},{H}", "--virtual-time-budget=3000",
                f"--user-data-dir={Path(tmp) / 'profile'}", f"--screenshot={shot}",
                page.as_uri(),
            ],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        shutil.move(str(shot), out)
    from PIL import Image
    with Image.open(out) as image:
        if image.size != (W, H):
            raise SystemExit(f"{out.name}: expected {W}x{H}, got {image.size}")
        if image.convert("RGB").getbbox() is None:
            raise SystemExit(f"{out.name}: rendered blank")
    return out
