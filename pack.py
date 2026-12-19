#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
净网·去广告 模块打包脚本（复原版，规则对齐 v3.9.84~99 历史包）
- 只打包模块必需文件；排除 .git/docs/site/README.md/.gitignore/产物/pack.py
- 权限：*.sh 与 bin/* -> 0755，其余 -> 0644
- 末尾生成 .sha256
用法：python3 pack.py --out /path/to/xxx.zip [--docsdir docs]
"""
import os, sys, zipfile, hashlib, argparse, stat

BASE = os.path.dirname(os.path.abspath(__file__))

EXCLUDE_DIRS = {'.git', 'node_modules', '__pycache__', 'docs', 'site', 'tests', 'dev', '.idea', '.vscode'}
EXCLUDE_FILES = {'README.md', '.gitignore', 'pack.py', '.DS_Store'}
EXCLUDE_SUFFIX = ('.zip', '.sha256', '.tmp', '.bak', '.swp', '~')


def read_version():
    with open(os.path.join(BASE, 'module.prop'), encoding='utf-8') as f:
        for line in f:
            if line.startswith('version='):
                return line.split('=', 1)[1].strip()
    raise SystemExit('module.prop 缺少 version=')


def release_id(version):
    """Keep published asset names stable while showing the test label in Chinese."""
    suffix = ' 测试版'
    return version[:-len(suffix)] + '-test' if version.endswith(suffix) else version


def collect():
    files = []
    for root, dirs, names in os.walk(BASE):
        dirs[:] = [d for d in dirs if d not in EXCLUDE_DIRS]
        for n in names:
            if n in EXCLUDE_FILES or n.endswith(EXCLUDE_SUFFIX):
                continue
            full = os.path.join(root, n)
            rel = os.path.relpath(full, BASE).replace(os.sep, '/')
            files.append(rel)
    files.sort()
    return files


def is_exec(rel):
    if rel.endswith('.sh'):
        return True
    if rel.startswith('bin/') and not rel.endswith('.apk'):
        return True
    return False


def verify_apk_align():
    """内置 APK 的 resources.arsc 必须未压缩且 4 字节对齐。
    Android 11+ 强制要求；上一版就因为 dex 变大导致偏移从 1464 变 1463，
    装不上了（用户反馈「点安装没反应」）。这里做成打包前硬校验，防止再犯。"""
    apk = os.path.join(BASE, 'bin/skip/ksu-skip.apk')
    if not os.path.exists(apk):
        return
    with zipfile.ZipFile(apk) as z:
        try:
            i = z.getinfo('resources.arsc')
        except KeyError:
            return
        if i.compress_type != zipfile.ZIP_STORED:
            raise SystemExit('APK 校验失败：resources.arsc 被压缩了，Android 11+ 会拒装')
        with open(apk, 'rb') as f:
            f.seek(i.header_offset)
            h = f.read(30)
            nlen = int.from_bytes(h[26:28], 'little')
            elen = int.from_bytes(h[28:30], 'little')
            data_off = i.header_offset + 30 + nlen + elen
        if data_off % 4 != 0:
            raise SystemExit(f'APK 校验失败：resources.arsc 未 4 字节对齐（offset={data_off}）。'
                             '请先 python3 ../skipapk/zipalign.py build/raw.apk build/aligned.apk 再签名')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True)
    ap.add_argument('--docsdir', default=None, help='复制一份英文名到 docs/ 并生成 sha256')
    args = ap.parse_args()

    ver = read_version()
    verify_apk_align()
    files = collect()

    # 写临时 zip 到目标同目录，再原子改名
    out = os.path.abspath(args.out)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    tmp = out + '.tmp'

    with zipfile.ZipFile(tmp, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for rel in files:
            full = os.path.join(BASE, rel)
            zi = zipfile.ZipInfo(rel)
            mode = 0o755 if is_exec(rel) else 0o644
            zi.external_attr = (stat.S_IFREG | mode) << 16
            zi.date_time = (2026, 1, 1, 0, 0, 0)  # 固定时间戳，保证可复现
            zi.compress_type = zipfile.ZIP_DEFLATED
            with open(full, 'rb') as fp:
                z.writestr(zi, fp.read())

    os.replace(tmp, out)

    # sha256
    h = hashlib.sha256()
    with open(out, 'rb') as fp:
        for chunk in iter(lambda: fp.read(1 << 20), b''):
            h.update(chunk)
    sha = h.hexdigest()
    with open(out + '.sha256', 'w', encoding='utf-8') as fp:
        fp.write(f'{sha}  {os.path.basename(out)}\n')

    print(f'version : {ver}')
    print(f'files   : {len(files)}')
    print(f'out     : {out}')
    print(f'sha256  : {sha}')

    if args.docsdir:
        import shutil
        ddir = os.path.join(BASE, args.docsdir) if not os.path.isabs(args.docsdir) else args.docsdir
        os.makedirs(ddir, exist_ok=True)
        en_name = f'ksu_adblock-{release_id(ver)}.zip'
        dst = os.path.join(ddir, en_name)
        shutil.copyfile(out, dst)
        with open(dst + '.sha256', 'w', encoding='utf-8') as fp:
            fp.write(f'{sha}  {en_name}\n')
        print(f'docs    : {dst}')
        print(f'docs_sha: {dst}.sha256')


if __name__ == '__main__':
    main()
