import PebbleProtocol
import CoreBluetooth
import DequeModule
import Foundation

/// What one Bluetooth link to a watch holds while it is up: how far its setup
/// got, the characteristics it found, the PPoG session and the frames half
/// read off it, and the deadlines armed for it.
///
/// One value rather than fields on the client, because it is ended from two
/// places — a connect that failed and a link that dropped — and the two used to
/// list what they reset by hand. The lists had drifted: the failed connect left
/// the frame decoder, the subscription watchdog and the session-restart
/// deadline behind for the next link to trip over. A field added here is reset
/// by both without either being touched.
struct LinkState {
    var setup = LinkSetup()
    var activeWriteCharacteristic: CBCharacteristic?
    var activeBatteryCharacteristic: CBCharacteristic?
    var activePairingTriggerCharacteristic: CBCharacteristic?
    var needsPairingServiceRefresh = false
    var ppogNotifyCharacteristicToSubscribe: CBCharacteristic?
    private(set) var isRestoringSubscription = false
    var pairingTimeoutTask: Task<Void, Never>?
    var subscriptionWatchdog: Task<Void, Never>?
    var hasRepublishedForThisLink = false
    /// Several callbacks can report the failure of the same handshake.
    var hasGivenUpOnHandshake = false
    // The firmware can defer Service Changed for ten seconds after subscription.
    static let protocolServiceWait: Duration = .seconds(12)
    private(set) var protocolServiceFailure: WatchConnectionError?
    var protocolServiceDeadline: Task<Void, Never>?
    var ppogSession: PPoGSession?
    var frameDecoder = PebbleProtocolFrameDecoder()
    var pendingGattWrites: Deque<Data> = []
    var acknowledgementTimeoutTask: Task<Void, Never>?
    /// Set while a session started over on a live link waits for the watch to
    /// answer its version request.
    ///
    /// That answer is almost always word for word the one before, and the app
    /// has to hear it anyway: it is the only thing that says the transport is
    /// usable again and the work interrupted by the restart needs re-doing.
    var isRestartingSession = false
    /// Deadline for a session started over on a live link. Without it a watch
    /// that asks for a reset and then says nothing leaves the link up with no
    /// transport on it, and nothing notices until the health check fails a
    /// minute later.
    var sessionRestartTimeoutTask: Task<Void, Never>?
    var latestBatteryLevel: Int?

    /// A Service Changed indication invalidates both characteristics, even when the
    /// replacement service has the same UUID. The session's windows still belong to the link.
    mutating func invalidateProtocolService() {
        guard setup.transport == .reversed else { return }
        activeWriteCharacteristic = nil
        ppogNotifyCharacteristicToSubscribe = nil
        if ppogSession != nil {
            isRestoringSubscription = true
        } else {
            setup.forgetResetComplete()
        }
    }

    var canSubscribeToProtocol: Bool {
        setup.mayStartProtocol && (ppogSession == nil || isRestoringSubscription)
    }

    /// An unusable cached service can be found before the pairing response.
    /// Remember it then, but start the clock only after bonding.
    mutating func needsServiceDeadline(for failure: WatchConnectionError) -> Bool {
        guard ppogSession == nil, !hasGivenUpOnHandshake else { return false }
        // A service with invalid handles is evidence of a stale cache even if
        // the next discovery temporarily returns no service at all.
        if protocolServiceFailure == nil || failure == .watchServicesOutOfDate {
            protocolServiceFailure = failure
        }
        return setup.mayStartProtocol && protocolServiceDeadline == nil
    }

    mutating func endServiceWait() {
        isRestoringSubscription = false
        protocolServiceDeadline?.cancel()
        protocolServiceDeadline = nil
        protocolServiceFailure = nil
    }

    /// A deadline that outlives its link tears down the healthy one that
    /// replaced it.
    func cancelDeadlines() {
        pairingTimeoutTask?.cancel()
        subscriptionWatchdog?.cancel()
        acknowledgementTimeoutTask?.cancel()
        sessionRestartTimeoutTask?.cancel()
        protocolServiceDeadline?.cancel()
    }
}
