# Meridian

[简体中文](README.md) · [Builds](https://github.com/buhuigit/bbio/actions) · [MIT](LICENSE)

Meridian is a native macOS text editor for working with several drafts at once. Start typing without choosing a file name. Search every open tab with **⇧⌘F**, including text you just typed. When you open an existing file, autosave updates a local draft. Press **⌘S** to write your changes back to the file.

## Try it locally

This is a development alpha targeting macOS 14 or later. The downloadable development build is unsigned and unnotarized. Use disposable files while evaluating it.

1. Clone the repository and open `Meridian.xcodeproj` in a full installation of Xcode with Swift 6 support. Allow Xcode to resolve the pinned dependencies.
2. Select the **Meridian** scheme and **My Mac**. For an isolated session, set the scheme’s Run environment variable `MERIDIAN_WORKSPACE` to an absolute path in a dedicated empty directory.
3. Press **⌘R**. Type a distinctive phrase, open another draft with **⌘N**, then press **⇧⌘F** to find the first draft. Quit and reopen with the same workspace to check session recovery.

## Editing and recovery

- **⌘F** searches the current draft. Replace All can be undone in one step. Each tab has its own undo history, which ends when you close the tab.
- Preview Markdown, inspect a JSON tree, view CSV as a table, or navigate a SQL outline. JSON formatting can be undone in one step.
- **⌘W** closes a tab and keeps its draft. Open settings with **⌘,** to recover closed drafts. If another app changes a file on disk, Meridian warns you before overwriting it.

The default workspace lives in `~/Library/Application Support/Meridian`. Imported text can remain in the local database and backups even if you never save the file. Deleting a draft does not guarantee secure erasure. See the [data and privacy notes](docs/DATA_AND_PRIVACY.md) in Chinese.

A paragraph can contain up to 4,096 UTF-16 code units. The limits are 20 MiB of UTF-16 text per document and 100 MiB across open documents. Edits exceeding these limits are rejected.

## Build and test

Run these commands from the repository root on macOS.

```sh
bash scripts/test.sh core
bash scripts/test.sh native-s4
bash scripts/build.sh
```

The build script packages a universal development app in `.build/artifacts/`. The [test matrix](README.md#构建和测试) lists additional checks. Minimum-OS and hardware testing remains incomplete.

When [reporting a bug](https://github.com/buhuigit/bbio/issues), include your macOS version, steps to reproduce, and expected and actual behavior. Use synthetic examples and remove private text and paths from diagnostics.

Meridian is available under the [MIT License](LICENSE). [Third-party components](docs/licenses/README.md) retain their respective licenses.
