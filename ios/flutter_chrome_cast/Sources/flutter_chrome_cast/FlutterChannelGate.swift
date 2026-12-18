//
//  FlutterChannelGate.swift
//  flutter_chrome_cast
//

import Flutter
import UIKit

/// Delivers native -> Dart channel messages only while the Flutter engine can take them.
///
/// The Cast SDK keeps calling the session / discovery / media listeners while the
/// app is in the background (for example `didSuspend` right after the app is
/// backgrounded). Under the UIScene lifecycle iOS may disconnect a background
/// scene, which releases the Flutter view controller and destroys the engine's
/// shell while the plugin singletons still hold channels on that engine. Sending
/// then raises the Objective-C exception "Sending a message before the
/// FlutterEngine has been run", which Swift cannot catch, so the app crashes in
/// the background.
///
/// Rules:
/// - In the foreground with an engine, a message is sent at once (unchanged).
/// - In the background, only the latest message per key is kept (every message
///   sent through here is a full snapshot: session state, device list, media
///   status, queue, position) and the kept ones are delivered in order when the
///   app becomes active again.
/// - After the scene disconnects, the engine those channels point at is gone:
///   nothing is sent and the kept messages are dropped (the Dart side that
///   would read them is gone too) until the plugin registers with a new engine.
final class FlutterChannelGate {

    static let shared = FlutterChannelGate()

    private struct PendingMessage {
        let key: String
        let send: () -> Void
    }

    private var hasEngine = false
    private var pending: [PendingMessage] = []
    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// Called from the plugin's `register(with:)`: the channels now point at a new engine.
    func engineAttached() {
        onMain {
            self.observeLifecycleIfNeeded()
            self.hasEngine = true
            self.pending.removeAll()
        }
    }

    /// Sends now when the engine can take it, otherwise keeps it as the latest message for `key`.
    func send(key: String, _ send: @escaping () -> Void) {
        onMain {
            if self.canSend {
                send()
                return
            }
            guard self.hasEngine else { return }
            self.pending.removeAll { $0.key == key }
            self.pending.append(PendingMessage(key: key, send: send))
        }
    }

    private var canSend: Bool {
        hasEngine && UIApplication.shared.applicationState != .background
    }

    private func flush() {
        guard canSend, !pending.isEmpty else { return }
        let messages = pending
        pending.removeAll()
        messages.forEach { $0.send() }
    }

    private func observeLifecycleIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.flush()
        })
        observers.append(center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] _ in
            self?.hasEngine = false
            self?.pending.removeAll()
        })
    }

    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread {
            body()
        } else {
            DispatchQueue.main.async(execute: body)
        }
    }
}
