"""Build-free verification tests for koreader/hjmy.koplugin and LANKOReaderPluginBundle.swift."""
import io
from pathlib import Path
import re
import struct
import sys
import unittest
import zipfile
import zlib


TOOLS = Path(__file__).resolve().parents[1]
ROOT = TOOLS.parent
PLUGIN_DIR = ROOT / "koreader" / "hjmy.koplugin"
BUNDLE_PATH = ROOT / "mtsk" / "Core" / "LocalBooks" / "LANKOReaderPluginBundle.swift"
sys.path.insert(0, str(TOOLS))
import sync_koreader_plugin_bundle as sync_bundle


def strip_lua_comments_and_strings(source: str) -> str:
    """Replace Lua comments and string literals with spaces while preserving newlines."""
    out = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        # Comments: --[[...]] or --...
        if ch == "-" and i + 1 < n and source[i + 1] == "-":
            if i + 2 < n and source[i + 2] == "[":
                m = re.match(r"\[(=*)\[", source[i + 2:])
                if m:
                    close = "]" + m.group(1) + "]"
                    end = source.find(close, i + 2 + len(m.group(0)))
                    end = n if end < 0 else end + len(close)
                    out.append("\n" * source[i:end].count("\n"))
                    i = end
                    continue
            end = source.find("\n", i)
            end = n if end < 0 else end
            i = end
            continue
        # Long strings [[...]]
        if ch == "[":
            m = re.match(r"\[(=*)\[", source[i:])
            if m:
                close = "]" + m.group(1) + "]"
                end = source.find(close, i + len(m.group(0)))
                end = n if end < 0 else end + len(close)
                out.append("\n" * source[i:end].count("\n"))
                i = end
                continue
        # Short strings '...' or "..."
        if ch in ("'", '"'):
            quote = ch
            i += 1
            while i < n:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == quote:
                    i += 1
                    break
                if source[i] == "\n":
                    out.append("\n")
                i += 1
            out.append(" ")
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def build_stored_zip_like_swift(entries: list[tuple[str, bytes]]) -> bytes:
    """Mirror LANKOReaderPluginBundle.zipData() byte layout to verify ZIP validity via stdlib zipfile."""
    out = bytearray()
    central = bytearray()
    for name, payload in entries:
        name_bytes = name.encode("utf-8")
        crc = zlib.crc32(payload) & 0xFFFFFFFF
        size = len(payload)
        offset = len(out)
        flags = 0x0800 if any(b >= 0x80 for b in name_bytes) else 0
        out += struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, flags, 0, 0, 0, crc, size, size, len(name_bytes), 0)
        out += name_bytes + payload
        central += struct.pack(
            "<IHHHHHHIIIHHHHHII",
            0x02014B50, 0x0314, 20, flags, 0, 0, 0, crc, size, size, len(name_bytes), 0, 0, 0, 0, 0x81A40000, offset
        )
        central += name_bytes
    cd_offset = len(out)
    cd_size = len(central)
    out += central
    out += struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(entries), len(entries), cd_size, cd_offset, 0)
    return bytes(out)


class KOReaderPluginBundleTests(unittest.TestCase):
    def test_embedded_swift_bundle_matches_lua_sources_byte_for_byte(self):
        expected = sync_bundle.render_bundle()
        self.assertTrue(BUNDLE_PATH.is_file(), f"Missing {BUNDLE_PATH}")
        actual = BUNDLE_PATH.read_text(encoding="utf-8").replace("\r\n", "\n")
        self.assertEqual(actual, expected, "LANKOReaderPluginBundle.swift out of sync with koreader/hjmy.koplugin/")
        self.assertNotIn("hqmy", actual.lower(), "LANKOReaderPluginBundle.swift must use hjmy, not hqmy")

    def test_swift_multiline_raw_delimiters_have_zero_indentation(self):
        content = BUNDLE_PATH.read_text(encoding="utf-8")
        openings = re.findall(r'^.*#"""$', content, flags=re.M)
        closings = re.findall(r'^.*"""#$', content, flags=re.M)
        self.assertEqual(len(openings), 6)
        self.assertEqual(len(closings), 6)
        for line in closings:
            self.assertEqual(line, '"""#', f"Closing delimiter must stay at column 0 for Swift compilation: {line!r}")

    def test_lua_files_are_luajit_5_1_safe_and_structurally_balanced(self):
        expected_names = {
            "_meta.lua",
            "hjmy_api.lua",
            "hjmy_cache.lua",
            "hjmy_prefetch.lua",
            "hjmy_xhtml.lua",
            "main.lua",
        }
        actual_names = {p.name for p in PLUGIN_DIR.glob("*.lua")}
        self.assertEqual(actual_names, expected_names)

        for path in sorted(PLUGIN_DIR.glob("*.lua")):
            raw = path.read_text(encoding="utf-8")
            self.assertFalse(raw.startswith("\ufeff"), f"{path.name} must not have UTF-8 BOM")
            self.assertNotIn("hqmy", raw.lower(), f"{path.name} must not contain old 'hqmy' spelling")
            stripped = strip_lua_comments_and_strings(raw)

            # KOReader runs LuaJIT 2.1 (Lua 5.1): disallow Lua 5.3 floor-division operator.
            self.assertNotIn("//", stripped, f"{path.name} uses Lua 5.3 '//' operator incompatible with LuaJIT")

            # Kindle/Kobo KOReader bundles LuaFileSystem as `libs/libkoreader-lfs`, NOT global `lfs`.
            # Only hjmy_cache.lua may keep `require("lfs")` as a pcall fallback after `libs/libkoreader-lfs`.
            if path.name == "hjmy_cache.lua":
                self.assertIn('libs/libkoreader-lfs', raw, "hjmy_cache.lua must load libs/libkoreader-lfs first")
            else:
                self.assertNotIn('require("lfs")', raw, f"{path.name} must not bare-require('lfs') on KOReader")
                self.assertNotIn("require('lfs')", raw, f"{path.name} must not bare-require('lfs') on KOReader")
            if path.name == "main.lua":
                self.assertIn('sorting_hint = "tools"', raw, "main.lua should register under top-level Wrench (tools) menu")
                self.assertIn("expects_past_first_page", raw, "main.lua must guard against CREngine page-1 XPointer false positives")
            if path.name == "hjmy_xhtml.lua":
                self.assertNotIn("hjmy-sub", raw, "hjmy_xhtml.lua must not inject redundant chapter/book subtitle line")
                self.assertIn("first_paragraph_duplicates_title", raw, "hjmy_xhtml.lua must deduplicate leading chapter title")
                self.assertIn("fraction_to_utf16", raw, "hjmy_xhtml.lua must support fraction fallback when offset is 0")

            # Verify balanced (), [], {} delimiters.
            stack = []
            pairs = {")": "(", "]": "[", "}": "{"}
            for ch in stripped:
                if ch in "([{":
                    stack.append(ch)
                elif ch in pairs:
                    self.assertTrue(stack and stack[-1] == pairs[ch], f"{path.name} has unbalanced '{ch}'")
                    stack.pop()
            self.assertEqual(stack, [], f"{path.name} has unclosed delimiters: {stack}")

            # Verify balanced Lua block keywords (function/if/for/while/repeat/do vs end/until).
            tokens = re.findall(r"\b(?:function|if|then|elseif|else|for|while|do|repeat|until|end)\b", stripped)
            depth = 0
            pending_loop_do = False
            for tok in tokens:
                if tok in ("for", "while"):
                    pending_loop_do = True
                elif tok == "do":
                    if pending_loop_do:
                        pending_loop_do = False
                    depth += 1
                elif tok in ("function", "if", "repeat"):
                    depth += 1
                elif tok in ("end", "until"):
                    depth -= 1
                    self.assertGreaterEqual(depth, 0, f"{path.name} has stray '{tok}'")
            self.assertEqual(depth, 0, f"{path.name} has unbalanced block depth {depth}")

    def test_stored_zip_layout_passes_python_zipfile_integrity_check(self):
        entries = [
            (f"hjmy.koplugin/{p.name}", p.read_bytes().replace(b"\r\n", b"\n"))
            for p in sorted(PLUGIN_DIR.glob("*.lua"))
        ]
        archive_bytes = build_stored_zip_like_swift(entries)
        with zipfile.ZipFile(io.BytesIO(archive_bytes), "r") as zf:
            self.assertIsNone(zf.testzip())
            self.assertEqual(zf.namelist(), [name for name, _ in entries])
            for name, payload in entries:
                self.assertEqual(zf.read(name), payload)
                info = zf.getinfo(name)
                self.assertEqual(info.compress_type, zipfile.ZIP_STORED)
                self.assertEqual((info.external_attr >> 16) & 0o777, 0o644)


if __name__ == "__main__":
    unittest.main()
