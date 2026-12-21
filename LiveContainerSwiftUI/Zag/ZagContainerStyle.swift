// Shared by the Store library and the Containers host.
import SwiftUI

extension LinearGradient {
	static var zagManage: LinearGradient {
		LinearGradient(colors: [
			Color(red: 0.05, green: 0.37, blue: 1.00),
			Color(red: 0.42, green: 0.18, blue: 1.00),
			Color(red: 0.95, green: 0.16, blue: 0.89)
		], startPoint: .leading, endPoint: .trailing)
	}
}
