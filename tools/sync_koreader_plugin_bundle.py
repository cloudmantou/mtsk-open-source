"""Generate or verify mtsk/Core/LocalBooks/LANKOReaderPluginBundle.swift from koreader/hjmy.koplugin/."""
import argparse
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1]
PLUGIN_DIR = ROOT / "koreader" / "hjmy.koplugin"
BUNDLE_PATH = ROOT / "mtsk" / "Core" / "LocalBooks" / "LANKOReaderPluginBundle.swift"


def extract_plugin_version() -> str:
    meta_path = PLUGIN_DIR / "_meta.lua"
    if not meta_path.is_file():
        raise RuntimeError(f"缺失插件元数据文件：{meta_path}")
    meta_text = meta_path.read_text(encoding="utf-8")
    match = re.search(r'version\s*=\s*"([^"]+)"', meta_text)
    if not match or not match.group(1).strip():
        raise RuntimeError(f"未能从 {meta_path} 解析 version 字段")
    return match.group(1).strip()


def render_bundle() -> str:
    lua_files = sorted(PLUGIN_DIR.glob("*.lua"), key=lambda p: p.name)
    if not lua_files:
        raise RuntimeError(f"未找到插件 Lua 源码：{PLUGIN_DIR}")
    plugin_version = extract_plugin_version()

    parts = [
        "//\n",
        "//  LANKOReaderPluginBundle.swift\n",
        "//  mtsk\n",
        "//\n",
        "//  纯 Foundation 的 KOReader 流式同步插件（hjmy.koplugin）内置打包器。\n",
        "//  由 tools/sync_koreader_plugin_bundle.py 从 koreader/hjmy.koplugin/*.lua 生成并校验一致。\n",
        "//\n\n",
        "import Foundation\n\n",
        "enum LANKOReaderPluginBundle {\n",
        f'    static let version = "{plugin_version}"\n',
        '    static let archiveFileName = "hjmy.koplugin.zip"\n',
        '    static let pluginDirectoryName = "hjmy.koplugin"\n',
        '    static let downloadContentDisposition = "attachment; filename=\\"hjmy.koplugin.zip\\""\n\n',
        "    struct SourceFile: Equatable, Sendable {\n",
        "        let relativePath: String\n",
        "        let content: String\n",
        "    }\n\n",
        "    static let files: [SourceFile] = [\n",
    ]

    for idx, path in enumerate(lua_files):
        text = path.read_text(encoding="utf-8").replace("\r\n", "\n")
        if '"""#' in text or '#"""' in text:
            raise ValueError(f"{path} 包含冲突的 Swift 原始多行字符串定界符")
        sep = "," if idx + 1 < len(lua_files) else ""
        parts.append("        SourceFile(\n")
        parts.append(f'            relativePath: "{PLUGIN_DIR.name}/{path.name}",\n')
        parts.append('            content: #"""\n')
        parts.append(text)
        parts.append('\n"""#\n')
        parts.append(f"        ){sep}\n")

    parts.append(
        """    ]

    /// 生成可直接解压至 KOReader plugins/ 目录的标准 Stored ZIP 归档（纯 Foundation，无外部压缩依赖）。
    static func zipData() -> Data {
        var output = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for file in files {
            let nameData = Data(file.relativePath.utf8)
            let payload = Data(file.content.utf8)
            guard entryCount < UInt16.max,
                  nameData.count <= Int(UInt16.max),
                  payload.count <= Int(UInt32.max),
                  output.count <= Int(UInt32.max) else {
                continue
            }

            let crc = crc32(payload)
            let size = UInt32(payload.count)
            let localOffset = UInt32(output.count)
            let flags: UInt16 = nameData.contains(where: { $0 >= 0x80 }) ? 0x0800 : 0

            // Local file header
            output.appendLE32(0x04034b50)
            output.appendLE16(20) // version needed
            output.appendLE16(flags)
            output.appendLE16(0) // method: store
            output.appendLE16(0) // mod time
            output.appendLE16(0) // mod date
            output.appendLE32(crc)
            output.appendLE32(size)
            output.appendLE32(size)
            output.appendLE16(UInt16(nameData.count))
            output.appendLE16(0) // extra length
            output.append(nameData)
            output.append(payload)

            // Central directory header (Unix 0644 regular file attributes)
            centralDirectory.appendLE32(0x02014b50)
            centralDirectory.appendLE16(0x0314) // version made by: Unix + 2.0
            centralDirectory.appendLE16(20) // version needed
            centralDirectory.appendLE16(flags)
            centralDirectory.appendLE16(0) // method: store
            centralDirectory.appendLE16(0) // mod time
            centralDirectory.appendLE16(0) // mod date
            centralDirectory.appendLE32(crc)
            centralDirectory.appendLE32(size)
            centralDirectory.appendLE32(size)
            centralDirectory.appendLE16(UInt16(nameData.count))
            centralDirectory.appendLE16(0) // extra length
            centralDirectory.appendLE16(0) // comment length
            centralDirectory.appendLE16(0) // disk start
            centralDirectory.appendLE16(0) // internal attrs
            centralDirectory.appendLE32(0x81A40000) // external attrs: -rw-r--r--
            centralDirectory.appendLE32(localOffset)
            centralDirectory.append(nameData)

            entryCount += 1
        }

        let centralOffset = UInt32(output.count)
        let centralSize = UInt32(centralDirectory.count)
        output.append(centralDirectory)

        // End of central directory record
        output.appendLE32(0x06054b50)
        output.appendLE16(0) // disk number
        output.appendLE16(0) // disk with CD
        output.appendLE16(entryCount)
        output.appendLE16(entryCount)
        output.appendLE32(centralSize)
        output.appendLE32(centralOffset)
        output.appendLE16(0) // comment length
        return output
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let lookup = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[lookup] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendLE32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
"""
    )
    return "".join(parts)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="仅检查内置 Swift 文件与 Lua 源码是否一致")
    args = parser.parse_args()

    expected = render_bundle()
    if args.check:
        if not BUNDLE_PATH.is_file():
            print(f"缺失内置插件包：{BUNDLE_PATH}", file=sys.stderr)
            return 1
        actual = BUNDLE_PATH.read_text(encoding="utf-8").replace("\r\n", "\n")
        if actual != expected:
            print("LANKOReaderPluginBundle.swift 与 koreader/hjmy.koplugin/*.lua 不一致，请运行 tools/sync_koreader_plugin_bundle.py", file=sys.stderr)
            return 1
        print("KOReader 插件内置包校验一致。")
        return 0

    BUNDLE_PATH.write_text(expected, encoding="utf-8", newline="\n")
    print(f"已更新 {BUNDLE_PATH}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
