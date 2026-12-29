#!/usr/bin/env python3
"""把项目里的 Markdown 文档导出成适合打印的 PDF。

用法：
    ./tools/md2pdf.py docs/VERIFICATION.md              # 生成 docs/VERIFICATION.pdf
    ./tools/md2pdf.py docs/VERIFICATION.md /tmp/a.pdf   # 指定输出路径
    ./tools/md2pdf.py docs/VERIFICATION.md --html       # 只生成 HTML（调样式用）
    ./tools/md2pdf.py docs/VERIFICATION.md --keep-html  # 生成 PDF 同时保留 HTML

依赖：
    - python3 与 python-markdown（pip3 install markdown）
    - Google Chrome / Microsoft Edge / Chromium 任一（用 headless 打印为 PDF）

实现要点：
    1. 先把列表里缩进的 ``` 围栏代码块提到行首，否则 python-markdown 认不出围栏，
       代码会被当成普通文本、多行粘成一行；
    2. 用 A4 + 中文字体 + 表格/代码块样式的 CSS 渲染 HTML；
    3. 交给 Chrome headless --print-to-pdf，无页眉页脚。
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

BROWSERS = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
]

CSS = """
  @page { size: A4; margin: 16mm 14mm 16mm 14mm; }
  html { -webkit-print-color-adjust: exact; }
  body {
    font-family: -apple-system, "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", sans-serif;
    font-size: 10.5pt;
    line-height: 1.62;
    color: #1d1d1f;
    margin: 0;
  }
  h1 { font-size: 19pt; margin: 0 0 10pt; padding-bottom: 6pt; border-bottom: 2px solid #d2d2d7; }
  h2 { font-size: 14pt; margin: 18pt 0 8pt; padding-bottom: 4pt; border-bottom: 1px solid #e5e5ea;
       page-break-after: avoid; }
  h3 { font-size: 11.5pt; margin: 13pt 0 6pt; page-break-after: avoid; }
  p, li { margin: 4pt 0; }
  ul, ol { padding-left: 18pt; margin: 4pt 0; }
  code {
    font-family: "SF Mono", Menlo, Consolas, monospace;
    font-size: 9pt;
    background: #f5f5f7;
    padding: 1pt 3pt;
    border-radius: 3px;
  }
  pre {
    background: #f5f5f7;
    border: 1px solid #e5e5ea;
    border-radius: 5px;
    padding: 8pt 10pt;
    margin: 6pt 0;
    white-space: pre-wrap;
    word-break: break-all;
    page-break-inside: avoid;
  }
  pre code { background: none; padding: 0; font-size: 8.8pt; line-height: 1.45;
             white-space: inherit; word-break: inherit; }
  blockquote {
    margin: 8pt 0;
    padding: 6pt 10pt;
    background: #f5f5f7;
    border-left: 3px solid #b0b0b8;
    color: #3a3a3c;
    font-size: 9.5pt;
  }
  table {
    border-collapse: collapse;
    width: 100%;
    margin: 8pt 0;
    font-size: 9pt;
    page-break-inside: auto;
  }
  th, td { border: 1px solid #d2d2d7; padding: 4pt 6pt; text-align: left; vertical-align: top; }
  th { background: #f5f5f7; font-weight: 600; }
  tr { page-break-inside: avoid; }
  hr { border: none; border-top: 1px solid #e5e5ea; margin: 14pt 0; }
  strong { font-weight: 600; }
"""


def die(msg: str) -> None:
    print(f"❌ {msg}", file=sys.stderr)
    sys.exit(1)


def dedent_fences(md: str) -> str:
    """把缩进在列表里的 ``` 代码块提到行首，保持代码多行结构"""
    out, in_fence, indent = [], False, 0
    for line in md.split("\n"):
        stripped = line.lstrip(" ")
        if stripped.startswith("```"):
            if not in_fence:
                in_fence = True
                indent = len(line) - len(stripped)
                out.append(stripped)
                continue
            in_fence = False
            out.append("```")
            continue
        if in_fence:
            cut = min(indent, len(line) - len(line.lstrip(" ")))
            out.append(line[cut:])
        else:
            out.append(line)
    return "\n".join(out)


def find_browser() -> str:
    for path in BROWSERS:
        if os.path.isfile(path):
            return path
    for name in ("google-chrome", "chromium", "chrome"):
        found = shutil.which(name)
        if found:
            return found
    die("找不到 Chrome/Edge/Chromium，无法打印 PDF。可先装 Chrome，或加 --html 后自己用 Safari 打印。")


def md_to_html(src: str) -> str:
    try:
        import markdown
    except ImportError:
        die("缺少 python-markdown：pip3 install markdown")

    text = open(src, encoding="utf-8").read()
    body = markdown.markdown(
        dedent_fences(text),
        extensions=["tables", "fenced_code", "sane_lists"],
        output_format="html5",
    )
    title = os.path.splitext(os.path.basename(src))[0]
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>{title}</title>
<style>{CSS}</style>
</head>
<body>
{body}
</body>
</html>
"""


def page_count(pdf: str) -> int:
    """从 PDF 里粗略取页数（/Type /Pages 下的 /Count）"""
    try:
        data = open(pdf, "rb").read()
    except OSError:
        return 0
    counts = [int(m.group(1)) for m in re.finditer(rb"/Type\s*/Pages.{0,200}?/Count\s+(\d+)", data, re.S)]
    return max(counts) if counts else 0


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    flags = {a for a in sys.argv[1:] if a.startswith("--")}

    if not args:
        print(__doc__)
        sys.exit(1)

    src = args[0]
    if not os.path.isfile(src):
        die(f"文件不存在：{src}")

    html_only = "--html" in flags
    keep_html = "--keep-html" in flags or html_only
    dst = args[1] if len(args) > 1 else os.path.splitext(src)[0] + ".pdf"

    html = md_to_html(src)

    if html_only:
        html_path = os.path.splitext(src)[0] + ".html"
        open(html_path, "w", encoding="utf-8").write(html)
        print(f"✓ HTML 已生成：{html_path}")
        return

    with tempfile.NamedTemporaryFile("w", suffix=".html", delete=False, encoding="utf-8") as fh:
        fh.write(html)
        tmp_html = fh.name

    try:
        browser = find_browser()
        result = subprocess.run(
            [browser, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
             f"--print-to-pdf={dst}", f"file://{tmp_html}"],
            capture_output=True, text=True,
        )
        if not os.path.isfile(dst) or os.path.getsize(dst) == 0:
            tail = (result.stderr or "").strip().splitlines()[-3:]
            die("打印失败：" + (" / ".join(tail) if tail else "未知错误"))
    finally:
        if keep_html:
            html_path = os.path.splitext(dst)[0] + ".html"
            shutil.move(tmp_html, html_path)
            print(f"✓ HTML 已保留：{html_path}")
        else:
            os.unlink(tmp_html)

    pages = page_count(dst)
    size = os.path.getsize(dst) / 1024
    print(f"✓ PDF 已生成：{dst}（{pages} 页，{size:.0f} KB）")


if __name__ == "__main__":
    main()
