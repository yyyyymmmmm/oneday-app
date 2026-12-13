#!/usr/bin/env python3
"""Guard the shared styles of chat, settings and library screens."""
import re
from pathlib import Path


APP = Path(__file__).resolve().parents[2] / "Sources" / "OneDayApp"
SCREENS = (
    "ChatView*", "ChatModelPickerView", "AttachmentPanelView", "ReplyCompletedNotifier",
    "SettingsView", "SettingsSupportViews", "ServerDetailView", "CloudComputerViews",
    "FilesView", "DeliverablesView", "FileOpenView", "ContentView",
)

# Leave semantic system styles (.primary, .secondary, .clear) and Dynamic
# Type text roles alone. Look only at literal values in styling APIs.
RULES = {
    "DesignTokens": re.compile(
        r"\b(?:UI)?Color\s*\(\s*(?:red|white|hue|hex|rgb|displayP3)\s*:"
        r"|\.(?:foregroundStyle|foregroundColor|background|fill|stroke|tint|accentColor)"
        r"\s*\(\s*(?:Color)?\.(?:blue|red|green|yellow|orange|purple|pink|teal|indigo|"
        r"cyan|mint|brown|gray|white|black)\b"
    ),
    "Dynamic Type / FrameworkIcon": re.compile(
        r"\.(?:system|systemFont|monospacedSystemFont|boldSystemFont)\s*\(\s*(?:size|ofSize)\s*:\s*\d"
        r"|\.(?:custom|font)\s*\([^()]*?,\s*(?:size|fixedSize)\s*:\s*\d"
    ),
    "OneDayMetrics": re.compile(r"(?:\bcornerRadius\s*:|\.cornerRadius\s*\()\s*\d"),
    "ElevationTokens": re.compile(r"\.shadow\s*\([^;{}]*?\bradius\s*:\s*\d"),
}
NON_CODE = re.compile(r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\\n])*"', re.DOTALL)


def violations(source):
    # Preserve line numbers and separators while ignoring prose and comments.
    code = NON_CODE.sub(lambda m: " " + "\n" * m[0].count("\n"), source)
    for token, pattern in RULES.items():
        for match in pattern.finditer(code):
            yield code.count("\n", 0, match.start()) + 1, token


def main():
    sample = """
        Text(".foregroundStyle(.red)").foregroundStyle(DesignTokens.danger)
        // .cornerRadius(4)
        .font(.system(size: FrameworkIcon.tabGlyphSize))
        .shadow(radius: ElevationTokens.glyphRadius)
    """
    assert not list(violations(sample))
    assert len(list(violations("""
        .tint(.blue).font(.system(size: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: Color(red: 1, green: 0, blue: 0), radius: 3)
    """))) == 5
    screens = set()
    for name in SCREENS:
        matches = list(APP.glob(name + ".swift"))
        if not matches:
            raise SystemExit(f"Missing screen: {name}.swift")
        screens.update(matches)
    failures = []
    for path in sorted(screens):
        for line, token in violations(path.read_text(encoding="utf-8")):
            failures.append(f"{path.relative_to(APP.parent.parent)}:{line}: use {token}")
    if failures:
        raise SystemExit("\n".join(failures))
    print(f"Design tokens checked in {len(screens)} Swift files")


if __name__ == "__main__":
    main()
