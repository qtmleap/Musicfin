#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
# 並行実行で生成物が衝突しないよう、実行ごとに専用の一時ディレクトリを使う。
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/musicfin-unit-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Features/Library/AlbumCatalog.swift \
  Tests/AlbumCatalogTests.swift -o "$test_dir/album-catalog-tests"
"$test_dir/album-catalog-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Tests/MediaPageCollectionTests.swift -o "$test_dir/media-page-tests"
"$test_dir/media-page-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Home/RadioMixCatalog.swift \
  Tests/RadioMixCatalogTests.swift -o "$test_dir/radio-mix-tests"
"$test_dir/radio-mix-tests"

cp Tests/PlaybackQueueOrderTests.swift "$test_dir/main.swift"
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  Musicfin/Player/PlaybackQueueOrder.swift \
  "$test_dir/main.swift" -o "$test_dir/playback-queue-order-tests"
"$test_dir/playback-queue-order-tests"

# キャッシュの永続化と要求制御は UIKit から切り離し、アプリと同じ既定の隔離でも検証する。
xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Musicfin/DesignSystem/ArtworkImageDecoder.swift \
  Tests/ArtworkImageDecoderTests.swift \
  Tests/ArtworkRequestLifecycleTests.swift \
  Tests/ArtworkDataStoreTests.swift -o "$test_dir/artwork-data-store-tests"
"$test_dir/artwork-data-store-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Features/NowPlaying/LyricsPreludeMotion.swift \
  Tests/LyricsPreludeMotionTests.swift -o "$test_dir/lyrics-prelude-motion-tests"
"$test_dir/lyrics-prelude-motion-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Features/NowPlaying/LyricsRollMotion.swift \
  Tests/LyricsRollMotionTests.swift -o "$test_dir/lyrics-roll-motion-tests"
"$test_dir/lyrics-roll-motion-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Features/NowPlaying/LyricsControlsScroll.swift \
  Tests/LyricsControlsScrollTests.swift -o "$test_dir/lyrics-controls-scroll-tests"
"$test_dir/lyrics-controls-scroll-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Features/NowPlaying/LyricsFollowPolicy.swift \
  Tests/LyricsFollowPolicyTests.swift -o "$test_dir/lyrics-follow-policy-tests"
"$test_dir/lyrics-follow-policy-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Tests/JellyfinCodingTests.swift -o "$test_dir/jellyfin-coding-tests"
"$test_dir/jellyfin-coding-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Tests/JellyfinClientTests.swift -o "$test_dir/jellyfin-client-tests"
"$test_dir/jellyfin-client-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift \
  Tests/JellyfinStreamURLTests.swift -o "$test_dir/jellyfin-stream-url-tests"
"$test_dir/jellyfin-stream-url-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Tests/JellyfinPaginationAndPolicyTests.swift -o "$test_dir/jellyfin-pagination-policy-tests"
"$test_dir/jellyfin-pagination-policy-tests"

# AuthStore は JellyfinSDK を読み込むので、それを使うテストには依存を先に組み立てて渡す。
deps=$(./scripts/build-unit-test-deps.sh "$test_dir/deps-macos")
xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  -I "$deps" -L "$deps" -lUnitTestDeps -Xlinker -rpath -Xlinker "$deps" \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Auth/Keychain.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Auth/AuthStore.swift \
  Tests/AuthStoreTestSupport.swift \
  Tests/AuthStoreTests.swift -o "$test_dir/auth-store-tests"
"$test_dir/auth-store-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Tests/PlaybackSettingsTests.swift -o "$test_dir/playback-settings-tests"
"$test_dir/playback-settings-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Tests/LibraryStoreTests.swift -o "$test_dir/library-store-tests"
"$test_dir/library-store-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Musicfin/Features/Library/LibraryStore+Jellyfin.swift \
  Tests/LibraryRefreshTests.swift -o "$test_dir/library-refresh-tests"
"$test_dir/library-refresh-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Playlists.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Musicfin/Features/Library/LibraryStore+Playlists.swift \
  Musicfin/Features/Library/LibraryStore+Jellyfin.swift \
  Tests/PlaylistCRUDTests.swift -o "$test_dir/playlist-crud-tests"
"$test_dir/playlist-crud-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Playlists.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Musicfin/Features/Library/LibraryStore+Playlists.swift \
  Musicfin/Features/Library/LibraryStore+Jellyfin.swift \
  Tests/PlaylistIntegrityTests.swift -o "$test_dir/playlist-integrity-tests"
"$test_dir/playlist-integrity-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Playlists.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Musicfin/Features/Library/LibraryStore+Playlists.swift \
  Musicfin/Features/Library/LibraryStore+Jellyfin.swift \
  Tests/PlaylistReconciliationTests.swift -o "$test_dir/playlist-reconciliation-tests"
"$test_dir/playlist-reconciliation-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Tests/FavoritesSyncTests.swift -o "$test_dir/favorites-sync-tests"
"$test_dir/favorites-sync-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Features/Search/SearchModel.swift \
  Tests/SearchModelTests.swift \
  Tests/SearchPagingTests.swift -o "$test_dir/search-model-tests"
"$test_dir/search-model-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/AlbumCatalog.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Musicfin/Features/Library/LibraryStore+Jellyfin.swift \
  Tests/HomeAndPagingIntegrationTests.swift -o "$test_dir/home-and-paging-tests"
"$test_dir/home-and-paging-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Musicfin/DesignSystem/ArtworkViewState.swift \
  Tests/ArtworkViewStateTests.swift -o "$test_dir/artwork-view-state-tests"
"$test_dir/artwork-view-state-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Settings/StorefrontCountry.swift \
  Tests/StorefrontCountryTests.swift -o "$test_dir/storefront-country-tests"
"$test_dir/storefront-country-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Tests/LocalizationParityTests.swift -o "$test_dir/localization-parity-tests"
"$test_dir/localization-parity-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Player/PlaybackQueueOrder.swift \
  Musicfin/Player/PlaybackAbstractions.swift \
  Musicfin/Player/PlaybackQueuePersistence.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Player/PlaybackEngine.swift \
  Musicfin/Player/PlaybackEngine+Activation.swift \
  Musicfin/Player/PlaybackEngine+Persistence.swift \
  Musicfin/Player/PlaybackEngine+Queue.swift \
  Musicfin/Player/PlaybackEngine+QueueEditing.swift \
  Musicfin/Player/PlaybackEngine+Transitions.swift \
  Musicfin/Player/PlaybackEngine+Recovery.swift \
  Tests/PlaybackEngineTestRig.swift \
  Tests/PlaybackEngineFakes.swift \
  Tests/PlaybackEngineRecordingFakes.swift \
  Tests/PlaybackQueueBoundaryTests.swift -o "$test_dir/playback-queue-boundary-tests"
"$test_dir/playback-queue-boundary-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Player/PlaybackQueueOrder.swift \
  Musicfin/Player/PlaybackAbstractions.swift \
  Musicfin/Player/PlaybackQueuePersistence.swift \
  Musicfin/Player/LocalFirstStreamResolver.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Player/PlaybackEngine.swift \
  Musicfin/Player/PlaybackEngine+Activation.swift \
  Musicfin/Player/PlaybackEngine+Persistence.swift \
  Musicfin/Player/PlaybackEngine+Queue.swift \
  Musicfin/Player/PlaybackEngine+QueueEditing.swift \
  Musicfin/Player/PlaybackEngine+Transitions.swift \
  Musicfin/Player/PlaybackEngine+Recovery.swift \
  Tests/PlaybackEngineTestRig.swift \
  Tests/PlaybackEngineFakes.swift \
  Tests/PlaybackEngineRecordingFakes.swift \
  Tests/PlaybackLocalFileDeletionTests.swift \
  Tests/PlaybackLocalFailureTests.swift \
  Tests/PlaybackLocalFirstAndPersistenceTests.swift -o "$test_dir/playback-persistence-tests"
"$test_dir/playback-persistence-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/DesignSystem/Formatting.swift \
  Musicfin/DesignSystem/ArtworkPalette.swift \
  Musicfin/Features/Library/LibrarySort.swift \
  Musicfin/Features/Library/ArtistReleaseClassifier.swift \
  Musicfin/Features/NowPlaying/PlayerLayout.swift \
  Tests/DesignSystemAndModelTests.swift -o "$test_dir/design-system-and-model-tests"
"$test_dir/design-system-and-model-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Features/Library/LibrarySort.swift \
  Tests/LibraryIndexSearchTests.swift -o "$test_dir/library-index-search-tests"
"$test_dir/library-index-search-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Features/NowPlaying/LyricsBoundary.swift \
  Tests/LyricsBoundaryTests.swift -o "$test_dir/lyrics-boundary-tests"
"$test_dir/lyrics-boundary-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Tests/PlaybackReporterTests.swift -o "$test_dir/playback-reporter-tests"
"$test_dir/playback-reporter-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Tests/TimeIntervalTicksTests.swift -o "$test_dir/time-interval-ticks-tests"
"$test_dir/time-interval-ticks-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Player/PlaybackQueueOrder.swift \
  Musicfin/Player/PlaybackAbstractions.swift \
  Musicfin/Player/PlaybackQueuePersistence.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Player/PlaybackEngine.swift \
  Musicfin/Player/PlaybackEngine+Activation.swift \
  Musicfin/Player/PlaybackEngine+Persistence.swift \
  Musicfin/Player/PlaybackEngine+Queue.swift \
  Musicfin/Player/PlaybackEngine+QueueEditing.swift \
  Musicfin/Player/PlaybackEngine+Transitions.swift \
  Musicfin/Player/PlaybackEngine+Recovery.swift \
  Tests/PlaybackEngineTests.swift \
  Tests/PlaybackEngineTestRig.swift \
  Tests/PlaybackEngineFakes.swift \
  Tests/PlaybackEngineRecordingFakes.swift \
  Tests/PlaybackEngineTransitionTests.swift \
  Tests/PlaybackEngineQueueAndReportingTests.swift \
  Tests/PlaybackEngineQueueEditingTests.swift \
  Tests/PlaybackEngineActivationTests.swift \
  Tests/PlaybackEngineRecoveryTests.swift \
  Tests/PlaybackEngineDependencyTests.swift \
  Tests/PlaybackEngineNowPlayingTests.swift \
  -o "$test_dir/playback-engine-tests"
"$test_dir/playback-engine-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/ObserverBox.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Player/PlaybackAbstractions.swift \
  Musicfin/Player/PlaybackFailureMessage.swift \
  Musicfin/Player/AVQueuePlayerDriver.swift \
  Tests/AVQueuePlayerDriverTests.swift -o "$test_dir/av-queue-player-driver-tests"
"$test_dir/av-queue-player-driver-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/DownloadModels.swift \
  Musicfin/Core/Downloads/DownloadBackgroundTransfer.swift \
  Musicfin/Core/Downloads/DownloadFileTransfer.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Tests/DownloadURLAndSettingsTests.swift -o "$test_dir/download-url-and-settings-tests"
"$test_dir/download-url-and-settings-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/DownloadModels.swift \
  Musicfin/Core/Downloads/DownloadBackgroundTransfer.swift \
  Musicfin/Core/Downloads/DownloadAudioValidation.swift \
  Musicfin/Core/Downloads/DownloadFileTransfer.swift \
  Musicfin/Core/Downloads/DownloadDiskStorage.swift \
  Musicfin/Core/Downloads/DownloadDiskStorage+Accounting.swift \
  Tests/DownloadFileTransferTests.swift -o "$test_dir/download-file-transfer-tests"
"$test_dir/download-file-transfer-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/DownloadModels.swift \
  Musicfin/Core/Downloads/DownloadBackgroundTransfer.swift \
  Musicfin/Core/Downloads/DownloadFileTransfer.swift \
  Musicfin/Core/Downloads/DownloadDiskStorage.swift \
  Musicfin/Core/Downloads/DownloadDiskStorage+Accounting.swift \
  Tests/DownloadDiskStorageTests.swift -o "$test_dir/download-disk-storage-tests"
"$test_dir/download-disk-storage-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/DownloadModels.swift \
  Musicfin/Core/Downloads/DownloadBackgroundTransfer.swift \
  Musicfin/Core/Downloads/DownloadAudioValidation.swift \
  Musicfin/Core/Downloads/DownloadFileTransfer.swift \
  Musicfin/Core/Downloads/DownloadDiskStorage.swift \
  Musicfin/Core/Downloads/DownloadDiskStorage+Accounting.swift \
  Tests/DownloadBackgroundAndAudioTests.swift -o "$test_dir/download-background-audio-tests"
"$test_dir/download-background-audio-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/*.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Tests/DownloadStoreTestRig.swift \
  Tests/DownloadStoreTests.swift -o "$test_dir/download-store-tests"
"$test_dir/download-store-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/*.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Musicfin/DesignSystem/DownloadStatusButton.swift \
  Tests/DownloadStoreTestRig.swift \
  Tests/ContainerDownloadTargetTests.swift -o "$test_dir/container-download-target-tests"
"$test_dir/container-download-target-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/*.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Tests/DownloadStoreTestRig.swift \
  Tests/DownloadDurabilityTests.swift -o "$test_dir/download-durability-tests"
"$test_dir/download-durability-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/*.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Tests/DownloadStoreTestRig.swift \
  Tests/DownloadWakeupDurabilityTests.swift -o "$test_dir/download-wakeup-durability-tests"
"$test_dir/download-wakeup-durability-tests"

xcrun swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Player/PlaybackReporter.swift \
  Musicfin/Core/Downloads/*.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Tests/StorageUsageManagerTests.swift -o "$test_dir/storage-usage-manager-tests"
"$test_dir/storage-usage-manager-tests"

# AVAudioSession・MediaPlayer は macOS にないため、Simulator を起動せずに動かせる Mac Catalyst 向けに組み立てる。
sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  -target "$(uname -m)-apple-ios18.0-macabi" \
  Musicfin/Core/ObserverBox.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Player/PlaybackAbstractions.swift \
  Musicfin/Player/AudioSessionManager.swift \
  Tests/AudioSessionManagerTests.swift -o "$test_dir/audio-session-manager-tests"
"$test_dir/audio-session-manager-tests"

xcrun --sdk macosx swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  -target "$(uname -m)-apple-ios18.0-macabi" \
  -F "$sdk/System/iOSSupport/System/Library/Frameworks" \
  -Xlinker -rpath -Xlinker /System/iOSSupport/System/Library/Frameworks \
  Musicfin/Core/ObserverBox.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Player/NowPlayingCenter.swift \
  Tests/RemoteCommandTests.swift \
  Tests/NowPlayingCenterTests.swift -o "$test_dir/now-playing-center-tests"
"$test_dir/now-playing-center-tests"

xcrun --sdk macosx swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  -target "$(uname -m)-apple-ios18.0-macabi" \
  -F "$sdk/System/iOSSupport/System/Library/Frameworks" \
  -Xlinker -rpath -Xlinker /System/iOSSupport/System/Library/Frameworks \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Musicfin/DesignSystem/ArtworkImageDecoder.swift \
  Musicfin/DesignSystem/ArtworkLoader.swift \
  Tests/ArtworkLoaderTests.swift -o "$test_dir/artwork-loader-tests"
"$test_dir/artwork-loader-tests"

catalyst_deps=$(./scripts/build-unit-test-deps.sh "$test_dir/deps-catalyst" \
  --triple "$(uname -m)-apple-ios18.0-macabi" --sdk "$sdk")
xcrun --sdk macosx swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  -target "$(uname -m)-apple-ios18.0-macabi" \
  -F "$sdk/System/iOSSupport/System/Library/Frameworks" \
  -I "$catalyst_deps" -L "$catalyst_deps" -lUnitTestDeps -Xlinker -rpath -Xlinker "$catalyst_deps" \
  -Xlinker -rpath -Xlinker /System/iOSSupport/System/Library/Frameworks \
  Musicfin/Core/ObserverBox.swift \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Auth/Keychain.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift \
  Musicfin/Core/Auth/AuthStore.swift \
  Musicfin/Features/Library/LibraryFeed.swift \
  Musicfin/Features/Library/MediaPageCollection.swift \
  Musicfin/Features/Library/LibraryDataSource.swift \
  Musicfin/Features/Library/LibraryRequestLedger.swift \
  Musicfin/Features/Library/LibraryStore.swift \
  Musicfin/Features/Library/LibraryStore+Lists.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Musicfin/DesignSystem/ArtworkPrefetch.swift \
  Musicfin/Features/Library/LibraryStore+Jellyfin.swift \
  Musicfin/Features/Library/LibraryStore+Playlists.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Downloads.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Playlists.swift \
  Musicfin/Core/Downloads/*.swift \
  Musicfin/Player/*.swift \
  Musicfin/AppSessionCoordinator.swift \
  Tests/AuthStoreTestSupport.swift \
  Tests/SessionCoordinatorStubs.swift \
  Tests/SessionCoordinatorRig.swift \
  Tests/SessionCoordinatorMediaTests.swift \
  Tests/SessionCoordinatorTests.swift -o "$test_dir/session-coordinator-tests"
"$test_dir/session-coordinator-tests"

xcrun --sdk macosx swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  -target "$(uname -m)-apple-ios18.0-macabi" \
  -F "$sdk/System/iOSSupport/System/Library/Frameworks" \
  -Xlinker -rpath -Xlinker /System/iOSSupport/System/Library/Frameworks \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/DesignSystem/Formatting.swift \
  Musicfin/DesignSystem/BrowseComponents.swift \
  Musicfin/DesignSystem/SearchFieldEchoTracker.swift \
  Musicfin/DesignSystem/ArtworkImageDecoder.swift \
  Musicfin/Features/NowPlaying/PlayerGestureMath.swift \
  Tests/InteractionAndLocalizationTests.swift -o "$test_dir/interaction-localization-tests"
"$test_dir/interaction-localization-tests"

xcrun --sdk macosx swiftc -parse-as-library -swift-version 6 -default-isolation MainActor \
  -target "$(uname -m)-apple-ios18.0-macabi" \
  -F "$sdk/System/iOSSupport/System/Library/Frameworks" \
  -I "$catalyst_deps" -L "$catalyst_deps" -lUnitTestDeps -Xlinker -rpath -Xlinker "$catalyst_deps" \
  -Xlinker -rpath -Xlinker /System/iOSSupport/System/Library/Frameworks \
  Musicfin/Core/ObserverBox.swift \
  Musicfin/Core/Jellyfin/JellyfinCoding.swift \
  Musicfin/Core/Jellyfin/JellyfinModels.swift \
  Musicfin/Core/Settings/StreamQuality.swift \
  Musicfin/Core/Settings/DownloadQuality.swift \
  Musicfin/Core/Settings/PlaybackSettings.swift \
  Musicfin/Core/Jellyfin/JellyfinClient.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+Music.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift \
  Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift \
  Musicfin/Core/Auth/Keychain.swift \
  Musicfin/Core/Auth/AuthStore.swift \
  Musicfin/DesignSystem/ArtworkRequest.swift \
  Musicfin/DesignSystem/ArtworkDataStore.swift \
  Musicfin/DesignSystem/ArtworkPrefetch.swift \
  Musicfin/Player/*.swift \
  Tests/PlaybackEngineFakes.swift \
  Tests/SessionCoordinatorStubs.swift \
  Tests/PlaybackIntegrationTests.swift -o "$test_dir/playback-integration-tests"
"$test_dir/playback-integration-tests"
