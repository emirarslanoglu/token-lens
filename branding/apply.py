"""Apply the Token Lens identity to the pinned, patched source checkout."""
import json
import re
import shutil
from pathlib import Path

here = Path(__file__).resolve().parent
root = here.parent / "upstream"
project = root / "UsageNow.xcodeproj"
assets = root / "Shared/Resources/Assets.xcassets"
repo = "https://github.com/emirarslanoglu/token-lens"
identifier = "io.github.emirarslanoglu.TokenLens"


def edit(file, replacements):
    text = file.read_text()
    for old, new in replacements.items():
        if old not in text:
            raise ValueError(f"{file.name} missing {old}")
        text = text.replace(old, new)
    file.write_text(text)


# Keep the Swift module and target names for existing imports and build scripts.
pbx = project / "project.pbxproj"
edit(pbx, {
    'path = UsageNow.app;': 'path = "Token Lens.app";',
    'UsageNow.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/UsageNow': 'Token Lens.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Token Lens',
    'CFBundleDisplayName = "UsageNow$(USAGENOW_BUILD_SUFFIX)";': 'CFBundleDisplayName = "Token Lens";',
    'CFBundleDisplayName = UsageNow;': 'CFBundleDisplayName = "Token Lens";',
    'PRODUCT_BUNDLE_IDENTIFIER = com.usagenow.UsageNow;': 'PRODUCT_BUNDLE_IDENTIFIER = "$(LENS_APP_ID)";',
    'PRODUCT_BUNDLE_IDENTIFIER = com.usagenow.UsageNow.Widget;': 'PRODUCT_BUNDLE_IDENTIFIER = "$(LENS_APP_ID).Widget";',
    'com.usagenow.UsageNow$(USAGENOW_BUILD_SUFFIX)': '$(LENS_APP_ID)$(USAGENOW_BUILD_SUFFIX)',
    'com.usagenow.UsageNowTests': identifier + 'Tests',
    'group.com.usagenow.UsageNow': 'group.' + identifier,
    'Helpers/usagenow': 'Helpers/tokenlens',
    'CURRENT_PROJECT_VERSION = 26;': 'CURRENT_PROJECT_VERSION = 29;',
})
text = pbx.read_text()
name = 'PRODUCT_NAME = "$(TARGET_NAME)";'
assert text.count(name) == 6
text = text.replace(name, 'PRODUCT_NAME = "Token Lens";\n\t\t\t\tPRODUCT_MODULE_NAME = UsageNow;\n\t\t\t\tSWIFT_OBJC_BRIDGING_HEADER = "Config/LensArchive.h";', 2)
pbx.write_text(text)
edit(root / 'Config/Base.xcconfig', {'#include?': 'LENS_APP_ID = ' + identifier + '\n#include?'})
edit(root / 'Config/Local.xcconfig.example', {'group.com.usagenow.UsageNow': 'group.' + identifier})
edit(root / 'Config/UsageNowWidget-Info.plist', {'UsageNow$(USAGENOW_BUILD_SUFFIX)': 'Token Lens'})
edit(project / 'xcshareddata/xcschemes/UsageNow.xcscheme', {'UsageNow.app': 'Token Lens.app'})
edit(root / 'scripts/build-cli.sh', {'Helpers/usagenow': 'Helpers/tokenlens'})

# Preserve the original license, technical keys and widget kind.
def display(text):
    return re.sub(r'(?<![.\w])UsageNow(?![\w/])', 'Token Lens', text)

for folder in ['Shared', 'UsageNow', 'UsageNowWidget', 'CLI']:
    for path in (root / folder).rglob('*.swift'):
        if path.name in ('LicensesView.swift', 'BrandLogo.swift'):
            continue
        text = path.read_text()
        text = text.replace('https://x.com/UsageNow', repo + '/issues')
        text = text.replace('https://github.com/usagenow/usagenow/blob/main/CHANGELOG.md', repo + '/commits/main')
        text = text.replace('https://github.com/usagenow/usagenow/issues/new', repo + '/issues/new')
        text = text.replace('https://usagenow.com', repo)
        text = text.replace('"usagenow.com"', '"GitHub"').replace('"@UsageNow"', '"Issues"')
        text = text.replace('UsageNowSymbolShape', 'LensMark').replace('UsageNow/', 'TokenLens/')
        if path.name in ('main.swift', 'CLISettingsView.swift', 'CodexAppServerClient.swift'):
            text = text.replace('usagenow', 'tokenlens')
        if path.name == 'ReportProblemView.swift':
            text = text.split('    private var emailURL:')[0].rstrip() + '\n}\n'
            text = re.sub(r'^.*(static let supportEmail|Button\("Email…).*$\n', '', text, flags=re.M)
        if path.name == 'WidgetUpgradeRecovery.swift':
            text = text.replace('static let supportedAppIDs = [', f'static let supportedAppIDs = ["{identifier}", "{identifier}.Debug", ')
        if path.name == 'PopoverChrome.swift':
            text = text.replace('Image(systemName: "chart.bar.xaxis")', 'LensMark().frame(width: 19, height: 19)').replace('.indigo.gradient', '.teal.gradient')
        if path.name == 'WidgetRoute.swift':
            text = text.replace('"usagenow', '"tokenlens')
        text = display(text)
        # These credit or pay the people behind the base app, so they name it.
        text = text.replace('contributed to Token Lens.', 'contributed to UsageNow.')
        text = text.replace('Text("Donate via PayPal")', 'Text(verbatim: "UsageNow · PayPal")')
        path.write_text(text)

catalog = root / 'Shared/Resources/Localizable.xcstrings'
# Replace names in every locale, including languages without word spaces.
data = json.loads(catalog.read_text())
strings = {}
for key, value in data["strings"].items():
    if "MIT License" not in key and "contributed to UsageNow" not in key:
        def rename(text):
            return text.replace("UsageNow", "Token Lens").replace("usagenow", "tokenlens")
        key = rename(key)
        value = json.loads(rename(json.dumps(value, ensure_ascii=False)))
    strings[key] = value
data["strings"] = strings
catalog.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
# This list names catalog keys, so it needs the same replacement.
edit(root / 'scripts/translations-1.1.json', {'UsageNow': 'Token Lens'})
edit(root / 'UsageNowTests/DiagnosticReportTests.swift', {'UsageNow 0.6.0': 'Token Lens 0.6.0'})
edit(root / 'UsageNowTests/ConnectedProviderTests.swift', {'UsageNow/': 'TokenLens/', 'AsUsageNow': 'AsTokenLens'})
edit(root / 'Config/UsageNow-Info.plist', {'<string>usagenow$': '<string>tokenlens$', 'https://usagenow.com/appcast.xml': '', '$(USAGENOW_SPARKLE_PUBLIC_KEY)': ''})
edit(root / 'UsageNowTests/WidgetUpgradeRecoveryTests.swift', {'UsageNow.app': 'Token Lens.app'})
for asset in ['UsageNowLogo', 'UsageNowSymbol']:
    shutil.rmtree(assets / (asset + '.imageset'))
shutil.copyfile(here / 'BrandLogo.swift', root / 'Shared/Components/BrandLogo.swift')
shutil.copyfile(here / 'MenuBarIcon.svg', assets / 'MenuBarIcon.imageset/MenuBarIcon.svg')

# The final two product settings are the widget Debug and Release builds.
text = pbx.read_text()
prefix, debug, release = text.rsplit(name, 2)
assert 'UsageNowWidget-Info.plist' in debug
pbx.write_text('PRODUCT_NAME = TokenLensWidget;'.join([prefix, debug, release]))
edit(pbx, {'UsageNowWidget.appex': 'TokenLensWidget.appex'})
for path in ['UsageNow/Services/WidgetUpgradeRecovery.swift', 'UsageNowTests/WidgetUpgradeRecoveryTests.swift']:
    edit(root / path, {'UsageNowWidget': 'TokenLensWidget'})
