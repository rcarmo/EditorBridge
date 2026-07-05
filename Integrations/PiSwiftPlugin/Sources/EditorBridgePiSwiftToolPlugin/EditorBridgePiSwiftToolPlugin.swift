import EditorBridgePiSwiftTools
import Foundation
import PiExtensionSDK

@objc(EditorBridgePiSwiftToolPlugin)
public final class EditorBridgePiSwiftToolPlugin: NSObject, CustomToolPlugin, @unchecked Sendable {
    public required override init() {
        super.init()
    }

    public func register(_ api: CustomToolAPI) {
        api.register(EditorBridgePiSwiftTools.makeTools())
    }
}
