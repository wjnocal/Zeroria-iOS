<p align="center">
  <img src="NovelReader/Assets.xcassets/AppIcon.appiconset/Ria.png" width="88" alt="Zeroria app icon">
</p>
<h1 align="center">Zeroria · Apple</h1>
<p align="center">Read novels and comics on iPhone, iPad and Mac. Pick a separate reading list for each device.</p>
<p align="center"><a href="README.md">简体中文</a> · <a href="#build-and-run">Build and run</a> · <a href="#sync-and-backups">Sync and backups</a></p>

Zeroria is a native Swift and SwiftUI reader with a Chinese interface. Import a book and read offline without creating an account. When you want to find your next book, browse public charts on Qidian and Fanqie and send a title to search.

<p align="center">
  <img src="Docs/Preview/shelf.png" width="30%" alt="Bookshelf with three sample texts">
  <img src="Docs/Preview/reading.png" width="30%" alt="Reading Su Shi on a light paper background">
  <img src="Docs/Preview/typesetting.png" width="30%" alt="Page transitions and typography controls">
</p>

## First steps

- **Bookshelf (书架).** Tap ＋ to import TXT, EPUB, CBZ or ZIP image books, or open the built-in *Red Cliff Rhapsody* (赤壁赋) to try the reader.
- **Reading.** Tap the middle of the page and choose 排版. Switch between sliding pages, page curl and continuous scrolling across chapters. Adjust type size, spacing and margins.
- **Comics and chapter detection.** Swipe or pinch to read image-based EPUBs and CBZ / ZIP books. For local TXT files, open book details to change the chapter heading pattern and preview the chapter count.
- **Profile and updates.** Crop your avatar in 我的. The app checks GitHub Releases daily by default. You can turn this off or check manually in 我的.
- **Notes and exports.** Select text to highlight it, add a note or leave a comment. Long-press a cover and choose 书籍详情与导出 to export a book as TXT or EPUB, or notes and comments as Markdown.
- **Reading history (足迹).** Review daily, weekly and monthly reading time. Set a daily goal in 我的.

## Charts and search

In 广场, switch between male and female channels. Qidian offers new books, monthly votes and a directory of additional rankings. Fanqie offers featured books and reading and new-release charts by genre. The app displays the first public page; use the original chart link for more.

**Fanqie downloads.** Tap 番茄下载 to preview available chapters, locked or preview-only chapters, and skipped front matter. You can also compare sources by title or enter a Fanqie link or book ID in 发现. Public chapters are available by default. Sign in on the official site through 我的 to request chapters authorized for your account. Switching back to public access stops using your web session for downloads. Sign out on the site to end the session.

Downloads support pause and resume. You can start reading after the first chapter is ready. Background execution depends on iOS scheduling. If a task stops, reopen the app and check its progress. Third-party sites may change or become unavailable. Only access, download and export content you are entitled to use.

## Comics and source updates

Use the selector on the bookshelf to switch between novels and comics. Import CBZ, ZIP, image folders or image-based EPUBs. In 发现 → 搜漫画, you can preview a chapter before adding it to your library. MangaDex supports online reading. Pixiv provides public, all-ages works. Connect your own Komga or Kavita library using HTTPS. Each source controls its available offline, export and sync options.

- Manage novel updates and connectivity checks from 我的 → 书源更新与检测. Temporary unavailability requires three independent connection failures.
- Open the comic shelf and choose ⋯ → 漫画源管理 → 漫画源更新与导入. You can use the official catalog, import or paste rules, or subscribe over HTTPS. Automatic checks are off by default. Review domains and permissions before importing. Networks that resolve public sites to virtual addresses may cause requests to be blocked.
- Reading gestures are introduced on first use. Returning users see new features only. Replay the tour with sample content from ⋯ → 阅读指南.
- The Apple targets use the native Fanqie integration. The Tomato engine is unavailable in this build.

## Sync and backups

1. Export a separate backup from 我的 on each device and keep a separate copy of important original files.
2. In 我的 → WebDAV 同步, enter the same HTTPS address, username and app password on each device. Choose 验证并保存账号 to validate and save the account.
3. Open ⋯ → 云端书架 on either shelf to preview the cloud library. Choose 启用按书同步 to start with an empty selection. Existing books stay on the device.
4. Upload or download once, or keep selected books in sync. Pick content, progress, bookmarks and annotations per book. Assign books to devices from 设备. For an independent copy, use 仅下载. Every device on the account can still read cloud records.

Legacy sync uses `NovelReaderSync/manifest.json`. The v2 cloud library writes into a separate directory. It leaves the legacy files in place. Open 管理 to preview migration. Changes made later in legacy clients do not automatically appear in v2.

> [!IMPORTANT]
> Check the deletion scope before confirming. Restoring a JSON backup replaces the local shelf and progress and retains the device's WebDAV connection. Backups contain local books, saved originals, reading history, bookmarks, notes and typography. They exclude online comic favorites, site logins, WebDAV credentials, download jobs and offline image caches. Keep backups private.

## Build and run

Deployment targets are iOS or iPadOS 17 and macOS 14 via Mac Catalyst. Use Xcode 26 or newer. All dependencies are system frameworks.

1. Open [NovelReader.xcodeproj](NovelReader.xcodeproj) and select the `NovelReader` scheme.
2. Choose an iPhone simulator, iPad simulator or My Mac (Mac Catalyst) and press ⌘R. The Mac sidebar and 阅读 menu provide direct access to import, search, cloud and downloads. Use ⌘1 through ⌘5 to switch sections, ⌘F to find a title on your shelf, ⌘6 to search for novels online and ⌘7 to search for comics. On Mac and iPads with multiwindow support, windows share the same library and keep their own section, shelf and category selections.
3. For signing, choose your team and an identifier you can sign. Background task IDs follow the bundle identifier. Use `PARITY_SUFFIX=.appleparity` to build an isolated preview with separate local data and credentials. For upgrade tests, use the same bundle ID and signing identity before and after the upgrade.

The source tree contains no personal signing certificates or provisioning profiles. An unsigned IPA needs signing before installation on a standard iPhone. Building directly with Xcode is recommended.

## Tests

Press ⌘U in Xcode or run the following from the repository root. Substitute an installed simulator name if needed.

```sh
xcodebuild -project NovelReader.xcodeproj -scheme NovelReader \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -parallel-testing-enabled NO PARITY_SUFFIX=.appleparity -only-testing:ReaderTests test
```

[Tests](ReaderTests) cover import, pagination, chapter transitions, download resumption, backups and sync. WebDAV tests use mock responses. [UI tests](ReaderUITests) exercise reading and charts. Set `READER_LIVE_TEST=1` in the test environment to opt into tests that contact public sites.

See the [Apple verification guide](Docs/AppleParity.md) for platform coverage, isolated builds, rule signature checks and Android sync round trips.

## Data and artwork

WebDAV credentials use the device Keychain. Mac builds without the required entitlement can seal credentials locally on devices with a Secure Enclave. Search, rankings, online cover matching and downloads contact third-party sites. Some sources use HTTP. Sync sends books and reading data to the server you configure.

Zeroria is a personal learning project, not an official Qidian or Fanqie client. Redact account details, server addresses and personal reading history from issue reports.

The app icon, landscape background and default book covers were generated with OpenAI’s image generation tool. See the [artwork list](Docs/Artwork.md).
