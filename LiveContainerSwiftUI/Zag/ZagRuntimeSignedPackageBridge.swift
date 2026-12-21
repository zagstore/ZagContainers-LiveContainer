// SPDX-License-Identifier: AGPL-3.0-or-later
// Store-to-runtime bridge for the unified, single-app build.
// The Store hands over only an already signed, integrity-sealed guest package.
// This process never receives the Store's certificate, private key or password.

import Foundation

@MainActor
public enum ZagRuntimeSignedPackageBridge {
	/// Verify and install a Store-prepared package without exporting it through
	/// Files, a share sheet, a URL transfer, or another installed application.
	/// The runtime independently rechecks the signature, package digest, paths,
	/// executable identity and contents before an atomic install.
	public static func install(package: URL) async throws -> String {
        guard ZagRuntimeSharedStorage.containersHostAllowed() else {
            throw ZagGuestInstaller.Failure.refused("Zag Containers is unavailable or turned off.")
        }
		guard ZagHostLibrary.purgeSigningMaterial() else {
			throw ZagGuestInstaller.Failure.refused("The Containers runtime is locked because signing material remains in shared storage.")
		}
		let installer = ZagHostLibrary.installer
		let review = try installer.inspect(package: package)
		let model = try await ZagHostLibrary.install(package: package, approved: review)
		guard let bundleName = model.appInfo.relativeBundlePath, !bundleName.isEmpty else {
			throw ZagGuestInstaller.Failure.refused("The signed guest package was installed without a usable guest identity.")
		}
		return bundleName
	}
}
