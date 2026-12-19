import PebbleProtocol
@testable import PebbleTransport
import Foundation
import SwiftUI
import Testing
import ZIPFoundation
@testable import PebbleApp
#if os(macOS)
import AppKit
#endif

/// Choosing and starting a firmware update.
@Suite
@MainActor
struct FirmwareLifecycleTests {
    #if os(macOS)
    @Test(arguments: [false, true])
    func softwareUpdateLaysOutBeforeTheCatalogueArrives(inRecovery: Bool) {
        let content = FirmwareContent(
            installedVersion: inRecovery ? "v4.9.142" : "v4.48.0",
            isConnected: true,
            isRunningRecoveryFirmware: inRecovery,
            availableRelease: nil,
            downloadedFirmware: nil,
            journal: nil,
            progress: nil,
            feedback: nil,
            requiresConfirmation: false,
            checkForUpdates: {},
            download: {},
            installDownloaded: {},
            installFile: { _ in },
            confirmRecovery: {},
            resume: {},
            cancel: {},
            discard: {}
        )
        // The grouped form visits its sections during layout, not at initialization.
        let host = NSHostingView(rootView: NavigationStack { content })
        host.frame = NSRect(x: 0, y: 0, width: 815, height: 560)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > 0)
    }
    #endif

    private func makeModel(client: any WatchClient, directory: URL, watchStore: SavedWatchStore? = nil) -> AppModel {
        AppModel(
            client: client,
            storageDirectory: StorageDirectory(url: directory),
            applicationLibrary: WatchApplicationLibrary(fileURL: directory.appending(path: "applications.json")),
            watchStore: watchStore ?? SavedWatchStore(fileURL: directory.appending(path: "watches.json"))
        )
    }

    private nonisolated static let oldRecovery = FirmwareBuildIdentity(
        timestamp: 1_700_000_000, versionTag: "v4.9.142", commit: "0123abc"
    )
    private nonisolated static let newRecovery = FirmwareBuildIdentity(
        timestamp: 1_797_340_992, versionTag: "v4.48.0", commit: "b2b777d"
    )

    private func watch(_ id: String = "watch-1", recovery: FirmwareBuildIdentity? = nil) -> ConnectedWatch {
        ConnectedWatch(
            id: WatchID(id),
            name: "My Pebble",
            model: .pebbleTime2,
            batteryLevel: nil,
            version: WatchVersionInformation(
                firmwareVersion: "v4.9.142",
                serialNumber: nil,
                hardwarePlatform: 18,
                recoveryFirmware: recovery
            )
        )
    }

    /// Stages a recovery install the way choosing its file does.
    private func stage(
        recovery: FirmwareBuildIdentity,
        for watchID: WatchID,
        on model: AppModel,
        in directory: URL
    ) async throws -> PBZFirmwarePackage {
        // `FirmwareMetadata` as an image ends with it: little-endian
        // timestamp, 32-byte tag, 8-byte commit, flags, platform, version 1.
        var metadata = [UInt8](repeating: 0, count: 47)
        metadata.replaceSubrange(0..<4, with: (0..<4).map { UInt8(truncatingIfNeeded: recovery.timestamp >> ($0 * 8)) })
        metadata.replaceSubrange(4..<(4 + recovery.versionTag.utf8.count), with: Array(recovery.versionTag.utf8))
        metadata.replaceSubrange(36..<(36 + recovery.commit.utf8.count), with: Array(recovery.commit.utf8))
        metadata[44] = 0x01
        metadata[45] = 18
        metadata[46] = 1
        let archive = try makeFirmwareArchive(
            in: directory,
            versionTag: recovery.versionTag,
            type: "recovery",
            firmware: Data([4, 3, 2, 1] + metadata)
        )
        let package = try PBZFirmwareImporter.load(from: archive, board: .obelixPVT)
        try await model.pendingFirmwareUpdateStore.save(FirmwareUpdateJournal(
            watchID: watchID,
            board: .obelixPVT,
            previousVersion: nil,
            targetVersion: recovery.versionTag,
            packageFileName: try await model.firmwarePackageStore.fileName(keeping: archive),
            packageSHA256: package.sha256,
            expectedRecovery: FirmwareBuildIdentity(endOfImage: package.firmware)
        ))
        return package
    }

    /// Stages an update the way choosing a file does: the package kept in the
    /// firmware folder, and a journal naming it.
    @discardableResult
    private func stage(
        versionTag: String? = nil,
        for watchID: WatchID,
        on model: AppModel,
        in directory: URL
    ) async throws -> PBZFirmwarePackage {
        let archive = try makeFirmwareArchive(in: directory, versionTag: versionTag)
        let package = try PBZFirmwareImporter.load(from: archive, board: .obelixPVT)
        let fileName = try await model.firmwarePackageStore.fileName(keeping: archive)
        try await model.pendingFirmwareUpdateStore.save(FirmwareUpdateJournal(
            watchID: watchID,
            board: .obelixPVT,
            previousVersion: nil,
            targetVersion: versionTag,
            packageFileName: fileName,
            packageSHA256: package.sha256
        ))
        return package
    }

    /// A download on disk, as the firmware folder holds one.
    private func download(_ downloaded: DownloadedFirmware, on model: AppModel) async throws {
        try FileManager.default.createDirectory(
            at: model.firmwarePackageStore.folderURL,
            withIntermediateDirectories: true
        )
        try Data([1]).write(to: model.firmwarePackageStore.url(for: downloaded))
        model.firmware.downloads = await model.firmwarePackageStore.downloads()
    }

    @Test
    func firmwareChosenWhileDisconnectedWaitsForTheWatch() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watchStore = SavedWatchStore(fileURL: directory.appending(path: "watches.json"))
        // A watch running recovery firmware stays connected for only a few
        // seconds, so the file has to be accepted while it is away.
        try await watchStore.record(watch("recovery-watch"))
        let model = makeModel(client: client, directory: directory, watchStore: watchStore)
        await model.loadSavedWatches()
        let firmwareURL = try makeFirmwareArchive(in: directory)

        await model.installFirmware(from: firmwareURL, watchID: WatchID("recovery-watch"))

        let journal = try #require(model.firmware[WatchID("recovery-watch")].journal)
        #expect(journal.watchID == WatchID("recovery-watch"))
        #expect(client.installedFirmwarePackages.isEmpty)
        // Kept as its own copy, so the reader's file can go and the update
        // still has its package when the watch comes back.
        try FileManager.default.removeItem(at: firmwareURL)
        #expect(try await model.pendingFirmwareUpdateStore.package(for: journal) != nil)

        await model.discardPendingFirmwareUpdate(watchID: WatchID("recovery-watch"))
        #expect(!FileManager.default.fileExists(
            atPath: model.firmwarePackageStore.url(for: journal.packageFileName).path(percentEncoded: false)
        ))
    }

    /// What is staged is found again by a fresh launch, from inside the
    /// storage directory and by name alone — an absolute address would point
    /// into the container iOS moves on an update or a restore.
    @Test
    func aStagedUpdateIsFoundAgainAfterARelaunchByNameAlone() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watchStore = SavedWatchStore(fileURL: directory.appending(path: "watches.json"))
        try await watchStore.record(watch())
        let model = makeModel(client: client, directory: directory, watchStore: watchStore)
        await model.loadSavedWatches()
        await model.installFirmware(from: try makeFirmwareArchive(in: directory), watchID: watch().id)

        let relaunched = makeModel(client: client, directory: directory)
        await relaunched.loadFirmwareState()

        let journal = try #require(relaunched.firmware[watch().id].journal)
        #expect(!journal.packageFileName.contains("/"))
        #expect(relaunched.firmwarePackageStore.folderURL.path(percentEncoded: false)
            .hasPrefix(directory.path(percentEncoded: false)))
        #expect(try await relaunched.pendingFirmwareUpdateStore.package(for: journal) != nil)
        let written = try String(contentsOf: directory.appending(path: "firmware-updates.json"), encoding: .utf8)
        #expect(!written.contains(directory.path(percentEncoded: false)))
    }

    /// Two watches, two screens: what one watch was told, and what it has
    /// waiting, is not on the other's.
    @Test
    func eachWatchKeepsItsOwnUpdateAndItsOwnAnswers() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watchStore = SavedWatchStore(fileURL: directory.appending(path: "watches.json"))
        try await watchStore.record(watch("a"))
        let model = makeModel(client: client, directory: directory, watchStore: watchStore)
        await model.loadSavedWatches()
        try await stage(versionTag: "v4.37.0", for: WatchID("b"), on: model, in: directory)
        await model.loadFirmwareState()

        await model.installFirmware(from: try makeFirmwareArchive(in: directory), watchID: WatchID("a"))
        // A watch nothing is known about has no board, and says so on its own.
        await model.checkForFirmwareUpdate(watchID: WatchID("unknown"))

        #expect(model.firmware[WatchID("a")].journal?.watchID == WatchID("a"))
        #expect(model.firmware[WatchID("b")].journal?.targetVersion == "v4.37.0")
        #expect(model.firmware[WatchID("unknown")].feedback?.isFailure == true)
        #expect(model.firmware[WatchID("a")].feedback?.isFailure == false)
        #expect(model.firmware[WatchID("b")].feedback == nil)

        await model.discardPendingFirmwareUpdate(watchID: WatchID("a"))
        #expect(model.firmware[WatchID("a")].journal == nil)
        #expect(try await model.pendingFirmwareUpdateStore.journal(for: WatchID("b")) != nil)
    }

    @Test
    func aSecondTransferIsRefusedWhileOneIsAlreadyRunning() async throws {
        // Two updates can be asked for at once: a staged one starts itself the
        // moment the watch reconnects, and the reader can tap Install in the
        // same breath. The second used to take over the task and the transfer
        // flags, leaving the first waiting on a reply nobody held — and with it
        // the keepalive suppressed for the rest of the link.
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let connection = WatchConnection(client: client, watch: watch())
        let package = try await stage(for: watch().id, on: model, in: directory)

        let running = Task<Void, any Error> { try await Task.sleep(for: .seconds(60)) }
        model.firmwareUpdateTask = running

        try await model.performFirmwareUpdate(package, on: connection)

        #expect(client.installedFirmwarePackages.isEmpty)
        // The transfer that is already running still owns the slot, and no
        // progress display was hijacked from it.
        #expect(model.firmwareUpdateTask != nil)
        #expect(model.firmwareTransferProgress(on: watch().id) == nil)
        #expect(model.firmware[watch().id].feedback == .failure("This firmware is already being transferred."))

        running.cancel()
        await model.discardPendingFirmwareUpdate(watchID: watch().id)
    }

    @Test
    func aFinishedInstallTakesTheDownloadedPackageWithIt() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let package = try await stage(versionTag: "v4.36.2", for: watch().id, on: model, in: directory)
        let downloaded = DownloadedFirmware(versionTag: "v4.36.2", board: .obelixPVT)
        try await download(downloaded, on: model)

        try await model.performFirmwareUpdate(package, on: WatchConnection(client: client, watch: watch()))

        // Otherwise the firmware screen goes on offering an install of what the
        // watch is at that moment restarting into.
        #expect(model.firmware.downloads.isEmpty)
        #expect(!FileManager.default.fileExists(
            atPath: model.firmwarePackageStore.url(for: downloaded).path(percentEncoded: false)
        ))
    }

    @Test
    func aDownloadForAnotherVersionSurvivesAnInstall() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let package = try await stage(versionTag: "v4.36.2", for: watch().id, on: model, in: directory)
        // A watch installing firmware from a file is no reason to throw away a
        // download meant for another watch, or for the next release.
        let downloaded = DownloadedFirmware(versionTag: "v4.37.0", board: .obelixPVT)
        try await download(downloaded, on: model)

        try await model.performFirmwareUpdate(package, on: WatchConnection(client: client, watch: watch()))

        #expect(model.firmware.downloads == [downloaded])
        #expect(FileManager.default.fileExists(
            atPath: model.firmwarePackageStore.url(for: downloaded).path(percentEncoded: false)
        ))
    }

    @Test
    func aWatchBackFromItsUpdateIsNoLongerWaitingForARestart() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let package = try await stage(versionTag: "v4.36.2", for: watch().id, on: model, in: directory)

        try await model.performFirmwareUpdate(package, on: WatchConnection(client: client, watch: watch()))
        #expect(model.firmware[watch().id].journal?.phase == .awaitingRestart)

        await model.recordConnectedWatch(watch())

        // The journal is already gone from disk, so nothing but the watch
        // itself can end this: left alone the firmware screen kept offering
        // Stop and Try Again for an update that had finished, and the watch's
        // own row went on saying an update was waiting.
        #expect(model.firmware[watch().id].journal == nil)
        #expect(model.firmware[watch().id].feedback == nil)
    }

    @Test
    func choosingAnotherPackageDuringATransferLeavesTheStagedOneAlone() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let package = try await stage(versionTag: "v4.36.2", for: watch().id, on: model, in: directory)
        let running = Task<Void, any Error> { try await Task.sleep(for: .seconds(60)) }
        model.firmwareUpdateTask = running

        await model.installFirmware(from: try makeFirmwareArchive(in: directory), watchID: watch().id)

        #expect(try await model.pendingFirmwareUpdateStore.journal(for: watch().id)?.packageSHA256 == package.sha256)
        #expect(model.firmware[watch().id].feedback == .failure("This firmware is already being transferred."))

        running.cancel()
        model.firmwareUpdateTask = nil
        await model.discardPendingFirmwareUpdate(watchID: watch().id)
    }

    @Test
    func aCancelledTransferFinishingLateLeavesTheNextOneRunning() async throws {
        let client = SuspendingWatchClient()
        // The second outlasts the first by far more than the cancel and the
        // restart take, so it is still running when the first one ends.
        client.firmwareTransferTimes = [.milliseconds(300), .seconds(1)]
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let connection = WatchConnection(client: client, watch: watch())
        let package = try await stage(versionTag: "v4.36.2", for: watch().id, on: model, in: directory)

        let first = Task { try await model.performFirmwareUpdate(package, on: connection) }
        while model.firmwareUpdateTask == nil { try await Task.sleep(for: .milliseconds(5)) }
        await model.cancelFirmwareUpdate(watchID: watch().id)
        let second = Task { try await model.performFirmwareUpdate(package, on: connection) }
        while model.firmwareUpdateTask == nil { try await Task.sleep(for: .milliseconds(5)) }

        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(model.firmwareUpdateTask != nil)
        #expect(connection.transferProgress(for: .firmware) != nil)

        try await second.value
        #expect(model.firmwareUpdateTask == nil)
        await model.discardPendingFirmwareUpdate(watchID: watch().id)
    }

    @Test(.timeLimit(.minutes(1)))
    func forgettingAnUpdateMidTransferEndsTheLinkAndFreesTheNextInstall() async throws {
        let client = SuspendingWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        await model.scan()
        let discovered = try #require(model.discoveredWatches.first)
        await model.connect(to: discovered)
        let connection = try #require(model.activeConnections.first)
        let watchID = connection.watch.id
        let package = try await stage(versionTag: "v4.36.2", for: watchID, on: model, in: directory)
        client.nextFirmwareTransferEndsWithTheLink = true

        let transfer = Task { try await model.performFirmwareUpdate(package, on: connection) }
        // The transfer task can exist before the client is waiting for a disconnect.
        while client.nextFirmwareTransferEndsWithTheLink { try await Task.sleep(for: .milliseconds(5)) }
        await model.discardPendingFirmwareUpdate(watchID: watchID)

        #expect(client.disconnectedWatches.map(\.id) == [watchID])
        await #expect(throws: CancellationError.self) { try await transfer.value }
        #expect(model.firmware[watchID].journal == nil)
        #expect(model.firmware[watchID].feedback == .success("The watch was disconnected to stop the firmware transfer, and the pending update was removed. Connect it again from its screen."))

        await model.connect(to: discovered)
        let reconnected = try #require(model.activeConnections.first)
        let next = try await stage(versionTag: "v4.36.2", for: watchID, on: model, in: directory)
        try await model.performFirmwareUpdate(next, on: reconnected)
        #expect(model.firmware[watchID].journal?.phase == .awaitingRestart)
    }

    /// Stopping one watch's update is no business of another watch's transfer.
    @Test
    func aRecoveryInstallIsConfirmedByTheRecoveryFirmwareTheWatchReports() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let connection = WatchConnection(client: client, watch: watch(recovery: Self.oldRecovery))
        let package = try await stage(recovery: Self.newRecovery, for: watch().id, on: model, in: directory)

        try await model.performFirmwareUpdate(package, on: connection)
        #expect(try await model.pendingFirmwareUpdateStore.journal(for: watch().id)?.phase == .awaitingRestart)

        // The battery level, over the link the install was sent on.
        await model.recordConnectedWatch(watch(recovery: Self.oldRecovery))
        #expect(model.firmware[watch().id].journal?.phase == .awaitingRestart)

        model.clearBusyOperationState(on: connection)
        await model.recordConnectedWatch(watch(recovery: Self.newRecovery))

        #expect(model.firmware[watch().id].journal == nil)
        #expect(model.firmware[watch().id].feedback?.isFailure == false)
        #expect(try await model.pendingFirmwareUpdateStore.journal(for: watch().id) == nil)
    }

    @Test(arguments: [FirmwareLifecycleTests.oldRecovery, nil])
    func aRecoveryInstallTheWatchDidNotMakeCanBeTriedAgain(reported: FirmwareBuildIdentity?) async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let connection = WatchConnection(client: client, watch: watch(recovery: Self.oldRecovery))
        let package = try await stage(recovery: Self.newRecovery, for: watch().id, on: model, in: directory)
        try await model.performFirmwareUpdate(package, on: connection)

        model.clearBusyOperationState(on: connection)
        await model.recordConnectedWatch(watch(recovery: reported))

        #expect(model.firmware[watch().id].journal?.phase == .failed)
        #expect(model.firmware[watch().id].feedback?.isFailure == true)
        let kept = try #require(try await model.pendingFirmwareUpdateStore.journal(for: watch().id))
        #expect(kept.phase == .failed)
        #expect(try await model.pendingFirmwareUpdateStore.package(for: kept) == package)

        // The synchronization that follows a connection leaves that verdict up.
        let verdict = model.firmware[watch().id].feedback
        await model.resumePendingFirmwareUpdate(
            on: WatchConnection(client: client, watch: watch(recovery: reported))
        )
        #expect(model.firmware[watch().id].feedback == verdict)
        #expect(client.installedFirmwarePackages.count == 1)
    }

    @Test
    func stoppingOneWatchsUpdateLeavesAnothersTransferRunning() async throws {
        let client = SuspendingWatchClient()
        client.firmwareTransferTimes = [.seconds(1)]
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let connection = WatchConnection(client: client, watch: watch())
        let package = try await stage(versionTag: "v4.36.2", for: watch().id, on: model, in: directory)
        try await stage(versionTag: "v4.37.0", for: WatchID("other"), on: model, in: directory)

        let transfer = Task { try await model.performFirmwareUpdate(package, on: connection) }
        while model.firmwareUpdateTask == nil { try await Task.sleep(for: .milliseconds(5)) }
        await model.discardPendingFirmwareUpdate(watchID: WatchID("other"))

        #expect(model.firmwareUpdateTask != nil)
        try await transfer.value
        #expect(model.firmware[watch().id].journal?.phase == .awaitingRestart)
    }

    @Test
    func anotherBoardsDownloadIsNotInstalledOnThisWatch() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        await model.scan()
        let discovered = try #require(model.discoveredWatches.first)
        await model.connect(to: discovered)
        let board = try #require(model.board(for: discovered.id))
        let otherBoard = try #require(WatchBoard.allCases.first { $0 != board })
        try await download(DownloadedFirmware(versionTag: "v4.37.0", board: otherBoard), on: model)

        await model.installDownloadedFirmware(watchID: discovered.id)

        #expect(model.downloadedFirmware(for: discovered.id) == nil)
        #expect(model.firmware[discovered.id].journal == nil)
        #expect(client.installedFirmwarePackages.isEmpty)
        #expect(model.firmware[discovered.id].feedback?.isFailure == true)
    }

    @Test
    func confirmingARecoveryUpdateForAnAbsentWatchSaysSo() async throws {
        let client = MockWatchClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(client: client, directory: directory)
        let away = WatchID("away")
        try await stage(for: away, on: model, in: directory)
        model.firmware[away].requiresConfirmation = true

        await model.confirmRecoveryFirmwareUpdate(watchID: away)

        #expect(model.firmware[away].feedback?.isFailure == true)
        #expect(model.firmware[away].requiresConfirmation)
        #expect(client.installedFirmwarePackages.isEmpty)
        await model.discardPendingFirmwareUpdate(watchID: away)
    }

    private func makeFirmwareArchive(
        in directory: URL,
        versionTag: String? = nil,
        type: String = "normal",
        firmware: Data = Data([4, 3, 2, 1])
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "firmware-\(UUID().uuidString).pbz")
        let archive = try Archive(url: url, accessMode: .create)
        let manifest = Data("""
        {
          "manifestVersion": 1,
          "firmware": {
            "name": "firmware.bin",
            "type": "\(type)",
            "hwrev": "\(WatchBoard.obelixPVT.rawValue)",
            "size": \(firmware.count),
            "crc": \(PebbleCRC32.calculate([UInt8](firmware)))\(versionTag.map { ",\n    \"versionTag\": \"\($0)\"" } ?? "")
          }
        }
        """.utf8)
        try archive.addEntry(
            with: "manifest.json",
            type: .file,
            uncompressedSize: Int64(manifest.count),
            provider: { position, size in
                manifest.subdata(in: Int(position)..<Int(position) + size)
            }
        )
        try archive.addEntry(
            with: "firmware.bin",
            type: .file,
            uncompressedSize: Int64(firmware.count),
            provider: { position, size in
                firmware.subdata(in: Int(position)..<Int(position) + size)
            }
        )
        return url
    }
}
