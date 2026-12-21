// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagGuestSigning.swift — per-guest signing status (Build 84)
//
//  Guest code runs inside LiveProcess, which loads only code signed for the
//  host's team; the installed host profile lists the certificates it trusts.
//  The status compares the guest executable's actual signing certificate with
//  that list. No expiry date is shown for a guest: a guest's code has none of
//  its own, it runs while the host does (Settings shows the host's profile).
//

import Foundation
import CryptoKit

enum ZagGuestSigningStatus: Equatable {
    /// Signed by a certificate the installed Zag Store profile trusts.
    case current
    /// Signed by a certificate that the installed profile no longer lists
    /// (for example after Zag Store was signed again with a new certificate).
    case needsResigning
    /// The guest's signature could not be read.
    case unknown

    var title: String {
        switch self {
        case .current: "Signed for This Zag Store"
        case .needsResigning: "Needs Re-signing"
        case .unknown: "Signature Unknown"
        }
    }

    var detail: String {
        switch self {
        case .current: "The app’s signature matches the certificate Zag Store runs with."
        case .needsResigning: "Zag Store now uses a different certificate. Install the app again from Zag Store to sign it with the current one. Its profiles and data are kept."
        case .unknown: "The app’s signature could not be read on this device."
        }
    }
}

@MainActor
enum ZagGuestSigning {
    /// Reads the signer through `signer` (the Store's code-signature reader).
    /// Results are cached per executable modification date.
    private static var cache: [String: (Date, ZagGuestSigningStatus)] = [:]

    static func status(of model: LCAppModel, signer: ((URL) -> Data?)?) -> ZagGuestSigningStatus {
        guard let signer, let relative = model.appInfo.relativeBundlePath,
              ZagGuestInstaller.isSafeRelativePath(relative), !relative.contains("/") else { return .unknown }
        let bundle = LCPath.bundlePath.appendingPathComponent(relative, isDirectory: true)
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any],
              let name = info["CFBundleExecutable"] as? String, ZagGuestInstaller.isSafeRelativePath(name), !name.contains("/") else { return .unknown }
        let executable = bundle.appendingPathComponent(name)
        let modified = (try? executable.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if let hit = cache[executable.path], hit.0 == modified { return hit.1 }
        let result: ZagGuestSigningStatus
        if let certificate = signer(executable) {
            let fingerprint = ZagDataArchive.hex(Insecure.SHA1.hash(data: certificate))
            result = ZagHostIdentity.certificateFingerprints.contains(fingerprint) ? .current : .needsResigning
        } else {
            result = .unknown
        }
        cache[executable.path] = (modified, result)
        return result
    }

    static func invalidate() { cache = [:] }
}
