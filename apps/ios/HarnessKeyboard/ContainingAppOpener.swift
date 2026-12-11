// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import Foundation
import ObjectiveC
import UIKit

/// Opens a URL from the keyboard extension via the containing process's UIApplication
/// responder (`openURL:options:completionHandler:`), since SwiftUI `Link` and
/// `extensionContext.open` are no-ops in keyboard extensions.
@MainActor
enum ContainingAppOpener {
    private typealias OpenURLIMP = @convention(c) (
        AnyObject,
        Selector,
        NSURL,
        NSDictionary,
        AnyObject?
    ) -> Void

    @discardableResult
    static func openURL(_ url: URL, from responderStart: UIResponder?) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard let application = resolveApplication(from: responderStart),
              application.responds(to: selector),
              let cls = object_getClass(application),
              let method = class_getInstanceMethod(cls, selector) else {
            return false
        }
        let imp = method_getImplementation(method)
        let fn = unsafeBitCast(imp, to: OpenURLIMP.self)
        fn(application, selector, url as NSURL, NSDictionary(), nil)
        return true
    }

    private static func resolveApplication(from responderStart: UIResponder?) -> UIResponder? {
        var current = responderStart
        while let responder = current {
            if responder.isKind(of: UIApplication.self) {
                return responder
            }
            current = responder.next
        }
        return (UIApplication.self as AnyObject).value(forKey: "sharedApplication") as? UIResponder
    }
}
