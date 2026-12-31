#!/usr/bin/env python3
"""UTUVO Type 的圖示：從品牌正本 `company/utuvo-brand/icons/utuvo-type/` 帶進這個 repo，iOS 與 macOS 共用。

2026-12-23 起圖示是 UTUVO 家族那一套（收音的地方是鍵盤的麥克風），這支只負責搬運，不畫圖。要改造型去改正本。
產出：
  assets/branding/AppIcon.icon            Icon Composer 文件（一般、深色、單色），iOS 與 macOS 26 以上
  assets/branding/UTUVOType.icns          macOS 14、15（actool 自己產的只到 256 點，build-app.sh 用這份）
  assets/branding/UTUVOType-1024.png、utuvo-type-logo.png、ios BrandMark   App 裡面的小標，跟主畫面同一張

用法：python3 scripts/make-icon.py [正本資料夾]
"""
import os, shutil, subprocess, sys
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Projects/utuvo/company/utuvo-brand/icons/utuvo-type")
BRANDING = os.path.join(ROOT, "assets", "branding")
MARK = os.path.join(ROOT, "ios", "Assets.xcassets", "BrandMark.imageset")


def rounded(px):
    art = Image.open(os.path.join(SRC, "icon-1024.png")).convert("RGBA")
    mask = Image.new("L", (4096, 4096), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, 4095, 4095), int(4096 * .225), fill=255)
    art.putalpha(mask.resize(art.size, Image.LANCZOS))
    return art.resize((px, px), Image.LANCZOS)


def main():
    package = os.path.join(BRANDING, "AppIcon.icon")
    shutil.rmtree(package, ignore_errors=True)
    shutil.copytree(os.path.join(SRC, "UtuvoType.icon"), package)
    icns = os.path.join(BRANDING, "UTUVOType.icns")
    shutil.copyfile(os.path.join(SRC, "AppIcon.icns"), icns)
    iconset = os.path.join(BRANDING, "UTUVOType.iconset")
    shutil.rmtree(iconset, ignore_errors=True)
    subprocess.run(["iconutil", "-c", "iconset", icns, "-o", iconset], check=True)
    shutil.copyfile(os.path.join(iconset, "icon_512x512@2x.png"), os.path.join(BRANDING, "UTUVOType-1024.png"))
    logo = os.path.join(BRANDING, "utuvo-type-logo.png")
    rounded(Image.open(logo).width).save(logo)
    for name in ("BrandMark@3x.png", "BrandMark-dark@3x.png"):
        rounded(192).save(os.path.join(MARK, name))


if __name__ == "__main__":
    main()
