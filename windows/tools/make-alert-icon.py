"""托盘图标的「有新提醒」版本：原来的图标右下角加一个绿点（AI 对话有新进展时用）。
用法：python3 tools/make-alert-icon.py   （生成 assets/icon-alert.ico 和 assets/tray-alert.png）"""
import io
import os
import struct
from PIL import Image, ImageDraw

here = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'assets')
GREEN = (52, 199, 89, 255)


def with_dot(base, size):
    scale = 8
    big = base.resize((size * scale, size * scale), Image.LANCZOS)
    draw = ImageDraw.Draw(big)
    d = size * scale * 0.5          # 绿点直径：图标的一半
    ring = size * scale * 0.07      # 白边
    x1 = size * scale - 0.5
    y1 = size * scale - 0.5
    draw.ellipse((x1 - d - ring, y1 - d - ring, x1, y1), fill=(255, 255, 255, 255))
    draw.ellipse((x1 - d, y1 - d, x1 - ring, y1 - ring), fill=GREEN)
    return big.resize((size, size), Image.LANCZOS)


def ico(images, path):
    header = struct.pack('<HHH', 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries, data = b'', b''
    for img in images:
        buf = io.BytesIO()
        img.save(buf, 'PNG')
        png = buf.getvalue()
        w, h = img.size
        entries += struct.pack('<BBBBHHII', w % 256, h % 256, 0, 0, 1, 32, len(png), offset + len(data))
        data += png
    with open(path, 'wb') as f:
        f.write(header + entries + data)


base = Image.open(os.path.join(here, 'icon.png')).convert('RGBA')
ico([with_dot(base, s) for s in (16, 20, 24, 32, 40, 48, 64)], os.path.join(here, 'icon-alert.ico'))
tray = Image.open(os.path.join(here, 'tray.png')).convert('RGBA')
with_dot(tray, 32).save(os.path.join(here, 'tray-alert.png'))
print('ok')
