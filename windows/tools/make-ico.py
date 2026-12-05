"""把几张 PNG 合成一个 Windows 的 .ico（每一张直接以 PNG 存进去，Windows Vista 以后都认）。
用法：python3 make-ico.py <输出.ico> <16.png> <32.png> ..."""
import struct
import sys


def size_of(png):
    # PNG 的宽高在 IHDR 里：第 16-24 字节。
    width, height = struct.unpack('>II', png[16:24])
    return width, height


def main():
    out, files = sys.argv[1], sys.argv[2:]
    images = [open(f, 'rb').read() for f in files]
    header = struct.pack('<HHH', 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries, data = b'', b''
    for png in images:
        w, h = size_of(png)
        entries += struct.pack('<BBBBHHII', w % 256, h % 256, 0, 0, 1, 32, len(png), offset + len(data))
        data += png
    with open(out, 'wb') as f:
        f.write(header + entries + data)


if __name__ == '__main__':
    main()
