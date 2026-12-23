<p align="center">
  <img src="NovelReader/Assets.xcassets/AppIcon.appiconset/Ria.png" width="88" alt="Zeroria app icon">
</p>
<h1 align="center">Zeroria · iOS</h1>
<p align="center">Read TXT and EPUB on your iPhone. Pick up where you left off on another device.</p>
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

## Sync and backups

1. Export a separate backup on each device before the first sync (我的 → 导出 JSON 备份).
2. Open 我的 → WebDAV 同步. Enter your HTTPS WebDAV address, username and app password. Use the same account and directory on each device.
3. Test the connection, save the account and choose 立即双向同步. Check your library and progress before enabling automatic foreground sync.

For compatibility with the [Android](https://github.com/wjnocal/Zeroria-Android) and HarmonyOS clients, the remote manifest is still `NovelReaderSync/manifest.json`. The Xcode project and internal folders also retain the name `NovelReader`. No manual migration is needed.

> [!IMPORTANT]
> Two-way sync propagates deletions. Restoring a JSON backup replaces the local library rather than merging it. Backups omit WebDAV credentials but contain books and reading history. Keep them private.

## Build and run

Use Xcode 26 or newer and an iPhone running iOS 17 or newer. No external package manager is required.

1. Open [NovelReader.xcodeproj](NovelReader.xcodeproj) and select the `NovelReader` scheme.
2. For a simulator, choose an installed iPhone simulator and press ⌘R. No development team is required.
3. For a device, enable automatic signing, choose your team and use an identifier you can sign. A different identifier creates a separate installation without the old library. If you change it, update the background task IDs in [Info.plist](NovelReader/Info.plist) and [OnlineDownloadManager.swift](NovelReader/Store/OnlineDownloadManager.swift) together.

The source tree contains no personal signing certificates or provisioning profiles. An unsigned IPA needs signing before installation on a standard iPhone. Building directly with Xcode is recommended.

## Tests

Press ⌘U in Xcode or run the following from the repository root. Substitute an installed simulator name if needed.

```sh
xcodebuild -project NovelReader.xcodeproj -scheme NovelReader \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -parallel-testing-enabled NO -only-testing:ReaderTests test
```

[Tests](ReaderTests) cover import, pagination, chapter transitions, download resumption, backups and sync. WebDAV tests use mock responses. [UI tests](ReaderUITests) exercise reading and charts. Set `READER_LIVE_TEST=1` in the test environment to opt into tests that contact public sites.

## Data and artwork

The WebDAV password is stored in the device Keychain. Search, rankings, online cover matching and downloads contact third-party sites. Some sources use HTTP. Sync sends books and reading data to the server you configure.

Zeroria is a personal learning project, not an official Qidian or Fanqie client. Redact account details, server addresses and personal reading history from issue reports.

The app icon, landscape background and default book covers were generated with OpenAI’s image generation tool. See the [artwork list](Docs/Artwork.md).
