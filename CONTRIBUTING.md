# Contributing to Hodie

Thanks for contributing. If you are looking for a first change, check for issues labeled `good first issue` or `help wanted`. For a large change, open an issue to discuss the expected behavior and affected platforms.

## Run the app

Follow [Build from source](README.md#build-from-source) to install dependencies and generate `OneDay.xcworkspace`. Use the **OneDayApp** scheme on an iOS 26 iPhone simulator or a signed device. [Native CI](.github/workflows/ios-native.yml) records the Xcode and [Tuist](https://github.com/tuist/tuist) versions it uses.

- To try the UI with sample data, tap **Try it first (no server needed)**. For automated checks that start in the demo, add `-odDemoMode` to the launch arguments.
- For live conversations, connect to a [Hermes Dashboard](backend/README.md) with a model and [session support](docs/version-compatibility-contract.md). Check the [API map](docs/API-SURFACE.md) for feature dependencies. Record the signing configuration when testing [remote notifications](backend/PUSH.md).

## Project map

| Area | Files |
|---|---|
| Sign-in, chat, Hub, Feed, Ideas, Goals, Library and settings | [OneDayApp](Sources/OneDayApp/) |
| API models, session events, receipts, queueing, text layout and deployment packages | [OneDayCore](Sources/OneDayCore/) |
| Shared components, spacing, typography, color and icon geometry | [OneDayDesign](Sources/OneDayDesign/) |
| Lock Screen and Dynamic Island Live Activities | [OneDayWidgets](Sources/OneDayWidgets/) |
| App and system permission text | [Localizable.xcstrings](App/Resources/Localizable.xcstrings) and [InfoPlist.xcstrings](App/Resources/InfoPlist.xcstrings) |
| Server features and optional push relay | [Hodie plugin](plugin/oneday/README.md) and [relay](relay/README.md) |
| Skills, prompts and templates | [Kit sources](hermes-native-skills-cn/) and [published packages](Distribution/Hodie/) |
| User guides, technical contracts and operations | [Documentation index](docs/README.md) |

## Make a change

- Keep changes focused. Use a short-lived branch, isolate parallel work in separate worktrees and keep one writer per branch. Open pull requests against `main`. Keep the build green and remove merged branches and worktrees.
- Give each piece of state one owner. Show immediate feedback for user actions, distinguish pending operations from confirmed results, and provide a recovery path for failures. Preserve the [chat delivery contract](docs/chat-turn-contract.md).
- Use the stock Hermes API for native operations. Add Hodie-specific server behavior to the plugin. When updating the [pinned image](backend/compose.yaml), check [compatibility](docs/version-compatibility-contract.md) and verify the affected routes.
- Reuse [design tokens](Sources/OneDayDesign/DesignTokens.swift) and [shared components](Sources/OneDayDesign/Components.swift). Add UI text to the [string catalogs](docs/localization-review.md) in English, Simplified Chinese, Traditional Chinese and French. For app icon changes, follow the [brand guide](BRAND.md#品牌标记与-app-图标).
- Keep [Project.swift](Project.swift) and [Tuist dependencies](Tuist/Package.swift) as the project sources. Regenerate after changing targets, dependencies or file membership. The workspace and Xcode project are generated locally.

## Test the affected behavior

Add unit tests for changes to core logic. The **OneDayCore** scheme runs `OneDayCoreTests`. **OneDayApp** also includes the app-hosted `OneDayAppTests` and `OneDayUITests`. In Xcode, select the affected suites in the Test navigator. For a command-line run, use an installed simulator. This example uses the destination from [native CI](.github/workflows/ios-native.yml).

```sh
xcodebuild test \
  -workspace OneDay.xcworkspace \
  -scheme OneDayApp \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:OneDayCoreTests \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-
```

Check the test names and counts in the `.xcresult` bundle. The native workflow builds test targets on pull requests. Full Core, app and UI test runs are scheduled or started manually.

For interface and localization changes, run the relevant checks from the repository root.

```sh
python3 Scripts/ci/check_design_tokens.py
python3 Scripts/ci/check_symbol_motion.py
python3 Scripts/validate_i18n.py --check-code
```

The [repository checks](.github/workflows/ci.yml) also verify the Hermes API index, plugin routes and deployment archive. For plugin changes, see the [plugin test instructions](plugin/oneday/README.md#本地检查).

## Submit a pull request

Describe the problem, the behavior after your change and the tests you ran. For visible changes, include screenshots with sample data. Keep credentials and private conversations out of issues, logs and screenshots. Preserve the [license](LICENSE), [brand usage terms](BRAND.md) and third-party notices.

For releases, update the project version and build number together with the corresponding app and extension Info.plist entries in a separate commit. Follow the [maintenance guide](docs/MAINTENANCE.md) and [device acceptance checklist](docs/lifecycle-acceptance-checklist.md).

## Becoming a maintainer

If you have contributed a few pull requests and would like to help maintain Hodie, tell us in an issue.
