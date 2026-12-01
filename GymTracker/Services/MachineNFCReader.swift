import Foundation
import CoreNFC
import Observation
import OSLog

private enum MachineNFCLog {
    static let logger = Logger(subsystem: "GymTracker", category: "MachineNFC")
}

@MainActor
@Observable
final class MachineNFCReader: NSObject, @preconcurrency NFCNDEFReaderSessionDelegate {
    private(set) var payload: String?
    private(set) var status = "Tap a machine tag to identify it."

    @ObservationIgnored private var session: NFCNDEFReaderSession?

    var isAvailable: Bool {
        #if NFC_ENABLED
        NFCNDEFReaderSession.readingAvailable
        #else
        false
        #endif
    }

    func scan() {
        guard isAvailable else {
            status = "NFC reading needs a supported iPhone and an NFC-enabled signing team."
            MachineNFCLog.logger.info("scan_unavailable")
            return
        }
        payload = nil
        session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: true)
        session?.alertMessage = "Hold your iPhone near the machine’s NFC tag."
        session?.begin()
        status = "Hold your iPhone near the machine tag."
        MachineNFCLog.logger.info("scan_started")
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        let candidates = messages.flatMap(\.records).compactMap { record -> String? in
            if let url = record.wellKnownTypeURIPayload() { return url.absoluteString }
            return record.wellKnownTypeTextPayload().0
        }
        let found = candidates.compactMap(MachineIdentity.normalizedNFC).first
        Task { @MainActor [weak self] in
            self?.payload = found
            self?.status = found == nil
                ? "This tag has no readable NDEF text or URL."
                : "Tag read. Review it and choose a position to link."
            MachineNFCLog.logger.info("scan_finished readable=\(found != nil)")
        }
    }

    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        Task { @MainActor [weak self] in
            if self?.payload == nil {
                self?.status = "NFC scan ended without a readable tag."
            }
            MachineNFCLog.logger.info("scan_invalidated")
        }
    }
}
