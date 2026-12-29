/*
 * winpr-text-unescape.c
 *
 * 背景：FreeRDP 3.33 起，winpr 把 "text/plain" 当作“非 Windows 平台 = ASCII + \uXXXX 转义”
 * （见 winpr/libwinpr/clipboard/synthetic.c 中 format_is_utf8() 的注释与实现）。
 * gnome-remote-desktop 50.2 向 winpr 取 "text/plain" 时就会拿到被转义成 \u9e21 形式的内容，
 * 于是 RDP 客户端复制的中文到了 Linux 剪贴板就变成 \uXXXX。
 *
 * 做法：包装 winpr 已导出的 ClipboardGetData()，仅当请求格式是 "text/plain" 时，
 * 把返回数据里的 \uXXXX（含代理对）还原成 UTF-8。删除本 .so 与对应 systemd drop-in 即可完全还原。
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef void *(*clipboard_get_data_t)(void *, uint32_t, uint32_t *);
typedef uint32_t (*clipboard_get_format_id_t)(void *, const char *);

static clipboard_get_data_t real_clipboard_get_data;
static clipboard_get_format_id_t real_clipboard_get_format_id;

static int hexval(int c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

static int read_escape(const unsigned char *buf, size_t len, uint32_t *cp)
{
	if (len < 6 || buf[0] != '\\' || buf[1] != 'u')
		return 0;

	const int h0 = hexval(buf[2]), h1 = hexval(buf[3]), h2 = hexval(buf[4]), h3 = hexval(buf[5]);
	if (h0 < 0 || h1 < 0 || h2 < 0 || h3 < 0)
		return 0;

	*cp = (uint32_t)((h0 << 12) | (h1 << 8) | (h2 << 4) | h3);
	return 1;
}

static size_t append_utf8(unsigned char *dst, uint32_t cp)
{
	if (cp < 0x80)
	{
		dst[0] = (unsigned char)cp;
		return 1;
	}
	if (cp < 0x800)
	{
		dst[0] = (unsigned char)(0xc0 | (cp >> 6));
		dst[1] = (unsigned char)(0x80 | (cp & 0x3f));
		return 2;
	}
	if (cp < 0x10000)
	{
		dst[0] = (unsigned char)(0xe0 | (cp >> 12));
		dst[1] = (unsigned char)(0x80 | ((cp >> 6) & 0x3f));
		dst[2] = (unsigned char)(0x80 | (cp & 0x3f));
		return 3;
	}
	dst[0] = (unsigned char)(0xf0 | (cp >> 18));
	dst[1] = (unsigned char)(0x80 | ((cp >> 12) & 0x3f));
	dst[2] = (unsigned char)(0x80 | ((cp >> 6) & 0x3f));
	dst[3] = (unsigned char)(0x80 | (cp & 0x3f));
	return 4;
}

/* 原地还原，返回新长度 */
static size_t unescape_in_place(unsigned char *buf, size_t len)
{
	size_t out = 0;
	size_t i = 0;

	while (i < len)
	{
		uint32_t cp = 0;
		if (read_escape(buf + i, len - i, &cp))
		{
			size_t used = 6;
			if (cp >= 0xd800 && cp <= 0xdbff)
			{
				uint32_t lo = 0;
				if (read_escape(buf + i + 6, len - i - 6, &lo) && lo >= 0xdc00 && lo <= 0xdfff)
				{
					cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
					used = 12;
				}
			}
			out += append_utf8(buf + out, cp);
			i += used;
			continue;
		}
		buf[out++] = buf[i++];
	}

	return out;
}

void *ClipboardGetData(void *clipboard, uint32_t formatId, uint32_t *pSize)
{
	if (!real_clipboard_get_data)
	{
		real_clipboard_get_data = (clipboard_get_data_t)dlsym(RTLD_NEXT, "ClipboardGetData");
		real_clipboard_get_format_id =
		    (clipboard_get_format_id_t)dlsym(RTLD_NEXT, "ClipboardGetFormatId");
		if (!real_clipboard_get_data)
			return NULL;
	}

	void *data = real_clipboard_get_data(clipboard, formatId, pSize);
	if (!data || !pSize || (*pSize == 0) || !real_clipboard_get_format_id)
		return data;

	if (formatId != real_clipboard_get_format_id(clipboard, "text/plain"))
		return data;

	const size_t len = *pSize;
	const size_t unescaped = unescape_in_place((unsigned char *)data, len);
	if (unescaped < len)
	{
		((unsigned char *)data)[unescaped] = '\0';
		*pSize = (uint32_t)unescaped;
	}
	return data;
}
