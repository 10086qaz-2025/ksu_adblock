#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""纯 Python 的 zipalign：把 STORED（未压缩）条目的 data offset 对齐到 4 字节。
本机 aarch64 跑不了 Android SDK 里的 x86_64 zipalign，但 Android 11+ 强制要求
resources.arsc 未压缩且 4 字节对齐，否则安装被系统拒绝
（INSTALL_PARSE_FAILED_RESOURCES_ARSC_COMPRESSED）。
用法：python3 zipalign.py <in.apk> <out.apk>
"""
import sys, zipfile

ALIGN = 4

def align(src, dst):
    zin = zipfile.ZipFile(src)
    zout = zipfile.ZipFile(dst, 'w')
    offset = 0
    for item in zin.infolist():
        data = zin.read(item.filename)
        name_b = item.filename.encode('utf-8')
        extra = b''
        if item.compress_type == zipfile.ZIP_STORED:
            base = offset + 30 + len(name_b)
            pad = (ALIGN - base % ALIGN) % ALIGN
            if pad:
                extra = b'\x00' * pad
        zi = zipfile.ZipInfo(item.filename)
        zi.compress_type = item.compress_type
        zi.date_time = item.date_time
        zi.external_attr = item.external_attr
        zi.extra = extra
        zout.writestr(zi, data)
        offset += 30 + len(name_b) + len(extra) + zi.compress_size
    zout.close(); zin.close()
    print('aligned:', dst)

if __name__ == '__main__':
    if len(sys.argv) != 3:
        print('usage: zipalign.py <in.apk> <out.apk>'); sys.exit(1)
    align(sys.argv[1], sys.argv[2])
