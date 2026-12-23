#!/usr/bin/env python3
"""用 Pillow 绘制 1024x1024 App 图标（拾光：暖琥珀底 + 相框 + 山日出 + 星光）。"""
import math
from pathlib import Path
from PIL import Image, ImageDraw

W = H = 1024
img = Image.new("RGB", (W, H), "#F2A33C")
d = ImageDraw.Draw(img)

# 白色相框
d.rounded_rectangle([176, 400, 848, 752], radius=52, fill="#FFFFFF")

# 日出（琥珀圆，先画，让山盖住下半形成山后日出）
d.ellipse([560 - 58, 500 - 58, 560 + 58, 500 + 58], fill="#F2A33C")

# 山（琥珀三角，盖在太阳上）
d.polygon([(240, 720), (512, 528), (784, 720)], fill="#F2A33C")

# 星光（白色四角星，8 顶点内凹）
cx, cy, R, r = 800, 372, 80, 30
pts = []
for i in range(8):
    ang = math.radians(i * 45 - 90)
    rad = R if i % 2 == 0 else r
    pts.append((cx + rad * math.cos(ang), cy + rad * math.sin(ang)))
d.polygon(pts, fill="#FFFFFF")

out = Path(__file__).resolve().parent / "icon.png"
img.save(out)
print("已生成:", out, img.size)
