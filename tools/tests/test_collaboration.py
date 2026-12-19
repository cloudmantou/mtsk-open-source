"""Exercise the checks on isolated Git snapshots without touching the app."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))
from check_architecture_docs import ENTRY_LINKS, local_links
from check_module_boundaries import findings


class BoundaryRules(unittest.TestCase):
    def test_layers(self):
        for path, code, expected in [
            ("mtsk/Domain/Book.swift", "@preconcurrency import UIKit", "M01"),
            ("WidgetShared/Model.swift", "import struct SwiftUI.Color", "M01"),
            ("mtsk/Core/A.swift", "var app: DependencyContainer", "M02"),
            ("mtsk/Presentation/B.swift", "let db = Database.init()", "M03"),
            ("mtsk/Presentation/Reader/Engine/C.swift", "var store: ReaderStore", "M04"),
            ("mtsk/Application/A.swift", "import SwiftUI", "M05"),
            ("mtsk/Presentation/Shared/A.swift", "let c: DependencyContainer", "M06"),
            ("mtsk/Presentation/A.swift", "label.glassEffect()", "M07"),
        ]:
            with self.subTest(path=path, code=code):
                self.assertEqual([item[0][0] for item in findings(path, code)], [expected])

    def test_comments_literals_and_allowed_owners(self):
        source = '// import UIKit\n/*\nimport SwiftUI\n*/\nlet s = "DependencyContainer"\nimport UIKit'
        self.assertEqual([item[1] for item in findings("mtsk/Domain/A.swift", source)], [6])
        self.assertFalse(list(findings("mtsk/App/RootView.swift", "let c: DependencyContainer")))
        self.assertFalse(list(findings("mtsk/Presentation/DesignSystem/AppGlass.swift", ".glassEffect()")))

    def test_relative_links(self):
        text = """[文件](../a%20b.swift#L9) [外链](https://example.org) [标题](#title)
<img src="images/test.png"> [示例](<目录/有 空格.md>)
~~~swift
[example](ignore.md)
~~~
<!-- [hidden](ignore.md) -->
[source]: ../test.swift
"""
        self.assertEqual(list(local_links("docs/test.md", text)), [
            (1, "a b.swift"), (2, "docs/images/test.png"), (2, "docs/目录/有 空格.md"), (7, "test.swift")
        ])
        with self.assertRaises(ValueError):
            list(local_links("test.md", "~~~swift\n"))


class RepositoryChecks(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "tools").mkdir()
        for script in ("check_module_boundaries.py", "check_architecture_docs.py"):
            shutil.copyfile(TOOLS / script, self.root / "tools" / script)
        self.git("init", "-q")

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "core.autocrlf=false", *args],
                                       cwd=self.root).decode().strip()

    def write(self, path, contents):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(contents, encoding="utf-8")

    def run_check(self, script, *args, success=True):
        result = subprocess.run([sys.executable, "-X", "utf8", "-B", "tools/" + script, *args],
                                cwd=self.root, capture_output=True, encoding="utf-8")
        self.assertEqual(result.returncode, 0 if success else 1, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def test_delta_includes_new_files_and_extra_occurrences(self):
        path = "mtsk/Domain/A.swift"
        script = "check_module_boundaries.py"
        self.write(path, "import UIKit\n")
        self.git("add", path)
        baseline = self.git("write-tree")
        # Make a local base commit without using the developer's identity or hooks.
        commit = self.git("-c", "user.name=Fixture", "-c", "user.email=test@example.org",
                          "commit-tree", baseline, "-m", "Fixture")
        self.write(path, "// shifted\nimport UIKit\n")
        self.write("mtsk/Application/B.swift", "import UIKit\n")
        self.assertIn("warning M05", self.run_check(script, "--base", commit))
        self.write(path, "import UIKit\nimport UIKit\n")
        self.write("mtsk/Domain/C.swift", "import SwiftUI\n")
        output = self.run_check(script, "--base", commit, success=False)
        self.assertIn("A.swift:2: error M01", output)
        self.assertIn("C.swift:1: error M01", output)
        self.run_check(script, "--base", "missing-base", success=False)

    def test_docs_require_tracked_files_exact_case_and_entry_points(self):
        for path, links in ENTRY_LINKS.items():
            for target in links:
                if target not in ENTRY_LINKS:
                    self.write(target, "OK\n")
            self.write(path, "\n".join(f"[link]({target})" for target in sorted(links)))
        self.git("add", ".")
        script = "check_architecture_docs.py"
        self.run_check(script)
        self.write("docs/example.md", "[a](../readme.md) [b](../private.txt)")
        self.write("private.txt", "local")
        self.git("add", "docs/example.md")
        (self.root / "CONTRIBUTING.md").unlink()
        self.write("AGENTS.md", "No links")
        output = self.run_check(script, success=False)
        for expected in ("readme.md", "private.txt", "CONTRIBUTING.md", "docs/模块职责与依赖关系.md"):
            self.assertIn(expected, output)

    def test_runner_reports_other_checks_after_failure(self):
        shutil.copyfile(TOOLS / "check_collaboration.py", self.root / "tools/check_collaboration.py")
        self.write("tools/check_theme_boundaries.py", "print('theme check reached')")
        self.write("tools/tests/test_example.py", "import unittest")
        output = self.run_check("check_collaboration.py", "--base", "missing-base", success=False)
        self.assertIn("theme check reached", output)
        self.assertIn("检查失败：模块边界、协作文档", output)
